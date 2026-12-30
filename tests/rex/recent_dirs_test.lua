-- Acceptance tests for config/rex/recent_dirs.lua. Run with: lua tests/rex/run_tests.lua

local t = ...
local assert_eq, assert_true, fail = t.assert_eq, t.assert_true, t.fail
local actions, reset_mocks = t.actions, t.reset_mocks
local ok_result, failed_result = t.ok_result, t.failed_result

local recent = require("recent_dirs")

local function sh_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function run_cmd(cmd)
  -- Tests run on plain Lua 5.1, where io.popen and os.execute work.
  -- selene: allow(deprecated)
  local ok = os.execute(cmd)
  if ok ~= true and ok ~= 0 then
    fail("command failed: " .. cmd)
  end
end

local function capture(cmd)
  -- selene: allow(deprecated)
  local pipe = io.popen(cmd)
  if not pipe then
    fail("cannot run: " .. cmd)
    return ""
  end
  local out = pipe:read("*a") or ""
  pipe:close()
  return out
end

-- Keep the cdr record off the real ${ZDOTDIR:-$HOME}.
local test_zdotdir = capture("mktemp -d"):gsub("%s+$", "")
local saved_getenv = os.getenv
-- selene: allow(incorrect_standard_library_use)
os.getenv = function(name)
  if name == "ZDOTDIR" then
    return test_zdotdir
  end
  return saved_getenv(name)
end

local function mkdir_p(path)
  run_cmd("mkdir -p -- " .. sh_quote(path))
end

local function rm_rf(path)
  run_cmd("rm -rf -- " .. sh_quote(path))
end

local function record_path()
  local zdotdir = os.getenv("ZDOTDIR")
  if type(zdotdir) == "string" and zdotdir ~= "" then
    return zdotdir .. "/.chpwd-recent-dirs"
  end
  return os.getenv("HOME") .. "/.chpwd-recent-dirs"
end

local function write_record(file, dirs)
  local quoted = {}
  for i, path in ipairs(dirs) do
    quoted[i] = sh_quote(path)
  end
  local cmd = "zsh -f -c "
    .. sh_quote("print -rl -- ${(qqqq)@} > " .. sh_quote(file))
    .. " -- "
    .. table.concat(quoted, " ")
  run_cmd(cmd)
end

local function real_test_d(argv)
  if argv[1] == "/bin/test" and argv[2] == "-d" and type(argv[3]) == "string" then
    local out = capture("if [ -d " .. sh_quote(argv[3]) .. " ]; then echo yes; else echo no; fi")
    if out:match("yes") then
      return ok_result("")
    end
    return failed_result(1, "")
  end
  return ok_result("")
end

-- Drive recent_dirs.run with a real record file and directories.
-- opts.dirs: paths written to the cdr file, most recent first.
-- opts.missing_record: do not create the cdr file.
-- opts.cwd: focused pane directory.
-- opts.answer: pick id to return.
-- opts.remove: paths to delete after writing the record.
local function run_recent(opts)
  reset_mocks()
  for _, path in ipairs(opts.dirs or {}) do
    mkdir_p(path)
  end
  local rec = record_path()
  if opts.missing_record then
    os.remove(rec)
  else
    write_record(rec, opts.dirs or {})
  end
  for _, path in ipairs(opts.remove or {}) do
    rm_rf(path)
  end

  local state = { prompts = {}, calls = {} }
  rex.exec = function(argv)
    return real_test_d(argv)
  end
  rex.block.call = function(creator, method, args)
    assert_eq(creator, "com.superlogical.terminal", "terminal creator")
    state.calls[method] = args
    if method == "pwd" then
      if opts.cwd then
        return { pwd = "file://host" .. opts.cwd }
      end
      return {}
    end
    if method == "process" then
      return {}
    end
    if method == "input" or method == "write" then
      return { bytes_written = 1 }
    end
    return {}
  end
  rex.ui.pick = function(spec)
    table.insert(state.prompts, spec)
    if opts.answer == nil then
      return nil, "cancelled"
    end
    return opts.answer
  end

  local action = actions.recent_dirs
  if action == nil or type(action.run) ~= "function" then
    fail("recent_dirs action is not registered")
    return state
  end
  action.run({ block_id = "block:1" }, {})
  return state
end

local function listed_ids(spec)
  local out = {}
  for _, item in ipairs((spec and spec.items) or {}) do
    table.insert(out, item.id)
  end
  return out
end

local root = capture("mktemp -d"):gsub("%s+$", "")
mkdir_p(root)
local oldest = root .. "/oldest"
local middle = root .. "/middle"
local newest = root .. "/newest"
local current = root .. "/current"
local deleted = root .. "/deleted"
local spaced = root .. "/space dir"
local quoted = root .. "/it's here"
local control = root .. "/has\nnewline"

-- 1. Given recorded visited directories exist, when the action is opened,
-- then a list appears ordered from most recently visited, and the current
-- directory is not shown.
local s1 = run_recent({
  dirs = { current, newest, middle, oldest },
  cwd = current,
})
local prompt1 = s1.prompts[1]
assert_true(prompt1 ~= nil, "Given recorded visited directories exist, when the action is opened, then a list appears")
local ids1 = listed_ids(prompt1)
assert_eq(
  #ids1,
  3,
  "Given recorded visited directories exist, when the action is opened, then a list appears ordered from most recently visited, and the current directory is not shown"
)
assert_eq(
  ids1[1],
  newest,
  "Given recorded visited directories exist, when the action is opened, then a list appears ordered from most recently visited, and the current directory is not shown"
)
assert_eq(
  ids1[2],
  middle,
  "Given recorded visited directories exist, when the action is opened, then a list appears ordered from most recently visited, and the current directory is not shown"
)
assert_eq(
  ids1[3],
  oldest,
  "Given recorded visited directories exist, when the action is opened, then a list appears ordered from most recently visited, and the current directory is not shown"
)
local saw_current = false
for _, id in ipairs(ids1) do
  if id == current then
    saw_current = true
  end
end
assert_true(
  not saw_current,
  "Given recorded visited directories exist, when the action is opened, then a list appears ordered from most recently visited, and the current directory is not shown"
)

-- 2. Given the list is shown, when a directory is picked, then the current
-- pane runs `cd` into that directory.
local s2 = run_recent({
  dirs = { current, quoted, spaced, newest },
  cwd = current,
  answer = quoted,
})
assert_true(
  s2.prompts[1] ~= nil,
  "Given the list is shown, when a directory is picked, then the current pane runs cd into that directory"
)
local input = s2.calls.input or {}
assert_true(
  s2.calls.input ~= nil,
  "Given the list is shown, when a directory is picked, then the current pane runs cd into that directory"
)
assert_eq(
  input.block_id,
  "block:1",
  "Given the list is shown, when a directory is picked, then the current pane runs cd into that directory"
)
local parts = input.parts or {}
assert_eq(
  parts[1] and parts[1].key,
  "ctrl+a",
  "Given the list is shown, when a directory is picked, then the current pane runs cd into that directory"
)
assert_eq(
  parts[2] and parts[2].key,
  "ctrl+k",
  "Given the list is shown, when a directory is picked, then the current pane runs cd into that directory"
)
assert_eq(
  parts[3] and parts[3].text,
  "cd -- " .. recent.sh_quote(quoted),
  "Given the list is shown, when a directory is picked, then the current pane runs cd into that directory"
)
assert_eq(
  parts[4] and parts[4].key,
  "enter",
  "Given the list is shown, when a directory is picked, then the current pane runs cd into that directory"
)

-- 3. Given a recorded directory has been deleted, when the action is opened,
-- then it is not shown in the list.
local s3 = run_recent({
  dirs = { current, newest, deleted, oldest },
  cwd = current,
  remove = { deleted },
})
local prompt3 = s3.prompts[1]
assert_true(
  prompt3 ~= nil,
  "Given a recorded directory has been deleted, when the action is opened, then it is not shown in the list"
)
local ids3 = listed_ids(prompt3)
local saw_deleted = false
for _, id in ipairs(ids3) do
  if id == deleted then
    saw_deleted = true
  end
end
assert_true(
  not saw_deleted,
  "Given a recorded directory has been deleted, when the action is opened, then it is not shown in the list"
)
assert_eq(
  ids3[1],
  newest,
  "Given a recorded directory has been deleted, when the action is opened, then it is not shown in the list"
)
assert_eq(
  ids3[2],
  oldest,
  "Given a recorded directory has been deleted, when the action is opened, then it is not shown in the list"
)

-- 4. Given there is no record yet, when the action is opened, then a message
-- says there is no record.
local s4 = run_recent({
  missing_record = true,
  dirs = { current },
  cwd = current,
})
local prompt4 = s4.prompts[1] or {}
assert_true(
  s4.prompts[1] ~= nil,
  "Given there is no record yet, when the action is opened, then a message says there is no record"
)
local notice = (prompt4.items or {})[1] or {}
local notice_text = tostring(notice.title or "") .. " " .. tostring(notice.subtitle or "")
assert_true(
  notice_text:find("記録", 1, true) ~= nil,
  "Given there is no record yet, when the action is opened, then a message says there is no record"
)
assert_eq(
  #(prompt4.items or {}),
  1,
  "Given there is no record yet, when the action is opened, then a message says there is no record"
)

-- A recorded path with a control character must not be sent as raw bytes.
local s5 = run_recent({
  dirs = { current, control, newest },
  cwd = current,
  answer = control,
})
local prompt5 = s5.prompts[1]
assert_true(prompt5 ~= nil, "control character path: action opens a prompt")
local ids5 = listed_ids(prompt5)
local saw_control = false
for _, id in ipairs(ids5) do
  if id == control then
    saw_control = true
  end
end
local sent = ""
if s5.calls.input and s5.calls.input.parts and s5.calls.input.parts[3] then
  sent = tostring(s5.calls.input.parts[3].text or "")
elseif s5.calls.write then
  sent = tostring(s5.calls.write.data or "")
end
local omitted = not saw_control
local printable_quote = sent:find("cd -- $'", 1, true) ~= nil
  and sent:find("\n", 1, true) == nil
  and sent:find("\r", 1, true) == nil
assert_true(
  omitted or printable_quote,
  "control character path is omitted or sent only as printable $'...' quoting with cd --"
)
assert_true(
  sent:find("\n", 1, true) == nil and sent:find("\003", 1, true) == nil,
  "control character path is not sent as raw control bytes"
)

assert_eq(record_path(), test_zdotdir .. "/.chpwd-recent-dirs", "tests use a temp ZDOTDIR")

rm_rf(root)
rm_rf(test_zdotdir)
