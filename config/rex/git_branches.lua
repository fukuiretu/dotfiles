-- git_branches.lua
-- Pick a local Git branch and switch to it in the focused terminal.
-- Loaded from init.lua with require("git_branches").
-- Command Palette: "Git: Switch Branch" (action name: git_branches)

local GIT_CANDIDATES = {
  "/opt/homebrew/bin/git",
  "/usr/local/bin/git",
}

local TERMINAL = "com.superlogical.terminal"
local PICK_LIMIT = 2000
local ERROR_ID = "__git_branches_error__"
local NOT_REPO_ID = "__git_branches_not_repo__"
local NO_CWD_ID = "__git_branches_no_cwd__"

local function file_exists(path)
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function resolve_git()
  for _, path in ipairs(GIT_CANDIDATES) do
    if file_exists(path) then
      return path
    end
  end
  return "git"
end

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function sh_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function is_dir(path)
  if type(path) ~= "string" or path:sub(1, 1) ~= "/" then
    return false
  end
  local result = rex.exec({ "/bin/test", "-d", path }, { timeout = 5 })
  return result ~= nil and result.ok
end

local function decode_pwd(pwd)
  if type(pwd) ~= "string" or pwd == "" then
    return nil
  end
  if pwd:sub(1, 7) == "file://" then
    pwd = pwd:gsub("^file://[^/]*", "")
    pwd = pwd:gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
  end
  if pwd == "" or pwd:sub(1, 1) ~= "/" then
    return nil
  end
  return pwd
end

local function block_args(ctx)
  local args = {}
  if ctx and ctx.block_id then
    args.block_id = ctx.block_id
  end
  return args
end

local function process_cwd(proc)
  if type(proc) ~= "table" then
    return nil
  end
  local candidates = {}
  if type(proc.foreground) == "table" then
    table.insert(candidates, proc.foreground.cwd)
  end
  if type(proc.child) == "table" then
    table.insert(candidates, proc.child.cwd)
  end
  if type(proc.ancestors) == "table" then
    for _, ancestor in ipairs(proc.ancestors) do
      if type(ancestor) == "table" then
        table.insert(candidates, ancestor.cwd)
      end
    end
  end
  for _, cwd in ipairs(candidates) do
    if type(cwd) == "string" and is_dir(cwd) then
      return cwd
    end
  end
  return nil
end

local function focused_cwd(ctx)
  local args = block_args(ctx)

  -- OSC 7 is often missing, so terminal.pwd can be {}.
  local reported = rex.block.call(TERMINAL, "pwd", args)
  if type(reported) == "table" then
    local pwd = decode_pwd(reported.pwd)
    if pwd ~= nil and is_dir(pwd) then
      return pwd
    end
  end

  local proc = rex.block.call(TERMINAL, "process", args)
  return process_cwd(proc)
end

local function show_notice(title, subtitle, id)
  rex.ui.pick{
    title = "Git: Switch Branch",
    items = {
      {
        id = id,
        title = title,
        subtitle = subtitle,
        icon = "branch",
      },
    },
  }
end

local function exec_error(result, err, fallback)
  if result == nil then
    return err or fallback
  end
  local message = trim(result.stderr)
  if message == "" then
    message = trim(result.stdout)
  end
  if result.timed_out then
    message = "git がタイムアウトしました"
  end
  if message == "" then
    message = "終了コード " .. tostring(result.code)
  end
  return message
end

-- Parse for-each-ref output (already newest-first) into unique branch names,
-- capped at limit.
local function parse_branch_refs(stdout, limit)
  limit = limit or PICK_LIMIT
  local branches = {}
  local seen = {}
  if type(stdout) ~= "string" or stdout == "" then
    return branches
  end
  for line in stdout:gmatch("[^\r\n]+") do
    local name, head = line:match("^(.-)\t(.*)$")
    if name == nil then
      name = line
      head = ""
    end
    name = trim(name)
    if name ~= "" and seen[name] == nil then
      seen[name] = true
      table.insert(branches, {
        name = name,
        current = type(head) == "string" and head:find("*", 1, true) ~= nil,
      })
      if #branches >= limit then
        break
      end
    end
  end
  return branches
end

local function items_from_branches(branches)
  local items = {}
  local known = {}
  for _, branch in ipairs(branches) do
    known[branch.name] = true
    local item = {
      id = branch.name,
      title = branch.name,
      icon = "branch",
    }
    if branch.current then
      item.subtitle = "現在のブランチ"
    end
    table.insert(items, item)
  end
  return items, known
end

local function list_branches(cwd)
  local git = resolve_git()
  local inside, inside_err = rex.exec(
    { git, "rev-parse", "--is-inside-work-tree" },
    { cwd = cwd, timeout = 10 }
  )
  if inside == nil then
    return nil, exec_error(inside, inside_err, "git を実行できませんでした")
  end
  if not inside.ok or trim(inside.stdout) ~= "true" then
    return nil, "not_repo"
  end

  local result, err = rex.exec({
    git,
    "for-each-ref",
    "--sort=-committerdate",
    "--count=" .. tostring(PICK_LIMIT),
    "--format=%(refname:short)%09%(HEAD)",
    "refs/heads/",
  }, { cwd = cwd, timeout = 15 })
  if result == nil or not result.ok then
    return nil, exec_error(result, err, "ブランチ一覧を取得できませんでした")
  end
  return parse_branch_refs(result.stdout, PICK_LIMIT)
end

-- picked is an item id, or { text = "..." } when allow_other submitted typed text.
-- Returns name, create (true when the typed name is not an existing local branch).
local function choice_from_pick(picked, known)
  if picked == nil then
    return nil
  end
  if type(picked) == "table" then
    local name = trim(picked.text)
    if name == "" then
      return nil
    end
    if known[name] then
      return name, false
    end
    return name, true
  end
  if type(picked) ~= "string" or picked == "" then
    return nil
  end
  if picked == ERROR_ID or picked == NOT_REPO_ID or picked == NO_CWD_ID then
    return nil
  end
  return picked, false
end

local function switch_command(name, create)
  if create then
    return "git switch -c " .. sh_quote(name)
  end
  return "git switch -- " .. sh_quote(name)
end

-- 入力途中行を消してから git switch を実行する parts。
local function build_switch_parts(name, create)
  return {
    { key = "ctrl+a" },
    { key = "ctrl+k" },
    { text = switch_command(name, create) },
    { key = "enter" },
  }
end

local function terminal_args(ctx, extra)
  local args = {}
  if type(extra) == "table" then
    for k, v in pairs(extra) do
      args[k] = v
    end
  end
  if ctx and ctx.block_id then
    args.block_id = ctx.block_id
  end
  return args
end

local function write_terminal(ctx, data)
  local args = terminal_args(ctx, { data = data })
  local _, err = rex.block.call(TERMINAL, "write", args)
  if err ~= nil then
    rex.log("error", "git_branches: write failed: " .. tostring(err))
    return false, err
  end
  return true
end

local function switch_branch(ctx, name, create)
  local args = terminal_args(ctx, { parts = build_switch_parts(name, create) })
  local _, err = rex.block.call(TERMINAL, "input", args)
  if err == nil then
    return true
  end
  rex.log("error", "git_branches: input failed: " .. tostring(err))
  return write_terminal(ctx, "\001\011" .. switch_command(name, create) .. "\r")
end

rex.action{
  name = "git_branches",
  title = "Git: Switch Branch",
  description = "今のターミナルのGitブランチを選び、切り替える。一覧にない名前は新規作成して切り替える",
  category = "Git",
  keywords = "git branch switch checkout create",
  run = function(ctx, args)
    local cwd = focused_cwd(ctx)
    if cwd == nil then
      show_notice(
        "作業ディレクトリを取得できませんでした",
        "フォーカス中のターミナル",
        NO_CWD_ID
      )
      return
    end

    local branches, err = list_branches(cwd)
    if branches == nil then
      if err == "not_repo" then
        show_notice("Gitリポジトリではありません", cwd, NOT_REPO_ID)
      else
        show_notice("ブランチ一覧を取得できませんでした", err, ERROR_ID)
      end
      return
    end

    local items, known = items_from_branches(branches)
    local picked, why = rex.ui.pick{
      title = "Git: Switch Branch",
      placeholder = "ブランチを絞り込み、または新しい名前",
      allow_other = true,
      items = items,
    }
    if picked == nil then
      if why ~= nil and why ~= "cancelled" then
        rex.log("warn", "git_branches: pick failed: " .. tostring(why))
      end
      return
    end

    local name, create = choice_from_pick(picked, known)
    if name == nil then
      return
    end
    switch_branch(ctx, name, create)
  end,
}

return {
  sh_quote = sh_quote,
  parse_branch_refs = parse_branch_refs,
  items_from_branches = items_from_branches,
  choice_from_pick = choice_from_pick,
  switch_command = switch_command,
  build_switch_parts = build_switch_parts,
  list_branches = list_branches,
  PICK_LIMIT = PICK_LIMIT,
}
