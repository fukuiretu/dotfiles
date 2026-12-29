-- kill_port.lua
-- Pick a TCP listening process and send SIGTERM after confirmation.
-- Loaded from init.lua with require("kill_port").
-- Command Palette: "Ports: Kill Listening Process" (action name: kill_port)

local LSOF_CANDIDATES = {
  "/usr/sbin/lsof",
  "/usr/bin/lsof",
}

local PS_CANDIDATES = {
  "/bin/ps",
  "/usr/bin/ps",
}

local KILL_CANDIDATES = {
  "/bin/kill",
  "/usr/bin/kill",
}

local PICK_LIMIT = 2000
local MAX_PID = 2147483647
local PALETTE_TITLE = "Ports: Kill Listening Process"
local ERROR_ID = "__kill_port_error__"
local EMPTY_ID = "__kill_port_empty__"
local CONFIRM_ID = "__kill_port_confirm__"
local REPLACED_ID = "__kill_port_replaced__"
local KILL_ERROR_ID = "__kill_port_kill_error__"

local function file_exists(path)
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function resolve_bin(candidates, fallback)
  for _, path in ipairs(candidates) do
    if file_exists(path) then
      return path
    end
  end
  return fallback
end

local function resolve_lsof()
  return resolve_bin(LSOF_CANDIDATES, "lsof")
end

local function resolve_ps()
  return resolve_bin(PS_CANDIDATES, "ps")
end

local function resolve_kill()
  return resolve_bin(KILL_CANDIDATES, "kill")
end

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function show_notice(title, subtitle, id)
  rex.ui.pick{
    title = PALETTE_TITLE,
    items = {
      {
        id = id,
        title = title,
        subtitle = subtitle,
        icon = "server",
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
  message = message:match("[^\r\n]+")
  if message:sub(1, #name + 1) == name .. ":" then
    return message
  end
  return name .. ": " .. message
end

-- kill treats 0 and negative numbers as process groups, and 1 is init/launchd.
local function valid_pid(pid)
  return type(pid) == "number"
    and pid > 1
    and pid <= MAX_PID
    and pid == math.floor(pid)
end

local function parse_pid(text)
  local pid = text:match("^%d+$") and tonumber(text)
  if valid_pid(pid) then
    return pid
  end
  return nil
end

local function listener_id(pid, port)
  return tostring(pid) .. ":" .. tostring(port)
end

-- Parse `lsof -Fpcn` field output. Same pid+port on IPv4 and IPv6 is one row.
local function parse_lsof_fields(stdout, limit)
  limit = limit or PICK_LIMIT
  local listeners = {}
  local seen = {}
  if type(stdout) ~= "string" or stdout == "" then
    return listeners
  end

  local pid = nil
  local command = ""
  for line in stdout:gmatch("[^\r\n]+") do
    local tag = line:sub(1, 1)
    local value = line:sub(2)
    if tag == "p" then
      pid = parse_pid(value)
      command = ""
    elseif tag == "c" then
      command = trim(value)
    elseif tag == "n" and pid ~= nil then
      local name = value:gsub("%s*%(LISTEN%)%s*$", "")
      local port = tonumber(name:match(":(%d+)$"))
      if port ~= nil then
        local id = listener_id(pid, port)
        if seen[id] == nil then
          seen[id] = true
          table.insert(listeners, {
            id = id,
            pid = pid,
            port = port,
            command = command,
            started = "",
          })
          if #listeners >= limit then
            break
          end
        end
      end
    end
  end
  return listeners
end

local function parse_ps_lstart(stdout)
  local started = {}
  if type(stdout) ~= "string" or stdout == "" then
    return started
  end
  for line in stdout:gmatch("[^\r\n]+") do
    local pid, lstart = trim(line):match("^(%d+)%s+(.+)$")
    if pid ~= nil then
      started[tonumber(pid)] = trim(lstart)
    end
  end
  return started
end

local function items_from_listeners(listeners)
  local items = {}
  local by_id = {}
  for _, listener in ipairs(listeners) do
    local title = ":" .. tostring(listener.port)
      .. "  "
      .. listener.command
      .. "  PID "
      .. tostring(listener.pid)
    local item = {
      id = listener.id,
      title = title,
      subtitle = "PID " .. tostring(listener.pid),
      detail = tostring(listener.port),
      icon = "server",
    }
    table.insert(items, item)
    by_id[listener.id] = listener
  end
  return items, by_id
end

local function identities_match(listed, current)
  if type(listed) ~= "table" or type(current) ~= "table" then
    return false
  end
  if listed.pid ~= current.pid or listed.port ~= current.port then
    return false
  end
  if listed.command ~= current.command then
    return false
  end
  if type(listed.started) ~= "string" or listed.started == "" then
    return false
  end
  return listed.started == current.started
end

local function find_listener(listeners, pid, port)
  if type(listeners) ~= "table" then
    return nil
  end
  for _, listener in ipairs(listeners) do
    if listener.pid == pid and listener.port == port then
      return listener
    end
  end
  return nil
end

local function choice_from_pick(picked)
  if type(picked) ~= "string" or picked == "" then
    return nil
  end
  if picked == ERROR_ID
    or picked == EMPTY_ID
    or picked == CONFIRM_ID
    or picked == REPLACED_ID
    or picked == KILL_ERROR_ID then
    return nil
  end
  return picked
end

local function confirmed_kill(picked)
  return picked == CONFIRM_ID
end

-- Returns pid -> start time. A pid missing from the result has already exited.
local function read_start_times(listeners)
  local pids = {}
  local seen = {}
  for _, listener in ipairs(listeners) do
    if seen[listener.pid] == nil then
      seen[listener.pid] = true
      table.insert(pids, string.format("%d", listener.pid))
    end
  end
  local result, err = rex.exec({
    resolve_ps(),
    "-p",
    table.concat(pids, ","),
    "-o",
    "pid=,lstart=",
  }, { timeout = 10 })
  if result == nil or result.timed_out then
    return nil, exec_error("ps", result, err)
  end
  local started = parse_ps_lstart(result.stdout)
  if next(started) ~= nil and result.ok then
    return started
  end
  -- ps exits 1 without a message when every pid has exited.
  if result.code == 1 and trim(result.stdout) == "" and trim(result.stderr) == "" then
    return {}
  end
  return nil, exec_error("ps", result, err)
end

-- lsof exits 1 both when nothing matches and when it fails. Only a failure
-- leaves a message that is not a warning.
local function lsof_failure(stderr)
  local in_warning = false
  for line in (stderr or ""):gmatch("[^\r\n]+") do
    if line:find("WARNING", 1, true)
      or line:find("can't get argument buffer", 1, true) then
      in_warning = true
    elseif trim(line) ~= "" and not (in_warning and line:match("^%s")) then
      return trim(line)
    end
  end
  return nil
end

-- With pid, only that process is read.
local function run_lsof(pid)
  local argv = { resolve_lsof(), "-nPw", "+c", "0" }
  if pid ~= nil then
    table.insert(argv, "-a")
    table.insert(argv, "-p")
    table.insert(argv, string.format("%d", pid))
  end
  table.insert(argv, "-iTCP")
  table.insert(argv, "-sTCP:LISTEN")
  table.insert(argv, "-Fpcn")

  local result, err = rex.exec(argv, { timeout = 15 })
  if result == nil or result.timed_out or (not result.ok and result.code ~= 1) then
    return nil, exec_error("lsof", result, err)
  end
  local listeners = parse_lsof_fields(result.stdout, PICK_LIMIT)
  if #listeners == 0 and not result.ok then
    local failure = lsof_failure(result.stderr)
    if failure ~= nil then
      return nil, failure
    end
  end
  return listeners
end

local function list_listeners(pid)
  local listeners, err = run_lsof(pid)
  if listeners == nil or #listeners == 0 then
    return listeners, err
  end
  local started, ps_err = read_start_times(listeners)
  if started == nil then
    return nil, ps_err
  end
  local alive = {}
  for _, listener in ipairs(listeners) do
    listener.started = started[listener.pid]
    if listener.started ~= nil then
      table.insert(alive, listener)
    end
  end
  table.sort(alive, function(a, b)
    if a.port ~= b.port then
      return a.port < b.port
    end
    return a.pid < b.pid
  end)
  return alive
end

-- With ctx.server set, rex.call goes to that remote server, whose pid means
-- nothing on this machine.
local function rex_server_pid(ctx)
  if ctx ~= nil and ctx.server ~= nil then
    return nil
  end
  local status, err = rex.call("server.status")
  if type(status) ~= "table" or not valid_pid(status.pid) then
    rex.log("warn", "kill_port: server pid unavailable: " .. tostring(err))
    return nil
  end
  return status.pid
end

local function without_pid(listeners, pid)
  local rest = {}
  for _, listener in ipairs(listeners) do
    if listener.pid ~= pid then
      table.insert(rest, listener)
    end
  end
  return rest
end

local function confirm_subtitle(listeners, listed)
  local text = ":" .. tostring(listed.port)
    .. "  "
    .. listed.command
    .. "  PID "
    .. tostring(listed.pid)
  local others = {}
  for _, listener in ipairs(listeners) do
    if listener.pid == listed.pid and listener.port ~= listed.port then
      table.insert(others, ":" .. tostring(listener.port))
    end
  end
  if #others > 0 then
    text = text .. "  他のポートも停止: " .. table.concat(others, ", ")
  end
  return text
end

-- Confirm is the caller's job. This re-reads identity and sends SIGTERM only
-- when the listed pid+port+command+start time still match.
local function terminate_listed(listed)
  if type(listed) ~= "table" or not valid_pid(listed.pid) then
    return false, "PID が不正です"
  end
  local listeners, err = list_listeners(listed.pid)
  if listeners == nil then
    return false, err
  end
  if not identities_match(listed, find_listener(listeners, listed.pid, listed.port)) then
    return false, "replaced"
  end

  local result, kill_err = rex.exec({
    resolve_kill(),
    "-TERM",
    "--",
    string.format("%d", listed.pid),
  }, { timeout = 5 })
  if result == nil or not result.ok then
    return false, exec_error("kill", result, kill_err)
  end
  return true
end

rex.action{
  name = "kill_port",
  title = PALETTE_TITLE,
  description = "TCPで待ち受け中のプロセスを一覧し、選んだものを確認してから SIGTERM する",
  category = "Ports",
  keywords = "port tcp listen kill pid process server",
  run = function(ctx, args)
    local listeners, err = list_listeners()
    if listeners == nil then
      show_notice("ポート一覧を取得できませんでした", err, ERROR_ID)
      return
    end
    listeners = without_pid(listeners, rex_server_pid(ctx))
    if #listeners == 0 then
      show_notice(
        "待ち受け中のTCPポートはありません",
        "lsof -nP -iTCP -sTCP:LISTEN",
        EMPTY_ID
      )
      return
    end

    local items, by_id = items_from_listeners(listeners)
    local picked, why = rex.ui.pick{
      title = PALETTE_TITLE,
      placeholder = "ポート、プロセス名、PID で絞り込み",
      items = items,
    }
    if picked == nil then
      if why ~= nil and why ~= "cancelled" then
        rex.log("warn", "kill_port: pick failed: " .. tostring(why))
      end
      return
    end

    local id = choice_from_pick(picked)
    if id == nil then
      return
    end
    local listed = by_id[id]
    if listed == nil then
      return
    end

    local confirm, confirm_why = rex.ui.pick{
      title = "プロセスを終了しますか",
      placeholder = "確認",
      confirm = "SIGTERM を送る",
      items = {
        {
          id = CONFIRM_ID,
          title = "SIGTERM を送る",
          subtitle = confirm_subtitle(listeners, listed),
          icon = "server",
        },
      },
    }
    if confirm == nil then
      if confirm_why ~= nil and confirm_why ~= "cancelled" then
        rex.log("warn", "kill_port: confirm failed: " .. tostring(confirm_why))
      end
      return
    end
    if not confirmed_kill(confirm) then
      return
    end

    local ok, kill_err = terminate_listed(listed)
    if ok then
      return
    end
    if kill_err == "replaced" then
      show_notice(
        "プロセスは既に終了したか、入れ替わっています",
        "PID " .. tostring(listed.pid) .. "  :" .. tostring(listed.port),
        REPLACED_ID
      )
      return
    end
    show_notice("プロセスを終了できませんでした", kill_err, KILL_ERROR_ID)
  end,
}

return {
  parse_lsof_fields = parse_lsof_fields,
  parse_ps_lstart = parse_ps_lstart,
  items_from_listeners = items_from_listeners,
  identities_match = identities_match,
  find_listener = find_listener,
  choice_from_pick = choice_from_pick,
  confirmed_kill = confirmed_kill,
  listener_id = listener_id,
  list_listeners = list_listeners,
  terminate_listed = terminate_listed,
  PICK_LIMIT = PICK_LIMIT,
  CONFIRM_ID = CONFIRM_ID,
}
