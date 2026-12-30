-- github_pr_common.lua
-- Shared helpers for the GitHub PR pickers.

local M = {}

local GH_CANDIDATES = {
  "/opt/homebrew/bin/gh",
  "/usr/local/bin/gh",
}

local TERMINAL = "com.superlogical.terminal"

local function file_exists(path)
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

function M.resolve_gh()
  for _, path in ipairs(GH_CANDIDATES) do
    if file_exists(path) then
      return path
    end
  end
  return "gh"
end

function M.trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.repo_name(pr)
  local repo = pr.repository
  if type(repo) == "table" then
    if type(repo.nameWithOwner) == "string" and repo.nameWithOwner ~= "" then
      return repo.nameWithOwner
    end
    if type(repo.name) == "string" and repo.name ~= "" then
      return repo.name
    end
  elseif type(repo) == "string" and repo ~= "" then
    return repo
  end
  return ""
end

function M.author_login(pr)
  local author = pr.author
  if type(author) == "table" then
    if type(author.login) == "string" and author.login ~= "" then
      return author.login
    end
    if type(author.name) == "string" and author.name ~= "" then
      return author.name
    end
  elseif type(author) == "string" and author ~= "" then
    return author
  end
  return ""
end

function M.short_date(value)
  if type(value) ~= "string" or value == "" then
    return nil
  end
  return value:sub(1, 10)
end

function M.pr_label(pr)
  local number = ""
  if pr.number ~= nil then
    number = "#" .. tostring(pr.number) .. " "
  end
  local title = type(pr.title) == "string" and pr.title or pr.url
  if pr.isDraft then
    return "[Draft] " .. number .. title
  end
  return number .. title
end

local function sh_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function show_notice(palette_title, title, subtitle, id)
  rex.ui.pick {
    title = palette_title,
    items = {
      {
        id = id,
        title = title,
        subtitle = subtitle,
        icon = "link",
      },
    },
  }
end

function M.fetch_prs(argv)
  local result, err = rex.exec(argv, { timeout = 15 })
  if result == nil then
    return nil, err or "gh を実行できませんでした"
  end
  if not result.ok then
    local message = M.trim(result.stderr)
    if message == "" then
      message = M.trim(result.stdout)
    end
    if result.timed_out then
      message = "gh がタイムアウトしました"
    end
    if message == "" then
      message = "終了コード " .. tostring(result.code)
    end
    return nil, message
  end
  local prs, decode_err = rex.json.decode(result.stdout)
  if prs == nil or type(prs) ~= "table" then
    return nil, decode_err or "想定外のJSONでした"
  end
  return prs
end

local function open_url(url)
  local opened, open_err = rex.exec({ "/usr/bin/open", url }, { timeout = 10 })
  if opened == nil then
    rex.log("error", "github pr picker: " .. tostring(open_err))
    return
  end
  if not opened.ok then
    rex.log("error", "github pr picker: open failed: " .. M.trim(opened.stderr))
  end
end

local function checkout_here(ctx, url)
  local gh = M.resolve_gh()
  local line = sh_quote(gh) .. " pr checkout " .. sh_quote(url) .. "\r"
  local args = { data = line }
  if ctx and ctx.block_id then
    args.block_id = ctx.block_id
  end
  local _, err = rex.block.call(TERMINAL, "write", args)
  if err ~= nil then
    rex.log("error", "github pr picker: checkout write failed: " .. tostring(err))
  end
end

local function focused_cwd(ctx)
  local args = {}
  if ctx and ctx.block_id then
    args.block_id = ctx.block_id
  end
  local result, err = rex.block.call(TERMINAL, "pwd", args)
  if err ~= nil or type(result) ~= "table" then
    return nil
  end
  if type(result.pwd) == "string" and result.pwd ~= "" then
    local pwd = result.pwd
    if pwd:sub(1, 7) == "file://" then
      pwd = pwd:gsub("^file://[^/]*", "")
      pwd = pwd:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
      end)
    end
    if pwd ~= "" then
      return pwd
    end
    return nil
  end
  if type(result.path) == "string" and result.path ~= "" then
    return result.path
  end
  if type(result.cwd) == "string" and result.cwd ~= "" then
    return result.cwd
  end
  return nil
end

local function diff_layout(url, cwd)
  local gh = M.resolve_gh()
  local script = sh_quote(gh) .. " pr diff --color=always " .. sh_quote(url) .. " | /usr/bin/less -R"
  local options = {
    command = { "/bin/sh", "-c", script },
    exit = { on_completion = false },
  }
  if cwd ~= nil then
    options.cwd = cwd
  end
  return rex.layout.block {
    flavor = "com.superlogical.terminal.shell",
    options = options,
  }
end

local function show_diff(ctx, url)
  local layout = diff_layout(url, focused_cwd(ctx))
  local split_args = {
    direction = "horizontal",
    side = "after",
    focus = true,
    layout = layout,
  }
  if ctx and ctx.block_id then
    split_args.anchor_id = ctx.block_id
  end
  local split, split_err = rex.session.new_split(split_args)
  if split ~= nil and split_err == nil then
    return
  end
  local window, window_err = rex.session.new_window { layout = layout }
  if window == nil then
    rex.log("error", "github pr picker: diff failed: " .. tostring(split_err) .. " / " .. tostring(window_err))
  end
end

function M.choose_action(ctx, _palette_title, pr)
  local picked = rex.ui.pick {
    title = M.pr_label(pr),
    items = {
      { id = "open", title = "ブラウザで開く", icon = "globe" },
      { id = "checkout", title = "今のペインでチェックアウト (gh pr checkout)", icon = "branch" },
      { id = "diff", title = "別ペインで diff を表示 (gh pr diff)", icon = "code" },
    },
  }
  if picked == nil then
    return
  end
  if picked == "open" then
    if type(pr.url) == "string" and pr.url:match("^https://") then
      open_url(pr.url)
    end
    return
  end
  if picked == "checkout" then
    checkout_here(ctx, pr.url)
    return
  end
  if picked == "diff" then
    show_diff(ctx, pr.url)
  end
end

function M.run_picker(ctx, opts)
  local prs, err = M.fetch_prs(opts.argv)
  if prs == nil then
    show_notice(opts.palette_title, opts.error_title, err, opts.error_id)
    return
  end

  local items = {}
  local by_url = {}
  for _, pr in ipairs(prs) do
    if type(pr) == "table" and type(pr.url) == "string" and pr.url ~= "" and by_url[pr.url] == nil then
      by_url[pr.url] = pr
      table.insert(items, opts.item(pr))
    end
  end

  if #items == 0 then
    rex.ui.pick {
      title = opts.palette_title,
      items = {
        {
          id = opts.empty_id,
          title = opts.empty_title,
          subtitle = opts.empty_subtitle,
          icon = "branch",
        },
      },
    }
    return
  end

  local picked = rex.ui.pick {
    title = opts.palette_title,
    placeholder = "PRを絞り込み",
    items = items,
  }
  if picked == nil or picked == opts.empty_id or picked == opts.error_id then
    return
  end
  local pr = by_url[picked]
  if pr == nil then
    return
  end
  M.choose_action(ctx, opts.palette_title, pr)
end

return M
