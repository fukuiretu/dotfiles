-- recent_dirs.lua
-- Pick a recently visited directory from zsh's cdr record and cd into it.
-- Loaded from init.lua with require("recent_dirs").
-- Command Palette: "Shell: Jump to Recent Directory" (action name: recent_dirs)

local TERMINAL = "com.superlogical.terminal"
local PICK_LIMIT = 2000
local PALETTE_TITLE = "Shell: Jump to Recent Directory"
local EMPTY_ID = "__recent_dirs_empty__"

local function sh_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function has_control_chars(s)
  if type(s) ~= "string" then
    return true
  end
  for i = 1, #s do
    local b = s:byte(i)
    if b < 32 or b == 127 then
      return true
    end
  end
  return false
end

local function is_dir(path)
  if type(path) ~= "string" or path:sub(1, 1) ~= "/" then
    return false
  end
  local result = rex.exec({ "/bin/test", "-d", path }, { timeout = 5 })
  return result ~= nil and result.ok
end

local function strip_trailing_slash(path)
  if type(path) ~= "string" or path == "/" then
    return path
  end
  return (path:gsub("/+$", ""))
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
  return strip_trailing_slash(pwd)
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
      return strip_trailing_slash(cwd)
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

local function recent_dirs_path()
  local zdotdir = os.getenv("ZDOTDIR")
  if type(zdotdir) == "string" and zdotdir ~= "" then
    return zdotdir .. "/.chpwd-recent-dirs"
  end
  local home = os.getenv("HOME")
  if type(home) == "string" and home ~= "" then
    return home .. "/.chpwd-recent-dirs"
  end
  return nil
end

-- Unquote a zsh $'...' string body written by ${(qqqq)}.
local function unescape_ansi_c(s)
  local out = {}
  local i = 1
  local n = #s
  while i <= n do
    local c = s:sub(i, i)
    if c ~= "\\" then
      out[#out + 1] = c
      i = i + 1
    else
      local n1 = s:sub(i + 1, i + 1)
      if n1 == "" then
        out[#out + 1] = "\\"
        i = i + 1
      elseif n1 == "a" then
        out[#out + 1] = "\a"
        i = i + 2
      elseif n1 == "b" then
        out[#out + 1] = "\b"
        i = i + 2
      elseif n1 == "e" or n1 == "E" then
        out[#out + 1] = "\027"
        i = i + 2
      elseif n1 == "f" then
        out[#out + 1] = "\f"
        i = i + 2
      elseif n1 == "n" then
        out[#out + 1] = "\n"
        i = i + 2
      elseif n1 == "r" then
        out[#out + 1] = "\r"
        i = i + 2
      elseif n1 == "t" then
        out[#out + 1] = "\t"
        i = i + 2
      elseif n1 == "v" then
        out[#out + 1] = "\v"
        i = i + 2
      elseif n1 == "x" then
        local hex = s:match("^(%x%x?)", i + 2)
        if hex then
          out[#out + 1] = string.char(tonumber(hex, 16))
          i = i + 2 + #hex
        else
          out[#out + 1] = "x"
          i = i + 2
        end
      elseif n1:match("[0-7]") then
        local oct = s:match("^([0-7][0-7]?[0-7]?)", i + 1)
        out[#out + 1] = string.char(tonumber(oct, 8) % 256)
        i = i + 1 + #oct
      else
        out[#out + 1] = n1
        i = i + 2
      end
    end
  end
  return table.concat(out)
end

local function unquote_dir_line(line)
  if type(line) ~= "string" then
    return nil
  end
  line = line:gsub("\r$", "")
  if line == "" then
    return nil
  end
  if line:sub(1, 2) == "$'" and line:sub(-1) == "'" and #line >= 3 then
    return unescape_ansi_c(line:sub(3, -2))
  end
  return line
end

local function parse_recent_dirs_text(text)
  local dirs = {}
  local seen = {}
  if type(text) ~= "string" or text == "" then
    return dirs
  end
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local path = unquote_dir_line(line)
    if path ~= nil and path ~= "" and path:sub(1, 1) == "/" and not has_control_chars(path) and seen[path] == nil then
      seen[path] = true
      table.insert(dirs, path)
      if #dirs >= PICK_LIMIT then
        break
      end
    end
  end
  return dirs
end

-- Returns dirs, or nil when there is no record yet.
local function read_recent_dirs()
  local path = recent_dirs_path()
  if path == nil then
    return nil
  end
  local f = io.open(path, "rb")
  if f == nil then
    return nil
  end
  local text = f:read("*a")
  f:close()
  if text == nil then
    return nil
  end
  return parse_recent_dirs_text(text)
end

local function dir_title(path)
  local name = path:match("([^/]+)$")
  if name == nil or name == "" then
    return path
  end
  return name
end

local function items_from_dirs(dirs, cwd)
  local items = {}
  local current = strip_trailing_slash(cwd)
  for _, path in ipairs(dirs) do
    local normalized = strip_trailing_slash(path)
    if normalized ~= current and not has_control_chars(normalized) and is_dir(normalized) then
      table.insert(items, {
        id = normalized,
        title = dir_title(normalized),
        subtitle = normalized,
        icon = "folder",
      })
      if #items >= PICK_LIMIT then
        break
      end
    end
  end
  return items
end

local function show_notice(title, subtitle, id)
  rex.ui.pick {
    title = PALETTE_TITLE,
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

-- 入力途中行を消してから cd を実行する parts。
local function build_cd_parts(path)
  return {
    { key = "ctrl+a" },
    { key = "ctrl+k" },
    { text = "cd -- " .. sh_quote(path) },
    { key = "enter" },
  }
end

local function write_terminal(ctx, data)
  local args = terminal_args(ctx, { data = data })
  local _, err = rex.block.call(TERMINAL, "write", args)
  if err ~= nil then
    rex.log("error", "recent_dirs: write failed: " .. tostring(err))
    return false, err
  end
  return true
end

local function cd_to_dir(ctx, path)
  if has_control_chars(path) then
    return false
  end
  local args = terminal_args(ctx, { parts = build_cd_parts(path) })
  local _, err = rex.block.call(TERMINAL, "input", args)
  if err == nil then
    return true
  end
  rex.log("error", "recent_dirs: input failed: " .. tostring(err))
  -- フォールバック: ctrl+a / ctrl+k 相当のバイトで行を消してから write。
  return write_terminal(ctx, "\001\011" .. "cd -- " .. sh_quote(path) .. "\r")
end

rex.action {
  name = "recent_dirs",
  title = PALETTE_TITLE,
  description = "zsh が記録した最近訪れたディレクトリを選び、今のターミナルで cd する",
  category = "Shell",
  keywords = "cdr recent dirs directory cd chpwd zsh",
  run = function(ctx, _args)
    local dirs = read_recent_dirs()
    if dirs == nil or #dirs == 0 then
      show_notice("最近訪れたディレクトリの記録がありません", "~/.chpwd-recent-dirs", EMPTY_ID)
      return
    end

    local cwd = focused_cwd(ctx)
    local items = items_from_dirs(dirs, cwd)
    if #items == 0 then
      show_notice("最近訪れたディレクトリの記録がありません", "~/.chpwd-recent-dirs", EMPTY_ID)
      return
    end

    local picked, why = rex.ui.pick {
      title = PALETTE_TITLE,
      placeholder = "ディレクトリを絞り込み",
      items = items,
    }
    if picked == nil then
      if why ~= nil and why ~= "cancelled" then
        rex.log("warn", "recent_dirs: pick failed: " .. tostring(why))
      end
      return
    end
    if picked == EMPTY_ID then
      return
    end

    local known = false
    for _, item in ipairs(items) do
      if item.id == picked then
        known = true
        break
      end
    end
    if not known then
      return
    end
    cd_to_dir(ctx, picked)
  end,
}

return {
  sh_quote = sh_quote,
  has_control_chars = has_control_chars,
  unquote_dir_line = unquote_dir_line,
  parse_recent_dirs_text = parse_recent_dirs_text,
  build_cd_parts = build_cd_parts,
  items_from_dirs = items_from_dirs,
}
