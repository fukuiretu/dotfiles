-- ghq_repos.lua
-- Pick a ghq repository and cd into it in the focused terminal.
-- Loaded from init.lua with require("ghq_repos").
-- Command Palette: "Repos: Open ghq Repository" (action name: ghq_repos)
-- Shortcut: ctrl+g

local GHQ_CANDIDATES = {
  "/opt/homebrew/bin/ghq",
  "/usr/local/bin/ghq",
}

local TERMINAL = "com.superlogical.terminal"
local PICK_LIMIT = 2000

local function file_exists(path)
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function resolve_ghq()
  for _, path in ipairs(GHQ_CANDIDATES) do
    if file_exists(path) then
      return path
    end
  end
  return "ghq"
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

local function repo_title(path)
  local parts = {}
  for part in path:gmatch("[^/]+") do
    table.insert(parts, part)
  end
  if #parts >= 2 then
    return parts[#parts - 1] .. "/" .. parts[#parts]
  end
  if #parts == 1 then
    return parts[1]
  end
  return path
end

local function show_notice(title, subtitle, id)
  rex.ui.pick{
    title = "Repos: Open ghq Repository",
    items = {
      {
        id = id,
        title = title,
        subtitle = subtitle,
        icon = "folder",
      },
    },
  }
end

local function list_repos()
  local ghq = resolve_ghq()
  local result, err = rex.exec({ ghq, "list", "-p" }, { timeout = 15 })
  if result == nil then
    return nil, err or "ghq を実行できませんでした"
  end
  if not result.ok then
    local message = trim(result.stderr)
    if message == "" then
      message = trim(result.stdout)
    end
    if result.timed_out then
      message = "ghq がタイムアウトしました"
    end
    if message == "" then
      message = "終了コード " .. tostring(result.code)
    end
    return nil, message
  end

  local items = {}
  local stdout = result.stdout or ""
  for line in stdout:gmatch("[^\r\n]+") do
    local path = trim(line)
    if path ~= "" then
      table.insert(items, {
        id = path,
        title = repo_title(path),
        subtitle = path,
        icon = "folder",
      })
      if #items >= PICK_LIMIT then
        break
      end
    end
  end
  return items
end

local function write_terminal(ctx, data)
  local args = { data = data }
  if ctx and ctx.block_id then
    args.block_id = ctx.block_id
  end
  local _, err = rex.block.call(TERMINAL, "write", args)
  if err ~= nil then
    rex.log("error", "ghq_repos: write failed: " .. tostring(err))
  end
end

rex.action{
  name = "ghq_repos",
  title = "Repos: Open ghq Repository",
  description = "ghq 管理下のリポジトリを選び、今のターミナルで cd する",
  category = "Repos",
  keywords = "ghq repo repository cd peco source",
  run = function(ctx, args)
    local items, err = list_repos()
    if items == nil then
      show_notice("リポジトリ一覧を取得できませんでした", err, "__ghq_repos_error__")
      return
    end
    if #items == 0 then
      show_notice(
        "ghq リポジトリがありません",
        "ghq list -p",
        "__ghq_repos_empty__"
      )
      return
    end

    local picked = rex.ui.pick{
      title = "Repos: Open ghq Repository",
      placeholder = "リポジトリを絞り込み",
      items = items,
    }
    if picked == nil
      or picked == "__ghq_repos_error__"
      or picked == "__ghq_repos_empty__" then
      return
    end

    write_terminal(ctx, "cd " .. sh_quote(picked) .. "\r")
  end,
}

rex.bind("ctrl+g", "ghq_repos")

return {
  sh_quote = sh_quote,
  repo_title = repo_title,
}
