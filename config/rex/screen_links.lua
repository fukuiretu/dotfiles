-- screen_links.lua
-- Pick a URL or file path from the focused terminal's screen.
-- Loaded from init.lua with require("screen_links").
-- Command Palette: "Shell: Pick URL or Path on Screen" (action name: screen_links)

local OPEN_CANDIDATES = {
  "/usr/bin/open",
  "/usr/bin/xdg-open",
}

local TERMINAL = "com.superlogical.terminal"
local PICK_LIMIT = 2000
local MAX_ROWS = 500
local DEFAULT_ROWS = 50
local MAX_BYTES = 65536
local MAX_CANDIDATES = 2000
local MAX_LENGTH = 4096
local PALETTE_TITLE = "Shell: Pick URL or Path on Screen"
local ERROR_ID = "__screen_links_error__"
local EMPTY_ID = "__screen_links_empty__"

-- Prints the 1-based position of every argument that exists.
local EXISTS_SCRIPT = 'i=0; for p do i=$((i+1)); if [ -e "$p" ]; then echo "$i"; fi; done'

-- Non-ASCII punctuation and box drawing that end a path.
local SEPARATORS = {
  "、",
  "。",
  "，",
  "：",
  "（",
  "）",
  "「",
  "」",
  "『",
  "』",
  "【",
  "】",
  "　",
  "“",
  "”",
  "‘",
  "’",
  "…",
  "→",
  "│",
  "┃",
  "─",
  "❯",
  "➜",
}

local function file_exists(path)
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function resolve_open()
  for _, path in ipairs(OPEN_CANDIDATES) do
    if file_exists(path) then
      return path
    end
  end
  return "xdg-open"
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

local function show_notice(title, subtitle, id)
  rex.ui.pick {
    title = PALETTE_TITLE,
    items = {
      {
        id = id,
        title = title,
        subtitle = tostring(subtitle),
        icon = "link",
      },
    },
  }
end

local function exec_error(name, result, err)
  if result == nil then
    return name .. " を実行できませんでした: " .. tostring(err)
  end
  if result.timed_out then
    return name .. " がタイムアウトしました"
  end
  local message = trim(result.stderr)
  if message == "" then
    message = trim(result.stdout)
  end
  if message == "" then
    message = "終了コード " .. tostring(result.code)
  end
  return (message:match("[^\r\n]+"))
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
  if pwd == "" or pwd:sub(1, 1) ~= "/" or pwd:find("%c") then
    return nil
  end
  return pwd
end

local function focused_cwd(ctx)
  local args = terminal_args(ctx)

  -- OSC 7 is often missing, so terminal.pwd can be {}.
  local reported = rex.block.call(TERMINAL, "pwd", args)
  if type(reported) == "table" then
    local pwd = decode_pwd(reported.pwd)
    if pwd ~= nil then
      return pwd
    end
  end

  local proc = rex.block.call(TERMINAL, "process", args)
  if type(proc) ~= "table" then
    return nil
  end
  local procs = {}
  if type(proc.foreground) == "table" then
    table.insert(procs, proc.foreground)
  end
  if type(proc.child) == "table" then
    table.insert(procs, proc.child)
  end
  if type(proc.ancestors) == "table" then
    for _, ancestor in ipairs(proc.ancestors) do
      if type(ancestor) == "table" then
        table.insert(procs, ancestor)
      end
    end
  end
  for _, p in ipairs(procs) do
    if type(p.cwd) == "string" and p.cwd:sub(1, 1) == "/" then
      return p.cwd
    end
  end
  return nil
end

-- The last `rows` lines of text, top to bottom.
local function last_lines(text, rows)
  local lines = {}
  local stop = #text
  if text:sub(stop, stop) == "\n" then
    stop = stop - 1
  end
  while stop > 0 and #lines < rows do
    local start = stop
    while start > 0 and text:byte(start) ~= 10 do
      start = start - 1
    end
    table.insert(lines, 1, text:sub(start + 1, stop))
    stop = start - 1
  end
  return lines
end

-- Reads at most the tail of the output, so a long scrollback is never loaded.
local function read_tail(ctx, reply)
  if type(reply.total) ~= "number" then
    return nil, "画面の長さを取得できませんでした"
  end
  local offset = math.max(0, reply.total - MAX_BYTES)
  local start = offset
  local chunks = {}
  while offset < reply.total do
    local part, err = rex.block.call(
      TERMINAL,
      "blob_read",
      terminal_args(ctx, {
        id = reply.id,
        offset = offset,
        max_bytes = MAX_BYTES * 2,
      })
    )
    if type(part) ~= "table" or type(part.data) ~= "string" then
      return nil, err or "画面の続きを読み込めませんでした"
    end
    if part.data == "" then
      break
    end
    table.insert(chunks, part.data)
    offset = offset + #part.data
    if part.eof then
      break
    end
  end
  local text = table.concat(chunks)
  if start > 0 then
    -- The first line was cut in the middle.
    local newline = text:find("\n", 1, true)
    text = newline and text:sub(newline + 1) or ""
  end
  return text
end

local function read_screen(ctx)
  local reply, err = rex.block.call(
    TERMINAL,
    "format",
    terminal_args(ctx, {
      format = "text",
      area = { from = { tag = "active", x = 0, y = 0 } },
      trim = true,
      unwrap = true,
      max_bytes = MAX_BYTES,
    })
  )
  if type(reply) ~= "table" or type(reply.content) ~= "string" then
    return nil, err or "想定外の応答でした"
  end
  local text = reply.content
  if reply.id ~= nil then
    text, err = read_tail(ctx, reply)
    if text == nil then
      return nil, err
    end
  end

  -- Older servers ignore `area` and include the scrollback.
  local rows = DEFAULT_ROWS
  local size = rex.block.call(TERMINAL, "size", terminal_args(ctx))
  if type(size) == "table" and type(size.rows) == "number" and size.rows > 0 then
    rows = math.min(size.rows, MAX_ROWS)
  end
  return last_lines(text, rows)
end

local OPENERS = { [")"] = "(", ["]"] = "[", ["}"] = "{" }

local function count(s, char)
  local _, n = s:gsub("%" .. char, "")
  return n
end

-- Cuts a URL at a closing bracket it never opened and strips trailing
-- punctuation. Brackets the URL opened itself, as in [::1], are kept.
local function clean_url(raw)
  local depth = { ["("] = 0, ["["] = 0, ["{"] = 0 }
  local url = raw
  for i = 1, #raw do
    local c = raw:sub(i, i)
    if depth[c] then
      depth[c] = depth[c] + 1
    elseif OPENERS[c] then
      local opener = OPENERS[c]
      if depth[opener] == 0 then
        url = raw:sub(1, i - 1)
        break
      end
      depth[opener] = depth[opener] - 1
    end
  end
  return (url:gsub("[.,;:!?*]+$", ""))
end

local function looks_like_path(path)
  if path == "" or #path > MAX_LENGTH or path:find("%c") then
    return false
  end
  if path:find("://", 1, true) or not path:find("[%a\128-\255]") then
    return false
  end
  if path:find("/", 1, true) then
    return true
  end
  -- Bare names need an extension or a leading dot.
  return path:find("[^.]%.[%a\128-\255]") ~= nil or path:find("^%.[%a_]") ~= nil
end

local function strip_path(path)
  path = path:gsub("^[%(%[{'*]+", "")
  while true do
    local before = path
    path = path:gsub("[.,;:!?'*]+$", "")
    path = path:gsub(":%d+:%d+$", ""):gsub(":%d+$", "")
    local last = path:sub(-1)
    local opener = OPENERS[last]
    if opener and count(path, last) > count(path, opener) then
      path = path:sub(1, -2)
    end
    if path == before then
      return path
    end
  end
end

-- Spellings of one token to try, most literal first.
local function path_variants(token)
  local variants = {}
  local seen = {}
  local function add(path)
    if path ~= nil and not seen[path] and looks_like_path(path) then
      seen[path] = true
      table.insert(variants, path)
    end
  end
  add(token)
  local stripped = strip_path(token)
  add(stripped)
  local after_eq = stripped:match("^[^=]*=(.+)$")
  if after_eq then
    add(strip_path(after_eq))
  end
  local after_colon = stripped:match("^[^:/]+:(.+)$")
  if after_colon then
    add(strip_path(after_colon))
  end
  return variants
end

local function add_paths(found, text)
  if text:find("[\128-\255]") then
    for _, sep in ipairs(SEPARATORS) do
      text = text:gsub(sep, " ")
    end
  end
  for token in text:gmatch('[^%s"<>|`]+') do
    local variants = path_variants(token)
    if #variants > 0 then
      table.insert(found, { kind = "path", variants = variants })
    end
  end
end

-- URLs and path candidates on one line, left to right.
local function scan_line(line)
  local found = {}
  local lower = line:lower()
  local pos = 1
  while true do
    local s, e = lower:find("https?://", pos)
    if s == nil then
      break
    end
    if s > 1 and lower:sub(s - 1, s - 1):find("[%w]") then
      add_paths(found, line:sub(pos, e))
      pos = e + 1
    else
      add_paths(found, line:sub(pos, s - 1))
      local raw = line:sub(s):match("^[^%s%c\"'<>`|\\^\128-\255]+")
      local url = clean_url(raw)
      if #url > e - s + 1 and #url <= MAX_LENGTH then
        table.insert(found, { kind = "url", value = url })
      end
      pos = s + math.max(#url, e - s + 1)
    end
  end
  add_paths(found, line:sub(pos))
  return found
end

-- Returns the text to insert and the absolute path to check.
local function resolve_path(path, cwd, home)
  if path:sub(1, 1) == "/" then
    return path, path
  end
  if path:sub(1, 2) == "~/" then
    if home == nil then
      return nil
    end
    -- Quoted, ~ would not expand, so insert the expanded path.
    local full = home:gsub("/$", "") .. path:sub(2)
    return full, full
  end
  if path:sub(1, 1) == "~" or cwd == nil then
    return nil
  end
  return path, cwd:gsub("/$", "") .. "/" .. path
end

local function existing_paths(paths)
  local exists = {}
  if #paths == 0 then
    return exists
  end
  local argv = { "/bin/sh", "-c", EXISTS_SCRIPT, "sh" }
  for _, path in ipairs(paths) do
    table.insert(argv, path)
  end
  local result, err = rex.exec(argv, { timeout = 10 })
  if result == nil or not result.ok then
    return nil, exec_error("sh", result, err)
  end
  for n in (result.stdout or ""):gmatch("%d+") do
    local path = paths[tonumber(n)]
    if path ~= nil then
      exists[path] = true
    end
  end
  return exists
end

-- Newest line first, without duplicates. Only existing paths are kept.
local function extract_links(lines, cwd, home, limit)
  limit = limit or PICK_LIMIT
  local found = {}
  local to_check = {}
  local queued = {}
  for i = #lines, 1, -1 do
    for _, entry in ipairs(scan_line(lines[i])) do
      table.insert(found, entry)
      for _, variant in ipairs(entry.variants or {}) do
        local _, full = resolve_path(variant, cwd, home)
        if full ~= nil and not queued[full] and #to_check < MAX_CANDIDATES then
          queued[full] = true
          table.insert(to_check, full)
        end
      end
    end
  end

  local exists, err = existing_paths(to_check)
  if exists == nil then
    return nil, err
  end

  local links = {}
  local seen = {}
  for _, entry in ipairs(found) do
    local value = entry.value
    for _, variant in ipairs(entry.variants or {}) do
      local shown, full = resolve_path(variant, cwd, home)
      if full ~= nil and exists[full] then
        value = shown
        break
      end
    end
    if value ~= nil and not seen[value] then
      seen[value] = true
      table.insert(links, { kind = entry.kind, value = value })
      if #links >= limit then
        break
      end
    end
  end
  return links
end

local function open_url(url)
  local result, err = rex.exec({ resolve_open(), url }, { timeout = 10 })
  if result == nil or not result.ok then
    return false, exec_error("open", result, err)
  end
  return true
end

-- Inserts at the cursor and keeps what was already typed. Never sends enter.
local function insert_path(ctx, path)
  local quoted = sh_quote(path)
  local _, err = rex.block.call(
    TERMINAL,
    "input",
    terminal_args(ctx, {
      parts = { { paste = quoted } },
    })
  )
  if err == nil then
    return true
  end
  rex.log("warn", "screen_links: input failed: " .. tostring(err))
  -- Older servers have no `input`. Paths hold no control characters.
  local _, write_err = rex.block.call(
    TERMINAL,
    "write",
    terminal_args(ctx, {
      data = quoted,
    })
  )
  if write_err ~= nil then
    return false, write_err
  end
  return true
end

rex.action {
  name = "screen_links",
  title = PALETTE_TITLE,
  description = "今のターミナルの画面から URL とパスを選ぶ。URL はブラウザで開き、パスは入力に挿入する（実行はしない）",
  category = "Shell",
  keywords = "url link path file screen open insert copy hints",
  run = function(ctx, _args)
    local lines, err = read_screen(ctx)
    if lines == nil then
      show_notice("画面の内容を読み込めませんでした", err, ERROR_ID)
      return
    end

    local cwd = focused_cwd(ctx)
    local home = os.getenv("HOME")
    if type(home) ~= "string" or home:sub(1, 1) ~= "/" then
      home = nil
    end
    local links, check_err = extract_links(lines, cwd, home, PICK_LIMIT)
    if links == nil then
      show_notice("パスの存在を確認できませんでした", check_err, ERROR_ID)
      return
    end
    if #links == 0 then
      local reason = "フォーカス中のターミナルの画面に URL も実在するパスもありません"
      if cwd == nil then
        reason = "作業ディレクトリを取得できず、相対パスを確認できませんでした"
      end
      show_notice("URL もパスも見つかりませんでした", reason, EMPTY_ID)
      return
    end

    local items = {}
    local by_id = {}
    for i, link in ipairs(links) do
      local id = tostring(i)
      local is_url = link.kind == "url"
      items[i] = {
        id = id,
        title = link.value,
        subtitle = is_url and "ブラウザで開く" or "入力に挿入",
        icon = is_url and "globe" or "document",
      }
      by_id[id] = link
    end

    local picked, why = rex.ui.pick {
      title = PALETTE_TITLE,
      placeholder = "URL やパスを絞り込み",
      items = items,
    }
    if picked == nil then
      if why ~= nil and why ~= "cancelled" then
        rex.log("warn", "screen_links: pick failed: " .. tostring(why))
      end
      return
    end
    local link = type(picked) == "string" and by_id[picked] or nil
    if link == nil then
      return
    end

    if link.kind == "url" then
      local ok, open_err = open_url(link.value)
      if not ok then
        show_notice("URL を開けませんでした", open_err, ERROR_ID)
      end
      return
    end
    local ok, insert_err = insert_path(ctx, link.value)
    if not ok then
      show_notice("パスを挿入できませんでした", insert_err, ERROR_ID)
    end
  end,
}

return {
  PICK_LIMIT = PICK_LIMIT,
}
