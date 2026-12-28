-- zsh_history.lua
-- Pick a recent zsh history command and insert it into the focused terminal.
-- Loaded from init.lua with require("zsh_history").
-- Command Palette: "Shell: Insert History Command" (action name: zsh_history)
-- Shortcut: ctrl+r

local TERMINAL = "com.superlogical.terminal"
local PICK_LIMIT = 2000

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function bxor(a, b)
  if bit and bit.bxor then
    return bit.bxor(a, b)
  end
  -- Portable fallback for local verification outside Rex (Lua 5.1 bit lib).
  local r, p = 0, 1
  a = math.floor(a)
  b = math.floor(b)
  while a > 0 or b > 0 do
    local abit = a % 2
    local bbit = b % 2
    if abit ~= bbit then
      r = r + p
    end
    a = math.floor(a / 2)
    b = math.floor(b / 2)
    p = p * 2
  end
  return r
end

local function history_path()
  local histfile = os.getenv("HISTFILE")
  if type(histfile) == "string" and histfile ~= "" then
    if histfile:sub(1, 2) == "~/" then
      local home = os.getenv("HOME") or ""
      return home .. histfile:sub(2)
    end
    return histfile
  end
  local home = os.getenv("HOME")
  if type(home) == "string" and home ~= "" then
    return home .. "/.zsh_history"
  end
  return nil
end

local function unescape_history(command)
  -- zsh stores metafied bytes as 0x83 + (byte XOR 0x20). Decode when present.
  if not command:find("\131", 1, true) then
    return command
  end
  local out = {}
  local i = 1
  local n = #command
  while i <= n do
    local b = command:byte(i)
    if b == 0x83 and i < n then
      out[#out + 1] = string.char(bxor(command:byte(i + 1), 0x20))
      i = i + 2
    else
      out[#out + 1] = command:sub(i, i)
      i = i + 1
    end
  end
  return table.concat(out)
end

local function strip_extended_prefix(entry)
  -- Extended history: ": <timestamp>:<duration>;<command>"
  -- Use gsub (not a $ anchored match) so multiline commands keep their newlines.
  local command, count = entry:gsub("^: %d+:%d+;", "", 1)
  if count > 0 then
    return command
  end
  return entry
end

-- Parse raw history text into newest-first, deduplicated commands
-- (most recent occurrence kept), capped at limit.
local function parse_history_text(text, limit)
  limit = limit or PICK_LIMIT
  if type(text) ~= "string" or text == "" then
    return {}
  end

  local entries = {}
  local current = nil
  for line in (text .. "\n"):gmatch("(.-)\n") do
    if current ~= nil then
      if current:sub(-1) == "\\" then
        current = current:sub(1, -2) .. "\n" .. line
      else
        entries[#entries + 1] = current
        current = line
      end
    else
      current = line
    end
  end
  if current ~= nil and current ~= "" then
    entries[#entries + 1] = current
  end

  local newest_first = {}
  local seen = {}
  for i = #entries, 1, -1 do
    local command = trim(unescape_history(strip_extended_prefix(entries[i])))
    if command ~= "" and seen[command] == nil then
      seen[command] = true
      newest_first[#newest_first + 1] = command
      if #newest_first >= limit then
        break
      end
    end
  end
  return newest_first
end

local function read_history_commands()
  local path = history_path()
  if path == nil then
    return nil, "HISTFILE / HOME が未設定です"
  end
  local f, open_err = io.open(path, "rb")
  if f == nil then
    return nil, open_err or ("履歴ファイルを開けません: " .. path)
  end
  local text = f:read("*a")
  f:close()
  if text == nil then
    return nil, "履歴ファイルを読めません: " .. path
  end
  return parse_history_text(text, PICK_LIMIT), path
end

local function show_notice(title, subtitle, id)
  rex.ui.pick{
    title = "Shell: Insert History Command",
    items = {
      {
        id = id,
        title = title,
        subtitle = subtitle,
        icon = "clock",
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

local function command_has_newline(command)
  return type(command) == "string" and command:find("\n", 1, true) ~= nil
end

-- modes の応答から bracketed_paste が有効かを判定する。
local function bracketed_paste_enabled(modes_result)
  if type(modes_result) ~= "table" then
    return false
  end
  local modes = modes_result.modes
  if type(modes) ~= "table" then
    modes = modes_result
  end
  for _, mode in ipairs(modes) do
    if type(mode) == "table" and mode.name == "bracketed_paste" then
      return mode.set == true
    end
  end
  return false
end

-- 入力途中行を消し、選択コマンドを paste で挿入する parts。
-- paste は bracketed paste 有効時に改行を accept-line にしない。
local function build_insert_parts(command)
  return {
    { key = "ctrl+a" },
    { key = "ctrl+k" },
    { paste = command },
  }
end

local function write_terminal(ctx, data)
  local args = terminal_args(ctx, { data = data })
  local _, err = rex.block.call(TERMINAL, "write", args)
  if err ~= nil then
    rex.log("error", "zsh_history: write failed: " .. tostring(err))
    return false, err
  end
  return true
end

local function insert_history_command(ctx, command)
  if command_has_newline(command) then
    local modes_result, modes_err = rex.block.call(TERMINAL, "modes", terminal_args(ctx))
    if modes_err ~= nil or not bracketed_paste_enabled(modes_result) then
      show_notice(
        "複数行コマンドを安全に挿入できません",
        "bracketed paste が無効なため、改行が実行になってしまいます",
        "__zsh_history_multiline_unsafe__"
      )
      rex.log(
        "warn",
        "zsh_history: refused multiline insert without bracketed paste: "
          .. tostring(modes_err)
      )
      return false
    end
  end

  local args = terminal_args(ctx, { parts = build_insert_parts(command) })
  local _, err = rex.block.call(TERMINAL, "input", args)
  if err == nil then
    return true
  end

  rex.log("error", "zsh_history: input failed: " .. tostring(err))
  if command_has_newline(command) then
    show_notice(
      "挿入に失敗しました",
      tostring(err),
      "__zsh_history_insert_error__"
    )
    return false
  end

  -- 単一行のみ: ctrl+a / ctrl+k 相当のバイトで行を消してから write する。
  return write_terminal(ctx, "\001\011" .. command)
end

rex.action{
  name = "zsh_history",
  title = "Shell: Insert History Command",
  description = "zsh のコマンド履歴から選び、今のターミナルのプロンプトに挿入する（実行はしない）",
  category = "Shell",
  keywords = "history shell zsh peco reverse search",
  run = function(ctx, args)
    local commands, err_or_path = read_history_commands()
    if commands == nil then
      show_notice("履歴を読み込めませんでした", err_or_path, "__zsh_history_error__")
      return
    end
    if #commands == 0 then
      show_notice(
        "履歴が空です",
        tostring(err_or_path),
        "__zsh_history_empty__"
      )
      return
    end

    local items = {}
    for i, command in ipairs(commands) do
      items[#items + 1] = {
        id = tostring(i),
        title = command,
        icon = "terminal",
      }
    end

    local picked = rex.ui.pick{
      title = "Shell: Insert History Command",
      placeholder = "履歴を絞り込み",
      items = items,
    }
    if picked == nil
      or picked == "__zsh_history_error__"
      or picked == "__zsh_history_empty__" then
      return
    end

    local index = tonumber(picked)
    local command = index and commands[index] or nil
    if command == nil or command == "" then
      return
    end

    insert_history_command(ctx, command)
  end,
}

rex.bind("ctrl+r", "zsh_history")

return {
  parse_history_text = parse_history_text,
  strip_extended_prefix = strip_extended_prefix,
  unescape_history = unescape_history,
  command_has_newline = command_has_newline,
  bracketed_paste_enabled = bracketed_paste_enabled,
  build_insert_parts = build_insert_parts,
}
