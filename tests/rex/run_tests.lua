-- Test runner for the Rex extensions in config/rex/.
-- Run from the repository root:
--   lua tests/rex/run_tests.lua
--   lua5.1 tests/rex/run_tests.lua
--
-- Every <extension>_test.lua in this directory is found and run automatically,
-- so adding one needs no change here. Any other file here is an error.
-- Each test file receives the shared helpers as its first argument:
--
--   local t = ...
--   local assert_eq, assert_true = t.assert_eq, t.assert_true
--   local mod = require("<extension>")
--   assert_eq(mod.something(), 1, "description")

local script = arg and arg[0] or "tests/rex/run_tests.lua"
local test_dir = script:match("^(.*)/[^/]*$") or "."
if test_dir == "" then
  test_dir = "/"
end
package.path = test_dir .. "/../../config/rex/?.lua;" .. package.path

local failures = 0
local checks = 0
local current = "run_tests.lua"

local function fail(msg)
  checks = checks + 1
  failures = failures + 1
  io.stderr:write("FAIL [" .. current .. "]: " .. tostring(msg) .. "\n")
end

local function assert_eq(a, b, msg)
  checks = checks + 1
  if a ~= b then
    fail(msg .. string.format("\n  got:  %q\n  want: %q", tostring(a), tostring(b)))
  end
end

local function assert_true(cond, msg)
  checks = checks + 1
  if not cond then
    fail(msg)
  end
end

local function ok_result(stdout)
  return { ok = true, code = 0, stdout = stdout, stderr = "" }
end

local function failed_result(code, stderr)
  return { ok = false, code = code, stdout = "", stderr = stderr }
end

local function copy(tbl)
  local out = {}
  for k, v in pairs(tbl) do
    out[k] = v
  end
  return out
end

-- Replace the contents of tbl in place, so references held elsewhere stay valid.
local function refill(tbl, contents)
  for k in pairs(tbl) do
    if contents[k] == nil then
      tbl[k] = nil
    end
  end
  for k, v in pairs(contents) do
    tbl[k] = v
  end
end

-- Mock Rex APIs so require() can load the action modules outside Rex.
-- Returns the table of registered actions and a function that restores the
-- default mocks while keeping those actions.
local function new_mocks()
  local actions = {}
  local mock = { ui = {}, block = {}, json = {} }
  local ui, block, json = mock.ui, mock.block, mock.json

  local function reset()
    refill(ui, { pick = function() end })
    refill(block, { call = function() end })
    refill(json, { decode = function() end })
    refill(mock, {
      action = function(action)
        actions[action.name] = action
      end,
      bind = function() end,
      ui = ui,
      block = block,
      log = function() end,
      exec = function()
        return { ok = true, stdout = "" }
      end,
      json = json,
    })
    rex = mock
  end

  reset()
  return actions, reset
end

local function discover()
  -- Lua 5.1 has no directory listing and its pclose reports no exit status.
  local quoted = "'" .. test_dir:gsub("'", "'\\''") .. "'"
  -- Tests run on plain Lua 5.1, where io.popen works.
  -- selene: allow(deprecated)
  local pipe = io.popen("LC_ALL=C ls -A -- " .. quoted .. '; echo "exit:$?"')
  if not pipe then
    fail("cannot list " .. test_dir)
    return {}
  end
  local files, status = {}, nil
  for line in pipe:lines() do
    if line:match("^exit:%d+$") then
      status = line
    elseif line:match("^.+_test%.lua$") then
      table.insert(files, line)
    elseif line ~= "run_tests.lua" and line ~= ".DS_Store" then
      fail("unexpected file " .. test_dir .. "/" .. line .. " (name tests <extension>_test.lua)")
    end
  end
  pipe:close()
  if status ~= "exit:0" then
    fail("cannot list " .. test_dir)
  elseif #files == 0 then
    fail("no *_test.lua files found in " .. test_dir)
  end
  table.sort(files)
  return files
end

local function run_file(name)
  current = name
  local saved = {}
  -- The runner must reach _G to undo globals that a test changed.
  -- selene: allow(global_usage)
  for _, tbl in ipairs({ _G, package.loaded, os, io }) do
    table.insert(saved, { tbl, copy(tbl) })
  end

  local actions, reset_mocks = new_mocks()
  local helpers = {
    fail = fail,
    assert_eq = assert_eq,
    assert_true = assert_true,
    actions = actions,
    reset_mocks = reset_mocks,
    ok_result = ok_result,
    failed_result = failed_result,
    TIMED_OUT = { ok = false, code = -1, stdout = "", stderr = "", timed_out = true },
  }

  local before_checks, before_failures = checks, failures
  local chunk, load_err = loadfile(test_dir .. "/" .. name)
  if not chunk then
    fail(load_err)
  else
    local ok, err = xpcall(function()
      chunk(helpers)
    end, debug.traceback)
    if not ok then
      fail(err)
    elseif checks == before_checks then
      fail("no assertions ran")
    end
  end

  for _, entry in ipairs(saved) do
    refill(entry[1], entry[2])
  end

  if failures == before_failures then
    print("OK " .. name)
  end
end

for _, name in ipairs(discover()) do
  run_file(name)
end

if failures > 0 then
  io.stderr:write(string.format("%d test(s) failed\n", failures))
  os.exit(1)
end

print("ALL TESTS PASSED")
