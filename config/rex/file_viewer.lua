-- file_viewer.lua
-- Open yazi in a left split pane, in the focused terminal's current directory.
-- Loaded from init.lua with require("file_viewer").
-- Command Palette: "Files: Open File Viewer (yazi)" (action name: file_viewer)

local YAZI_CANDIDATES = {
  "/opt/homebrew/bin/yazi",
  "/usr/local/bin/yazi",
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

local function resolve_yazi()
  for _, path in ipairs(YAZI_CANDIDATES) do
    if file_exists(path) then
      return path
    end
  end
  return "yazi"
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

local function viewer_layout(ctx)
  local yazi = resolve_yazi()
  local cwd = focused_cwd(ctx)
  local command = { yazi }
  if cwd ~= nil then
    table.insert(command, cwd)
  end
  local options = {
    command = command,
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

rex.action {
  name = "file_viewer",
  title = "Files: Open File Viewer (yazi)",
  description = "左ペインにファイルビューワー（yazi）を開く",
  category = "Files",
  keywords = "file viewer explorer tree sidebar yazi",
  run = function(ctx, _args)
    local layout = viewer_layout(ctx)
    local split_args = {
      direction = "horizontal",
      side = "before",
      ratio = 0.3,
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
      rex.log("error", "file_viewer: " .. tostring(split_err) .. " / " .. tostring(window_err))
    end
  end,
}
