-- delete_merged_branches.lua
-- Pick local Git branches merged into the default branch and delete them
-- with `git branch -d` after confirmation.
-- Loaded from init.lua with require("delete_merged_branches").
-- Command Palette: "Git: Delete Merged Branches" (action name: delete_merged_branches)

local GIT_CANDIDATES = {
  "/opt/homebrew/bin/git",
  "/usr/local/bin/git",
}

local TERMINAL = "com.superlogical.terminal"
-- One row of the 2000-item limit is kept for the confirm row.
local PICK_LIMIT = 1999
local PALETTE_TITLE = "Git: Delete Merged Branches"
local NOTICE_ID = "__delete_merged_branches_notice__"
local CONFIRM_ID = "__delete_merged_branches_confirm__"
local ORIGIN_HEAD = "refs/remotes/origin/HEAD"

local PROTECTED = { main = true, master = true, develop = true }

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

local function show_notice(title, subtitle)
  rex.ui.pick {
    title = PALETTE_TITLE,
    items = {
      {
        id = NOTICE_ID,
        title = title,
        subtitle = subtitle,
        icon = "branch",
      },
    },
  }
end

local function exec_error(result, err)
  if result == nil then
    return "git を実行できませんでした: " .. tostring(err)
  end
  if result.timed_out then
    return "git がタイムアウトしました"
  end
  local message = trim(result.stderr)
  -- git can print warnings before the error itself.
  message = ("\n" .. message):match("\n(error:[^\n]*)") or message
  if message == "" then
    message = trim(result.stdout)
  end
  if message == "" then
    message = "終了コード " .. tostring(result.code)
  end
  return "git: " .. message:match("[^\r\n]+")
end

-- Arguments go to git directly, with no shell in between.
local function exec_git(cwd, args)
  local argv = { resolve_git() }
  for _, arg in ipairs(args) do
    table.insert(argv, arg)
  end
  -- Untranslated output keeps %(upstream:track) and "error:" parseable.
  return rex.exec(argv, { cwd = cwd, timeout = 10, env = { LC_ALL = "C" } })
end

local function run_git(cwd, args)
  local result, err = exec_git(cwd, args)
  if result == nil or not result.ok then
    return nil, exec_error(result, err)
  end
  return result.stdout or ""
end

-- Returns the default branch name and the ref that "merged" is measured
-- against: origin/HEAD's branch (its local copy when there is one), else
-- local main or master.
local function default_branch(branches, origin_default)
  if origin_default ~= nil then
    if branches[origin_default] ~= nil then
      return origin_default, "refs/heads/" .. origin_default
    end
    return origin_default, "refs/remotes/origin/" .. origin_default
  end
  for _, name in ipairs({ "main", "master" }) do
    if branches[name] ~= nil then
      return name, "refs/heads/" .. name
    end
  end
  return nil
end

local function merged_into(cwd, ref)
  local out, err = run_git(cwd, {
    "for-each-ref",
    "--merged=" .. ref,
    "--format=%(refname)",
    "refs/heads/",
  })
  if out == nil then
    return nil, err
  end
  local merged = {}
  for line in out:gmatch("[^\n]+") do
    local name = line:match("^refs/heads/(.+)$")
    if name ~= nil then
      merged[name] = true
    end
  end
  return merged
end

-- `git branch -d` accepts a branch merged into its upstream, or into HEAD
-- when it has no upstream. Marks each branch with `blocked` when git would
-- refuse it.
local function mark_blocked(cwd, state)
  local in_head = nil
  for _, name in ipairs(state.names) do
    local branch = state.branches[name]
    if branch.merged then
      if branch.upstream ~= "" and branch.track ~= "gone" then
        if branch.track ~= "" and not branch.track:find("^behind %d+$") then
          branch.blocked = "upstream"
        end
      else
        if in_head == nil then
          local head, err = exec_git(cwd, { "rev-parse", "--verify", "--quiet", "HEAD" })
          if head ~= nil and head.ok then
            in_head, err = merged_into(cwd, trim(head.stdout))
            if in_head == nil then
              return err
            end
          elseif head ~= nil and head.code == 1 and not head.timed_out then
            in_head = {} -- HEAD has no commit yet.
          else
            return exec_error(head, err)
          end
        end
        if not in_head[name] then
          branch.blocked = "head"
        end
      end
    end
  end
  return nil
end

-- Read every local branch and whether it may be deleted.
local function read_branches(cwd)
  local refs, err = run_git(cwd, {
    "for-each-ref",
    "--format=%(refname)%09%(HEAD)%09%(worktreepath)%09%(symref)%09%(upstream)%09%(upstream:track,nobracket)",
    "refs/heads/",
    ORIGIN_HEAD,
  })
  if refs == nil then
    return nil, err
  end

  local state = { names = {}, branches = {} }
  local origin_default = nil
  for line in refs:gmatch("[^\n]+") do
    local ref, head, worktree, symref, upstream, track =
      line:match("^([^\t]+)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)$")
    if ref == ORIGIN_HEAD then
      origin_default = symref:match("^refs/remotes/origin/(.+)$")
    elseif ref ~= nil then
      local name = ref:match("^refs/heads/(.+)$")
      if name ~= nil and state.branches[name] == nil then
        state.branches[name] = {
          current = head == "*",
          worktree = worktree,
          upstream = upstream,
          track = track,
          merged = false,
        }
        table.insert(state.names, name)
      end
    end
  end

  local base, base_ref = default_branch(state.branches, origin_default)
  if base == nil then
    return nil, "デフォルトブランチを判定できません (origin/HEAD, main, master がありません)"
  end
  state.base = base
  state.base_label = base_ref:gsub("^refs/heads/", ""):gsub("^refs/remotes/", "")

  local merged, merged_err = merged_into(cwd, base_ref)
  if merged == nil then
    return nil, merged_err
  end
  for name in pairs(merged) do
    if state.branches[name] ~= nil then
      state.branches[name].merged = true
    end
  end
  local blocked_err = mark_blocked(cwd, state)
  if blocked_err ~= nil then
    return nil, blocked_err
  end
  return state
end

-- Returns why the branch must be kept, or nil when it may be deleted.
local function keep_reason(state, name)
  local branch = state.branches[name]
  if branch == nil then
    return "ブランチが存在しません"
  end
  if name == state.base then
    return "デフォルトブランチです"
  end
  if PROTECTED[name] then
    return "保護対象のブランチです"
  end
  if branch.current then
    return "現在のブランチです"
  end
  if branch.worktree ~= "" then
    return "worktree で使用中です: " .. branch.worktree
  end
  if not branch.merged then
    return state.base_label .. " にマージされていません"
  end
  if branch.blocked == "upstream" then
    local upstream = branch.upstream:gsub("^refs/heads/", ""):gsub("^refs/remotes/", "")
    return "upstream の " .. upstream .. " にマージされていないため git branch -d で削除できません",
      "upstream"
  end
  if branch.blocked == "head" then
    return "現在の HEAD に含まれないため git branch -d で削除できません。"
      .. state.base_label
      .. " に切り替えて再実行してください",
      "head"
  end
  return nil
end

-- Explains candidates left out only because `git branch -d` would refuse them.
local function hidden_hint(state, hidden)
  local parts = {}
  if hidden.head > 0 then
    table.insert(
      parts,
      tostring(hidden.head) .. " 個は " .. state.base_label .. " に切り替えると削除できます"
    )
  end
  if hidden.upstream > 0 then
    table.insert(parts, tostring(hidden.upstream) .. " 個は upstream に未マージのため除外しました")
  end
  if #parts == 0 then
    return nil
  end
  return table.concat(parts, " / ")
end

local function candidate_items(state)
  local items = {}
  local known = {}
  local hidden = { head = 0, upstream = 0 }
  for _, name in ipairs(state.names) do
    local reason, blocked = keep_reason(state, name)
    if reason == nil then
      known[name] = true
      table.insert(items, { id = name, title = name, icon = "branch" })
      if #items >= PICK_LIMIT then
        break
      end
    elseif blocked ~= nil then
      hidden[blocked] = hidden[blocked] + 1
    end
  end
  return items, known, hidden_hint(state, hidden)
end

local function selected_targets(picked, known)
  local targets = {}
  local seen = {}
  if type(picked) ~= "table" then
    return targets
  end
  for _, id in ipairs(picked) do
    if known[id] and not seen[id] then
      seen[id] = true
      table.insert(targets, id)
    end
  end
  return targets
end

-- The line of git's output that names this branch, preferring an error line.
local function branch_error(result, name)
  if result == nil or result.timed_out then
    return nil
  end
  local found = nil
  for line in (result.stderr or ""):gmatch("[^\r\n]+") do
    if line:find("'" .. name .. "'", 1, true) or line:find("refs/heads/" .. name .. "'", 1, true) then
      if line:find("^error:") then
        return "git: " .. trim(line)
      end
      found = found or "git: " .. trim(line)
    end
  end
  return found
end

-- Confirm is the caller's job. Re-checks every target, then deletes the ones
-- that still qualify in one command, to stay inside the action's time limit.
-- Returns the failures as { name, reason }.
local function delete_targets(cwd, targets)
  local state, err = read_branches(cwd)
  local reasons = {}
  local doomed = {}
  local args = { "branch", "-d", "--" }
  for _, name in ipairs(targets) do
    reasons[name] = state ~= nil and keep_reason(state, name) or err
    if reasons[name] == nil then
      table.insert(doomed, name)
      table.insert(args, name)
    end
  end

  if #doomed > 0 then
    local result, delete_err = exec_git(cwd, args)
    if result == nil or not result.ok then
      local fallback = exec_error(result, delete_err)
      local left = nil
      local refs = run_git(cwd, { "for-each-ref", "--format=%(refname)", "refs/heads/" })
      if refs ~= nil then
        left = {}
        for line in refs:gmatch("[^\n]+") do
          left[line] = true
        end
      end
      for _, name in ipairs(doomed) do
        if left == nil or left["refs/heads/" .. name] then
          reasons[name] = branch_error(result, name) or fallback
        end
      end
    end
  end

  local failures = {}
  for _, name in ipairs(targets) do
    if reasons[name] ~= nil then
      table.insert(failures, { name = name, reason = reasons[name] })
    end
  end
  return failures
end

local function log_pick_failure(what, why)
  if why ~= nil and why ~= "cancelled" then
    rex.log("warn", "delete_merged_branches: " .. what .. " failed: " .. tostring(why))
  end
end

rex.action {
  name = "delete_merged_branches",
  title = PALETTE_TITLE,
  description = "デフォルトブランチにマージ済みのローカルブランチを選び、確認してから git branch -d で削除する",
  category = "Git",
  keywords = "git branch delete merged cleanup prune remove",
  run = function(ctx, _args)
    -- rex.exec runs on this machine, where a remote path means another repository.
    if ctx ~= nil and ctx.server ~= nil then
      show_notice("リモートのセッションでは使えません", tostring(ctx.server))
      return
    end

    local cwd = focused_cwd(ctx)
    if cwd == nil then
      show_notice("作業ディレクトリを取得できませんでした", "フォーカス中のターミナル")
      return
    end

    local inside, inside_err = rex.exec(
      { resolve_git(), "rev-parse", "--is-inside-work-tree" },
      { cwd = cwd, timeout = 10 }
    )
    if inside == nil or inside.timed_out then
      show_notice("ブランチ一覧を取得できませんでした", exec_error(inside, inside_err))
      return
    end
    if not inside.ok or trim(inside.stdout) ~= "true" then
      show_notice("Gitリポジトリではありません", cwd)
      return
    end

    local state, err = read_branches(cwd)
    if state == nil then
      show_notice("ブランチ一覧を取得できませんでした", err)
      return
    end

    local items, known, hint = candidate_items(state)
    if #items == 0 then
      show_notice(
        "削除できるマージ済みブランチはありません",
        hint or state.base_label .. " にマージ済みで、使用中でないブランチが対象です"
      )
      return
    end

    local placeholder = state.base_label .. " にマージ済みのブランチを絞り込み"
    if hint ~= nil then
      placeholder = placeholder .. " (" .. hint .. ")"
    end
    local picked, why = rex.ui.pick {
      title = PALETTE_TITLE,
      placeholder = placeholder,
      multiple = true,
      confirm = "削除対象を確認",
      items = items,
    }
    if picked == nil then
      log_pick_failure("pick", why)
      return
    end
    local targets = selected_targets(picked, known)
    if #targets == 0 then
      return
    end

    local label = tostring(#targets) .. " 個のブランチを削除する"
    local confirm_items = {
      {
        id = CONFIRM_ID,
        title = label,
        subtitle = "この行を選ぶと、以下のブランチを git branch -d で削除します",
        icon = "branch",
      },
    }
    for i, name in ipairs(targets) do
      table.insert(confirm_items, {
        id = "target:" .. tostring(i),
        title = name,
        subtitle = "削除対象 (選ぶとキャンセル)",
        icon = "branch",
      })
    end
    local confirm, confirm_why = rex.ui.pick {
      title = "ブランチを削除しますか",
      placeholder = "確認",
      items = confirm_items,
    }
    if confirm == nil then
      log_pick_failure("confirm", confirm_why)
      return
    end
    if confirm ~= CONFIRM_ID then
      return
    end

    local failures = delete_targets(cwd, targets)
    if #failures == 0 then
      return
    end
    local failed_items = {}
    for _, failure in ipairs(failures) do
      table.insert(failed_items, {
        id = failure.name,
        title = failure.name,
        subtitle = failure.reason,
        icon = "branch",
      })
    end
    rex.ui.pick {
      title = tostring(#failures) .. " 個のブランチを削除できませんでした (" .. tostring(
        #targets - #failures
      ) .. " 個は削除済み)",
      items = failed_items,
    }
  end,
}

return {
  CONFIRM_ID = CONFIRM_ID,
}
