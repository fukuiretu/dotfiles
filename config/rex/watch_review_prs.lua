-- watch_review_prs.lua
-- Periodically check open GitHub PRs where you are directly requested by name
-- (user-review-requested:@me) and notify via macOS when a new one appears.
--
--   rex do ~/.config/rex/watch_review_prs.lua
--   rex do ~/.config/rex/watch_review_prs.lua interval=60
--   rex do ~/.config/rex/watch_review_prs.lua once=true
--   rex do ~/.config/rex/watch_review_prs.lua test=true

local GH_CANDIDATES = {
  "/opt/homebrew/bin/gh",
  "/usr/local/bin/gh",
}

local function file_exists(path)
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function resolve_gh()
  for _, path in ipairs(GH_CANDIDATES) do
    if file_exists(path) then
      return path
    end
  end
  return "gh"
end

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function truthy(v)
  if v == true or v == 1 then
    return true
  end
  if type(v) == "string" then
    local s = v:lower()
    return s == "true" or s == "1"
  end
  return false
end

local function stamp()
  return os.date("%H:%M:%S")
end

local function applescript_escape(s)
  s = tostring(s or "")
  s = s:gsub("\\", "\\\\")
  s = s:gsub('"', '\\"')
  s = s:gsub("\r\n", " ")
  s = s:gsub("[\r\n]", " ")
  return s
end

local function notify(title, subtitle, text)
  local script = 'display notification "'
    .. applescript_escape(text)
    .. '" with title "'
    .. applescript_escape(title)
    .. '"'
  if subtitle ~= nil and subtitle ~= "" then
    script = script .. ' subtitle "' .. applescript_escape(subtitle) .. '"'
  end
  local result, err = rex.exec({ "/usr/bin/osascript", "-e", script }, { timeout = 10 })
  if result == nil then
    print("[" .. stamp() .. "] notification failed: " .. tostring(err))
    return false
  end
  if not result.ok then
    local message = trim(result.stderr)
    if message == "" then
      message = "exit " .. tostring(result.code)
    end
    print("[" .. stamp() .. "] notification failed: " .. message)
    return false
  end
  return true
end

local function repo_name(pr)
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

local function author_login(pr)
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

local function fetch_prs()
  local gh = resolve_gh()
  local result, err = rex.exec({
    gh,
    "search",
    "prs",
    "user-review-requested:@me",
    "--state=open",
    "--limit",
    "100",
    "--json",
    "repository,number,title,author,url,isDraft,updatedAt",
  }, { timeout = 20 })

  if result == nil then
    return nil, err or ("gh did not start: " .. gh)
  end
  if not result.ok then
    local message = trim(result.stderr)
    if message == "" then
      message = trim(result.stdout)
    end
    if result.timed_out then
      message = "gh timed out"
    end
    if message == "" then
      message = "exit " .. tostring(result.code)
    end
    return nil, message
  end

  local prs, decode_err = rex.json.decode(result.stdout)
  if type(prs) ~= "table" then
    return nil, decode_err or "unexpected JSON"
  end

  local list = {}
  local seen_url = {}
  for _, pr in ipairs(prs) do
    if type(pr) == "table" and type(pr.url) == "string" and pr.url ~= "" and not seen_url[pr.url] then
      seen_url[pr.url] = true
      table.insert(list, pr)
    end
  end
  return list
end

local function url_set(prs)
  local set = {}
  for _, pr in ipairs(prs) do
    set[pr.url] = true
  end
  return set
end

local function notify_pr(pr)
  local repo = repo_name(pr)
  local author = author_login(pr)
  local subtitle = ""
  if repo ~= "" and author ~= "" then
    subtitle = repo .. " · @" .. author
  elseif repo ~= "" then
    subtitle = repo
  elseif author ~= "" then
    subtitle = "@" .. author
  end

  local number = ""
  if pr.number ~= nil then
    number = "#" .. tostring(pr.number) .. " "
  end
  local title = type(pr.title) == "string" and pr.title or pr.url
  local text = number .. title
  if pr.isDraft then
    text = "[Draft] " .. text
  end
  notify("GitHub PR レビュー依頼", subtitle, text)
end

local args = rex.args or {}

if truthy(args.test) then
  local ok = notify("GitHub Review Watcher", "", "通知テスト成功")
  if not ok then
    rex.stop(1)
  end
  print("[" .. stamp() .. "] Sent test notification")
  return
end

local interval = tonumber(args.interval) or 60
if interval < 15 then
  interval = 15
end

local once = truthy(args.once)
local seen = {}
local baseline_done = false

local function check()
  local prs, err = fetch_prs()
  if prs == nil then
    print("[" .. stamp() .. "] warning: could not fetch review PRs: " .. tostring(err))
    return false
  end

  if not baseline_done then
    seen = url_set(prs)
    baseline_done = true
    print(
      "["
        .. stamp()
        .. "] Watching GitHub direct review requests (interval: "
        .. tostring(interval)
        .. "s, baseline: "
        .. tostring(#prs)
        .. " PRs)"
    )
    return true
  end

  for _, pr in ipairs(prs) do
    if not seen[pr.url] then
      notify_pr(pr)
      print("[" .. stamp() .. "] New review request: " .. pr.url)
    end
  end
  seen = url_set(prs)
  return true
end

local ok = check()

if once then
  if not ok then
    rex.stop(1)
  end
  return
end

rex.every(interval, function()
  check()
end)
