-- Unit tests for config/rex/zsh_history.lua, config/rex/ghq_repos.lua,
-- config/rex/git_branches.lua, config/rex/kill_port.lua,
-- config/rex/screen_links.lua, and config/rex/delete_merged_branches.lua.
-- Run from the repository root:
--   lua tests/rex/run_tests.lua
--   lua5.4 tests/rex/run_tests.lua

local root = arg and arg[0] and arg[0]:match("(.+)/tests/rex/run_tests%.lua$") or "."
package.path = root .. "/config/rex/?.lua;" .. package.path

-- Mock Rex APIs so require() can load the action modules outside Rex.
local actions = {}
rex = {
  action = function(action)
    actions[action.name] = action
  end,
  bind = function() end,
  ui = { pick = function() end },
  block = { call = function() end },
  log = function() end,
  exec = function()
    return { ok = true, stdout = "" }
  end,
  json = { decode = function() end },
}

local hist = require("zsh_history")
local ghq = require("ghq_repos")
local gitb = require("git_branches")
local killp = require("kill_port")

local failures = 0

local function fail(msg)
  failures = failures + 1
  io.stderr:write("FAIL: " .. msg .. "\n")
end

local function assert_eq(a, b, msg)
  if a ~= b then
    fail(msg .. string.format("\n  got:  %q\n  want: %q", tostring(a), tostring(b)))
  end
end

local function assert_true(cond, msg)
  if not cond then
    fail(msg)
  end
end

-- shell quoting
assert_eq(ghq.sh_quote("simple"), "'simple'", "quote simple")
assert_eq(ghq.sh_quote("a'b"), "'a'\\''b'", "quote with quote")
assert_eq(ghq.sh_quote("/tmp/foo bar"), "'/tmp/foo bar'", "quote with space")
assert_eq(
  "cd " .. ghq.sh_quote("/tmp/a'b") .. "\r",
  "cd '/tmp/a'\\''b'\r",
  "cd write line"
)

-- repo title
assert_eq(
  ghq.repo_title("/Users/me/ghq/github.com/owner/repo"),
  "owner/repo",
  "repo title"
)
assert_eq(ghq.repo_title("/solo"), "solo", "repo title one component")
assert_eq(ghq.repo_title("/tmp/solo"), "tmp/solo", "repo title two components")

-- ghq clear-line + cd parts
local cd_parts = ghq.build_cd_parts("/tmp/a'b")
assert_eq(#cd_parts, 4, "cd parts count")
assert_eq(cd_parts[1].key, "ctrl+a", "cd parts clear start")
assert_eq(cd_parts[2].key, "ctrl+k", "cd parts clear end")
assert_eq(cd_parts[3].text, "cd '/tmp/a'\\''b'", "cd parts text")
assert_eq(cd_parts[4].key, "enter", "cd parts enter")

-- standard history lines
local cmds = hist.parse_history_text("echo old\necho mid\necho new\n")
assert_eq(#cmds, 3, "standard count")
assert_eq(cmds[1], "echo new", "newest first")
assert_eq(cmds[3], "echo old", "oldest last")

-- extended history + dedupe keeps newest
local ext = hist.parse_history_text(
  ": 1000:0;echo hello\n: 2000:0;echo world\n: 3000:0;echo hello\n"
)
assert_eq(#ext, 2, "dedupe count")
assert_eq(ext[1], "echo hello", "dedupe newest first")
assert_eq(ext[2], "echo world", "dedupe second")

-- multiline escaped entries
local multi = hist.parse_history_text(": 1000:0;echo foo\\\nbar\n: 2000:0;true\n")
assert_eq(#multi, 2, "multiline count")
assert_eq(multi[1], "true", "multiline newest")
assert_eq(multi[2], "echo foo\nbar", "multiline reconstructed")
assert_true(hist.command_has_newline(multi[2]), "multiline has newline")
assert_true(not hist.command_has_newline(multi[1]), "single line has no newline")

-- metafy decode: '*' (0x2A) stored as 0x83, (0x2A XOR 0x20)=0x0A
local star_meta = string.char(0x83, 0x0A)
assert_eq(hist.unescape_history("echo " .. star_meta), "echo *", "metafy decode")

-- 2000-item cap
local lines = {}
for i = 1, 2500 do
  lines[#lines + 1] = string.format(": %d:0;cmd_%d", i, i)
end
local capped = hist.parse_history_text(table.concat(lines, "\n") .. "\n", 2000)
assert_eq(#capped, 2000, "cap size")
assert_eq(capped[1], "cmd_2500", "cap newest")
assert_eq(capped[2000], "cmd_501", "cap oldest kept")

-- empty / whitespace only
assert_eq(#hist.parse_history_text(""), 0, "empty text")
assert_eq(#hist.parse_history_text("\n\n  \n"), 0, "whitespace only")

-- strip extended prefix keeps multiline body
assert_eq(
  hist.strip_extended_prefix(": 1:0;echo a\necho b"),
  "echo a\necho b",
  "strip extended multiline"
)

-- bracketed paste detection
assert_true(
  hist.bracketed_paste_enabled({
    modes = {
      { name = "bracketed_paste", set = true },
    },
  }),
  "bracketed paste enabled"
)
assert_true(
  not hist.bracketed_paste_enabled({
    modes = {
      { name = "bracketed_paste", set = false },
    },
  }),
  "bracketed paste disabled"
)
assert_true(
  not hist.bracketed_paste_enabled({ modes = {} }),
  "bracketed paste missing"
)
assert_true(
  not hist.bracketed_paste_enabled(nil),
  "bracketed paste nil"
)

-- history insert parts: clear line then paste (no enter)
local insert_parts = hist.build_insert_parts("echo hello\nworld")
assert_eq(#insert_parts, 3, "insert parts count")
assert_eq(insert_parts[1].key, "ctrl+a", "insert clear start")
assert_eq(insert_parts[2].key, "ctrl+k", "insert clear end")
assert_eq(insert_parts[3].paste, "echo hello\nworld", "insert paste body")
assert_true(insert_parts[3].key == nil, "insert must not send enter")

-- git branch listing: newest-first order from for-each-ref, unique ids, cap
local parsed = gitb.parse_branch_refs(
  "newer\t*\nold\t \nnewer\t*\nmid\t \n",
  2000
)
assert_eq(#parsed, 3, "branch parse count")
assert_eq(parsed[1].name, "newer", "branch newest first")
assert_true(parsed[1].current, "current branch marked")
assert_eq(parsed[2].name, "old", "branch second")
assert_eq(parsed[3].name, "mid", "branch third")
assert_true(not parsed[2].current, "non-current branch")

local dup_items = gitb.items_from_branches(parsed)
assert_eq(#dup_items, 3, "item count")
assert_eq(dup_items[1].id, "newer", "item id")
local seen_ids = {}
for _, item in ipairs(dup_items) do
  assert_true(seen_ids[item.id] == nil, "unique item id " .. item.id)
  seen_ids[item.id] = true
end

local many = {}
for i = 1, 2500 do
  many[#many + 1] = string.format("b%04d\t ", i)
end
local capped_branches = gitb.parse_branch_refs(table.concat(many, "\n") .. "\n", 2000)
assert_eq(#capped_branches, 2000, "branch cap size")
assert_eq(capped_branches[1].name, "b0001", "branch cap first kept")
assert_eq(capped_branches[2000].name, "b2000", "branch cap last kept")
local capped_items = gitb.items_from_branches(capped_branches)
local cap_ids = {}
for _, item in ipairs(capped_items) do
  assert_true(cap_ids[item.id] == nil, "capped unique id")
  cap_ids[item.id] = true
end
assert_eq(#capped_items, 2000, "capped item count")

assert_eq(#gitb.parse_branch_refs(""), 0, "empty branch text")

-- quoting and create vs switch
assert_eq(gitb.sh_quote("simple"), "'simple'", "git quote simple")
assert_eq(gitb.sh_quote("a'b"), "'a'\\''b'", "git quote with quote")
assert_eq(
  gitb.switch_command("feat/x", false),
  "git switch -- 'feat/x'",
  "switch existing"
)
assert_eq(
  gitb.switch_command("feat/a'b", true),
  "git switch -c 'feat/a'\\''b'",
  "create quoted"
)

local switch_parts = gitb.build_switch_parts("a'b", true)
assert_eq(#switch_parts, 4, "switch parts count")
assert_eq(switch_parts[1].key, "ctrl+a", "switch parts clear start")
assert_eq(switch_parts[2].key, "ctrl+k", "switch parts clear end")
assert_eq(switch_parts[3].text, "git switch -c 'a'\\''b'", "switch parts text")
assert_eq(switch_parts[4].key, "enter", "switch parts enter")

local known = { main = true, ["feat/x"] = true }
local name, create = gitb.choice_from_pick("feat/x", known)
assert_eq(name, "feat/x", "pick existing id")
assert_true(not create, "pick existing does not create")
name, create = gitb.choice_from_pick({ text = "feat/x" }, known)
assert_eq(name, "feat/x", "typed existing name")
assert_true(not create, "typed existing does not create")
name, create = gitb.choice_from_pick({ text = "feat/new" }, known)
assert_eq(name, "feat/new", "typed new name")
assert_true(create, "typed new creates")
name, create = gitb.choice_from_pick({ text = "  " }, known)
assert_true(name == nil, "typed blank ignored")
name, create = gitb.choice_from_pick("__git_branches_error__", known)
assert_true(name == nil, "notice id ignored")
name, create = gitb.choice_from_pick(nil, known)
assert_true(name == nil, "cancel ignored")

-- lsof field parse: IPv4/IPv6 same pid+port collapse to one row
local lsof_text = table.concat({
  "p4242",
  "cnode",
  "n127.0.0.1:3000",
  "n[::1]:3000",
  "n*:3000",
  "p4242",
  "cnode",
  "n127.0.0.1:3001",
  "p7",
  "cpython3",
  "n[::]:8080 (LISTEN)",
  "",
}, "\n")
local listeners = killp.parse_lsof_fields(lsof_text, 2000)
assert_eq(#listeners, 3, "dedupe ipv4/ipv6 same port")
assert_eq(listeners[1].pid, 4242, "first pid")
assert_eq(listeners[1].port, 3000, "first port")
assert_eq(listeners[1].command, "node", "first command")
assert_eq(listeners[1].id, "4242:3000", "first id")
assert_eq(listeners[2].port, 3001, "same pid other port kept")
assert_eq(listeners[3].pid, 7, "second process pid")
assert_eq(listeners[3].port, 8080, "ipv6 port parsed")
assert_eq(listeners[3].command, "python3", "second command")

local items, by_id = killp.items_from_listeners(listeners)
assert_eq(#items, 3, "item count")
local seen_port_ids = {}
for _, item in ipairs(items) do
  assert_true(seen_port_ids[item.id] == nil, "unique kill_port item id " .. item.id)
  seen_port_ids[item.id] = true
  local listener = by_id[item.id]
  assert_true(listener ~= nil, "item maps to listener")
  assert_true(item.title:find(tostring(listener.port), 1, true) ~= nil, "title has port")
  assert_true(item.title:find(listener.command, 1, true) ~= nil, "title has process")
  assert_true(item.title:find(tostring(listener.pid), 1, true) ~= nil, "title has pid")
  assert_true(item.subtitle:find(tostring(listener.pid), 1, true) ~= nil, "subtitle has pid")
  assert_true(item.id:find(tostring(listener.port), 1, true) ~= nil, "id has port")
  assert_true(item.id:find(tostring(listener.pid), 1, true) ~= nil, "id has pid")
end

assert_eq(#killp.parse_lsof_fields(""), 0, "empty lsof text")
assert_eq(#killp.parse_lsof_fields("p1\ncx\n"), 0, "pid without listen name")

local many_lsof = {}
for i = 1, 2500 do
  many_lsof[#many_lsof + 1] = "p" .. (i + 1)
  many_lsof[#many_lsof + 1] = "cproc"
  many_lsof[#many_lsof + 1] = "n*:" .. (10000 + i)
end
local capped_listeners = killp.parse_lsof_fields(table.concat(many_lsof, "\n") .. "\n", 2000)
assert_eq(#capped_listeners, 2000, "listener cap size")
assert_eq(capped_listeners[1].pid, 2, "listener cap first kept")
assert_eq(capped_listeners[2000].pid, 2001, "listener cap last kept")

local starts = killp.parse_ps_lstart(" 4242 Tue Dec 29 00:51:00 2026\n7 Mon Dec  1 01:02:03 2025\n")
assert_eq(starts[4242], "Tue Dec 29 00:51:00 2026", "ps lstart pid 4242")
assert_eq(starts[7], "Mon Dec  1 01:02:03 2025", "ps lstart pid 7")

local listed = {
  pid = 4242,
  port = 3000,
  command = "node",
  started = "Tue Dec 29 00:51:00 2026",
}
assert_true(killp.identities_match(listed, {
  pid = 4242,
  port = 3000,
  command = "node",
  started = "Tue Dec 29 00:51:00 2026",
}), "same identity matches")
assert_true(not killp.identities_match(listed, {
  pid = 4242,
  port = 3000,
  command = "node",
  started = "Tue Dec 29 00:52:00 2026",
}), "replaced start time does not match")
assert_true(not killp.identities_match(listed, {
  pid = 99,
  port = 3000,
  command = "node",
  started = "Tue Dec 29 00:51:00 2026",
}), "different pid does not match")
assert_true(not killp.identities_match(listed, {
  pid = 4242,
  port = 3000,
  command = "python3",
  started = "Tue Dec 29 00:51:00 2026",
}), "different command does not match")
assert_true(not killp.identities_match({
  pid = 4242,
  port = 3000,
  command = "node",
  started = "",
}, listed), "missing start time does not match")

assert_eq(killp.choice_from_pick("4242:3000"), "4242:3000", "pick listener id")
assert_true(killp.choice_from_pick(nil) == nil, "listener cancel ignored")
assert_true(killp.choice_from_pick("__kill_port_error__") == nil, "error notice ignored")
assert_true(killp.choice_from_pick("__kill_port_empty__") == nil, "empty notice ignored")
assert_true(killp.confirmed_kill("__kill_port_confirm__"), "confirm accepted")
assert_true(not killp.confirmed_kill(nil), "confirm cancel rejected")
assert_true(not killp.confirmed_kill("4242:3000"), "listener id is not confirm")

-- kill_port execution path with rex.exec, rex.call and rex.ui.pick mocked
local STARTED = "Tue Dec 29 00:51:00 2026"
local LSOF_NODE = "p4242\ncnode\nn*:3000\nn[::1]:3000\nn*:3001\n"
local PS_NODE = "4242 " .. STARTED .. "\n"

local function ok_result(stdout)
  return { ok = true, code = 0, stdout = stdout, stderr = "" }
end

local function failed_result(code, stderr)
  return { ok = false, code = code, stdout = "", stderr = stderr }
end

-- replies.lsof / replies.ps / replies.kill are lists used in call order; the
-- last one repeats. A reply of false means the command could not be run.
local function mock_exec(replies)
  local calls = { lsof = {}, ps = {}, kill = {} }
  rex.exec = function(argv)
    local name = argv[1]:match("[^/]+$")
    table.insert(calls[name], argv)
    local list = replies[name] or { ok_result("") }
    local reply = list[math.min(#calls[name], #list)]
    if reply == false then
      return nil, "not found"
    end
    return reply
  end
  return calls
end

local function run_kill_port(replies, answers, ctx, server_pid)
  local calls = mock_exec(replies)
  calls.rex = 0
  rex.call = function()
    calls.rex = calls.rex + 1
    if server_pid == nil then
      return nil, "unavailable"
    end
    return { pid = server_pid }
  end
  local prompts = {}
  rex.ui.pick = function(spec)
    table.insert(prompts, spec)
    local answer = answers[#prompts]
    if answer == nil then
      return nil, "cancelled"
    end
    return answer
  end
  actions.kill_port.run(ctx or {}, {})
  return calls, prompts
end

local PICK_AND_CONFIRM = { "4242:3000", killp.CONFIRM_ID }

local calls, prompts = run_kill_port(
  { lsof = { ok_result(LSOF_NODE) }, ps = { ok_result(PS_NODE) } },
  PICK_AND_CONFIRM
)
assert_eq(#calls.kill, 1, "confirmed match kills once")
assert_eq(
  table.concat(calls.kill[1] or {}, " "):match("kill (.*)$"),
  "-TERM -- 4242",
  "kill argv"
)
assert_eq(#prompts, 2, "successful kill shows no notice")
assert_true(
  prompts[2].items[1].subtitle:find(":3001", 1, true) ~= nil,
  "confirm shows the other port"
)
local recheck = table.concat(calls.lsof[2] or {}, " ")
assert_true(recheck:find("-a -p 4242 ", 1, true) ~= nil, "recheck reads only the target pid")
assert_eq((calls.ps[2] or {})[3], "4242", "ps recheck reads only the target pid")

calls, prompts = run_kill_port(
  { lsof = { ok_result("p7\ncvim\nn*:80\n") }, ps = { ok_result("7 " .. STARTED) } },
  { "7:80" }
)
assert_eq(#calls.kill, 0, "cancelled confirm does not kill")
assert_eq(#calls.lsof, 1, "cancelled confirm does not recheck")
assert_eq(prompts[2].items[1].subtitle, ":80  vim  PID 7", "confirm without other ports")

calls, prompts = run_kill_port(
  { lsof = { ok_result(LSOF_NODE) }, ps = { ok_result(PS_NODE) } },
  {}
)
assert_eq(#calls.kill, 0, "cancelled list does not kill")
assert_eq(#prompts, 1, "cancelled list does not confirm")

-- Each reply pair is what the recheck sees after the user confirmed.
local mismatches = {
  { "start time", ok_result(LSOF_NODE), ok_result("4242 Tue Dec 29 00:52:00 2026\n") },
  { "command", ok_result("p4242\ncpython3\nn*:3000\n"), ok_result(PS_NODE) },
  { "port", ok_result("p4242\ncnode\nn*:3001\n"), ok_result(PS_NODE) },
  { "gone in lsof", failed_result(1, ""), ok_result(PS_NODE) },
  { "gone in ps", ok_result(LSOF_NODE), failed_result(1, "") },
}
for _, case in ipairs(mismatches) do
  calls, prompts = run_kill_port(
    { lsof = { ok_result(LSOF_NODE), case[2] }, ps = { ok_result(PS_NODE), case[3] } },
    PICK_AND_CONFIRM
  )
  assert_eq(#calls.kill, 0, "no kill on mismatch: " .. case[1])
  assert_eq((prompts[3] or { items = { {} } }).items[1].id, "__kill_port_replaced__",
    "replaced notice: " .. case[1])
end

for _, pid in ipairs({ 0, 1, -1, -4242, 1.5, 2 ^ 31, 0 / 0, "4242", "-9", "--" }) do
  calls = mock_exec({ lsof = { ok_result(LSOF_NODE) }, ps = { ok_result(PS_NODE) } })
  local ok = killp.terminate_listed({
    pid = pid, port = 3000, command = "node", started = STARTED,
  })
  assert_true(not ok, "invalid pid refused: " .. tostring(pid))
  assert_eq(#calls.kill + #calls.lsof + #calls.ps, 0, "invalid pid runs nothing: " .. tostring(pid))
end
assert_eq(
  #killp.parse_lsof_fields("p0\nca\nn*:1\np1\nca\nn*:2\np-5\nca\nn*:3\np0x10\nca\nn*:4\n"),
  0,
  "invalid pids are not listed"
)

-- Listing failures: one notice, no kill.
local TIMED_OUT = { ok = false, code = -1, stdout = "", stderr = "", timed_out = true }
local WARNING = "lsof: WARNING: can't stat() fuse file system /x\n"
  .. "      Output information may be incomplete.\n"
local listing_failures = {
  { "ps missing", "ps を実行できませんでした", ok_result(LSOF_NODE), false },
  { "ps timeout", "ps がタイムアウトしました", ok_result(LSOF_NODE), TIMED_OUT },
  { "ps error", "ps: bad option", ok_result(LSOF_NODE), failed_result(1, "ps: bad option\nusage") },
  { "ps unreadable", "ps: ", ok_result(LSOF_NODE), ok_result("") },
  { "lsof missing", "lsof を実行できませんでした", false },
  { "lsof timeout", "lsof がタイムアウトしました", TIMED_OUT },
  { "lsof killed", "lsof: 終了コード -1", failed_result(-1, "") },
  { "lsof exit 1 error", "lsof: can't open", failed_result(1, WARNING .. "lsof: can't open /dev/kmem\n") },
}
for _, case in ipairs(listing_failures) do
  calls, prompts = run_kill_port({ lsof = { case[3] }, ps = { case[4] } }, {})
  local notice = prompts[1].items[1]
  assert_eq(notice.id, "__kill_port_error__", "error notice: " .. case[1])
  assert_true(notice.subtitle:find(case[2], 1, true) ~= nil,
    "error text: " .. case[1] .. ": " .. tostring(notice.subtitle))
  assert_eq(#calls.kill, 0, "no kill: " .. case[1])
end

for _, stderr in ipairs({ "", WARNING }) do
  calls, prompts = run_kill_port({ lsof = { failed_result(1, stderr) } }, {})
  assert_eq(prompts[1].items[1].id, "__kill_port_empty__", "lsof exit 1 without an error is empty")
end
calls, prompts = run_kill_port({
  lsof = { { ok = false, code = 1, stdout = LSOF_NODE, stderr = WARNING } },
  ps = { ok_result(PS_NODE) },
}, {})
assert_eq(#prompts[1].items, 2, "warnings do not hide listeners")

-- A process that exited between lsof and ps is dropped on its own.
calls, prompts = run_kill_port({
  lsof = { ok_result("p99\ncgone\nn*:9000\n" .. LSOF_NODE) },
  ps = { ok_result(PS_NODE) },
}, {})
assert_eq(#prompts[1].items, 2, "vanished pid dropped, others kept")
assert_eq(prompts[1].items[1].id, "4242:3000", "remaining listener kept")

-- Failures after the user confirmed.
calls, prompts = run_kill_port(
  { lsof = { ok_result(LSOF_NODE) }, ps = { ok_result(PS_NODE), TIMED_OUT } },
  PICK_AND_CONFIRM
)
assert_eq(#calls.kill, 0, "no kill when the recheck fails")
assert_eq(prompts[3].items[1].subtitle, "ps がタイムアウトしました", "recheck failure notice")
calls, prompts = run_kill_port({
  lsof = { ok_result(LSOF_NODE) },
  ps = { ok_result(PS_NODE) },
  kill = { failed_result(1, "kill: 4242: Operation not permitted\n") },
}, PICK_AND_CONFIRM)
assert_eq(prompts[3].items[1].id, "__kill_port_kill_error__", "kill failure notice")
assert_eq(prompts[3].items[1].subtitle, "kill: 4242: Operation not permitted", "kill failure text")

-- Rex's own server is not offered. A remote server's pid is never used.
local two = {
  lsof = { ok_result("p500\ncrex\nn*:7297\n" .. LSOF_NODE) },
  ps = { ok_result("500 " .. STARTED .. "\n" .. PS_NODE) },
}
calls, prompts = run_kill_port(two, {}, {}, 500)
assert_eq(#prompts[1].items, 2, "rex server hidden")
assert_eq(prompts[1].items[1].id, "4242:3000", "other process still listed")
calls, prompts = run_kill_port(two, {}, { server = "studio" }, 4242)
assert_eq(calls.rex, 0, "remote server pid not requested")
assert_eq(#prompts[1].items, 3, "remote pid hides nothing")

-- screen_links execution path with rex.block.call, rex.exec and rex.ui.pick mocked
do
  local links_mod = require("screen_links")

  -- opts.files: absolute paths that exist. opts.errors[method]: error text.
  local function run_links(opts)
    local state = { prompts = {}, calls = {}, opened = {}, checked = {} }
    local files = {}
    for _, path in ipairs(opts.files or {}) do
      files[path] = true
    end
    local errors = opts.errors or {}
    local replies = {
      format = opts.format or { content = opts.screen or "" },
      size = { rows = opts.rows or 24, columns = 80 },
      pwd = opts.pwd or { pwd = "file://host/work" },
      process = opts.process or {},
      blob_read = opts.blob,
      input = { bytes_written = 1 },
      write = { bytes_written = 1 },
    }
    rex.block.call = function(creator, method, args)
      assert_eq(creator, "com.superlogical.terminal", "terminal creator")
      assert_eq(args.block_id, "block:1", method .. " targets the focused pane")
      state.calls[method] = args
      if errors[method] then
        return nil, errors[method]
      end
      return replies[method]
    end
    rex.exec = function(argv)
      if argv[1] == "/bin/sh" then
        if opts.check_result ~= nil then
          if opts.check_result == false then
            return nil, "not found"
          end
          return opts.check_result
        end
        local out = {}
        for i = 5, #argv do
          table.insert(state.checked, argv[i])
          if files[argv[i]] then
            table.insert(out, tostring(i - 4) .. "\n")
          end
        end
        return ok_result(table.concat(out))
      end
      table.insert(state.opened, argv)
      if opts.open_result == false then
        return nil, "not found"
      end
      return opts.open_result or ok_result("")
    end
    rex.ui.pick = function(spec)
      table.insert(state.prompts, spec)
      if #state.prompts == 1 and opts.answer then
        return opts.answer
      end
      return nil, "cancelled"
    end
    actions.screen_links.run({ block_id = "block:1" }, {})
    local titles = {}
    for _, item in ipairs(state.prompts[1].items) do
      table.insert(titles, item.title)
    end
    state.titles = table.concat(titles, " ")
    state.first = state.prompts[1].items[1]
    return state
  end

  local function notice(state, index)
    return (state.prompts[index or 1] or { items = { {} } }).items[1]
  end

  local url_cases = {
    { "https://a.test/x.", "https://a.test/x" },
    { "(https://a.test/x),", "https://a.test/x" },
    { "[https://a.test/x]", "https://a.test/x" },
    { "{https://a.test/x}", "https://a.test/x" },
    { "<https://a.test/x>", "https://a.test/x" },
    { '"http://a.test/?q=1&r=2"', "http://a.test/?q=1&r=2" },
    { "[doc](https://a.test/x)next", "https://a.test/x" },
    { "https://a.test/Foo_(bar).", "https://a.test/Foo_(bar)" },
    { "http://[::1]:8080/", "http://[::1]:8080/" },
    { "（https://a.test/x）。", "https://a.test/x" },
  }
  for _, case in ipairs(url_cases) do
    assert_eq(run_links({ screen = case[1] }).titles, case[2], "url from " .. case[1])
  end

  -- Order, dedupe and existence filtering.
  local s = run_links({
    screen = table.concat({
      "old https://old.test/ src/a.lua",
      "see /etc/hosts and missing/file.txt and/or 1.5 ftp://x.test/y",
      "(src/a.lua:12:3): --out=build/out.js, 「README.md」",
      "new https://new.test/ https://old.test/",
    }, "\n"),
    files = { "/work/src/a.lua", "/etc/hosts", "/work/build/out.js", "/work/README.md" },
  })
  assert_eq(s.titles,
    "https://new.test/ https://old.test/ src/a.lua build/out.js README.md /etc/hosts",
    "newest first, deduped, existing paths only")
  assert_eq(s.calls.format.area.from.tag, "active", "only the live screen is requested")
  assert_true(s.calls.format.max_bytes > 0, "format reply is bounded")
  assert_eq(#s.opened, 0, "cancel opens nothing")
  assert_true(s.calls.input == nil and s.calls.write == nil, "cancel inserts nothing")
  assert_eq(#s.prompts, 1, "cancel shows no notice")

  -- cwd from the process when OSC 7 is missing; ~ is expanded.
  s = run_links({
    screen = "./b.txt ~/c.txt",
    pwd = {},
    process = { foreground = { cwd = "/proj" } },
    files = { "/proj/./b.txt", os.getenv("HOME") .. "/c.txt" },
  })
  assert_eq(s.titles, "./b.txt " .. os.getenv("HOME") .. "/c.txt", "process cwd and home")

  -- Scrollback returned by an older server is cut to the screen height.
  s = run_links({ screen = "https://gone.test/\nhttps://kept.test/\n$", rows = 2 })
  assert_eq(s.titles, "https://kept.test/", "scrollback lines ignored")

  local tail = "https://cut.test/\nhttps://tail.test/\n$"
  s = run_links({
    format = { content = "https://head.test/", id = 7, total = 1000000 },
    blob = { id = 7, data = tail, total = 1000000, eof = true },
  })
  assert_eq(s.titles, "https://tail.test/", "only the tail of a large output is used")
  assert_eq(s.calls.blob_read.id, 7, "blob id reused")
  assert_true(s.calls.blob_read.offset >= 1000000 - 65536, "blob read starts near the end")

  -- Cap and unique ids.
  local many_urls = {}
  for i = 1, 2100 do
    many_urls[i] = "https://a.test/" .. i
  end
  s = run_links({ screen = table.concat(many_urls, " ") })
  assert_eq(#s.prompts[1].items, links_mod.PICK_LIMIT, "links capped")
  local ids = {}
  for _, item in ipairs(s.prompts[1].items) do
    assert_true(ids[item.id] == nil, "unique link id")
    ids[item.id] = true
  end

  -- Selecting a URL.
  s = run_links({ screen = "https://a.test/", answer = "1" })
  assert_eq(#s.opened, 1, "url opened once")
  assert_eq((s.opened[1] or {})[2], "https://a.test/", "opened url")
  assert_true(s.calls.input == nil, "url is not inserted")

  -- Selecting a path.
  local tricky = "dir/it's;$(x).txt"
  local quoted = "'dir/it'\\''s;$(x).txt'"
  s = run_links({ screen = tricky, files = { "/work/" .. tricky }, answer = "1" })
  local parts = (s.calls.input or { parts = {} }).parts
  assert_eq(#parts, 1, "only the path is sent")
  assert_eq((parts[1] or {}).paste, quoted, "path pasted quoted")
  assert_eq(#s.opened, 0, "path is not opened")

  s = run_links({
    screen = tricky, files = { "/work/" .. tricky }, answer = "1",
    errors = { input = "method not found" },
  })
  assert_eq((s.calls.write or {}).data, quoted, "write fallback without enter")
  assert_eq(#s.prompts, 1, "successful fallback shows no notice")

  s = run_links({ screen = "a/b\rc.txt", files = { "/work/a/b\rc.txt" } })
  assert_eq(s.first.id, "__screen_links_empty__", "control characters rejected")

  -- Empty and failures.
  s = run_links({ screen = "nothing here" })
  assert_eq(s.first.id, "__screen_links_empty__", "empty notice")
  s = run_links({ screen = "src/a.lua", pwd = {} })
  assert_eq(s.first.id, "__screen_links_empty__", "empty notice without cwd")
  assert_true(s.first.subtitle:find("作業ディレクトリ", 1, true) ~= nil, "missing cwd reason")

  local error_cases = {
    { { errors = { format = "no block" } }, 1, "no block" },
    { { format = {} }, 1, "想定外の応答" },
    { { format = { content = "", id = 1, total = 10 }, errors = { blob_read = "expired" } }, 1, "expired" },
    { { screen = "/etc/hosts", check_result = false }, 1, "not found" },
    { { screen = "/etc/hosts", check_result = TIMED_OUT }, 1, "タイムアウト" },
    { { screen = "https://a.test/", answer = "1", open_result = failed_result(1, "no browser\n") }, 2, "no browser" },
    { { screen = "https://a.test/", answer = "1", open_result = false }, 2, "not found" },
    { { screen = "/etc/hosts", files = { "/etc/hosts" }, answer = "1",
        errors = { input = "x", write = "closed" } }, 2, "closed" },
  }
  for _, case in ipairs(error_cases) do
    local item = notice(run_links(case[1]), case[2])
    assert_eq(item.id, "__screen_links_error__", "error notice: " .. case[3])
    assert_true((item.subtitle or ""):find(case[3], 1, true) ~= nil,
      "error reason: " .. case[3] .. ": " .. tostring(item.subtitle))
  end
end

-- delete_merged_branches execution path with rex.exec, rex.block.call and
-- rex.ui.pick mocked
local delb = require("delete_merged_branches")

-- repo.branches maps name -> { unmerged, worktree, upstream, track, outside_head }.
-- repo.current is HEAD and repo.origin is the branch origin/HEAD points at.
local function run_delete(repo, answers, ctx)
  local run = { deletes = {}, prompts = {}, reads = 0 }
  rex.block.call = function(_, method, args)
    run.block_id = args.block_id
    if method == "pwd" and repo.cwd ~= false then
      return { pwd = "file://host/work/my%20repo" }
    end
    return {}
  end
  rex.exec = function(argv, opts)
    local cmd = argv[2]
    if argv[1] == "/bin/test" then
      return ok_result("")
    end
    assert_eq(opts.cwd, "/work/my repo", "git runs in the focused pane's cwd")
    if repo.fail and repo.fail[cmd] ~= nil then
      local reply = repo.fail[cmd]
      if reply == false then
        return nil, "not found"
      end
      return reply
    end
    if cmd == "for-each-ref" then
      assert_eq((opts.env or {}).LC_ALL, "C", "git output is untranslated")
    end
    if cmd == "rev-parse" and argv[3] == "--verify" then
      return repo.head or ok_result("abc123\n")
    end
    if cmd == "rev-parse" then
      return ok_result("true\n")
    end
    local names = {}
    for name in pairs(repo.branches) do
      table.insert(names, name)
    end
    table.sort(names)
    local out = {}
    if cmd == "for-each-ref" and argv[3] == "--merged=abc123" then
      for _, name in ipairs(names) do
        if not repo.branches[name].outside_head then
          table.insert(out, "refs/heads/" .. name .. "\n")
        end
      end
    elseif cmd == "for-each-ref" and argv[3]:find("^%-%-merged=") then
      run.base = argv[3]:sub(10)
      if repo.merged_fail then
        return repo.merged_fail
      end
      for _, name in ipairs(names) do
        if not repo.branches[name].unmerged then
          table.insert(out, "refs/heads/" .. name .. "\n")
        end
      end
    elseif cmd == "for-each-ref" and argv[3] == "--format=%(refname)" then
      for _, name in ipairs(names) do
        table.insert(out, "refs/heads/" .. name .. "\n")
      end
    elseif cmd == "for-each-ref" then
      run.reads = run.reads + 1
      for _, name in ipairs(names) do
        local current = name == repo.current
        local worktree = current and "/work/my repo" or repo.branches[name].worktree or ""
        table.insert(out, "refs/heads/" .. name .. "\t" .. (current and "*" or " ")
          .. "\t" .. worktree .. "\t\t" .. (repo.branches[name].upstream or "")
          .. "\t" .. (repo.branches[name].track or "") .. "\n")
      end
      if repo.origin then
        table.insert(out, "refs/remotes/origin/HEAD\t \t\trefs/remotes/origin/" .. repo.origin .. "\t\t\n")
      end
    elseif cmd == "branch" then
      table.insert(run.deletes, table.concat(argv, " ", 2))
      local stderr = ""
      for i = 5, #argv do
        local refused = repo.refuse and repo.refuse[argv[i]]
        if refused then
          stderr = stderr .. refused .. "\nhint: something\n"
        else
          repo.branches[argv[i]] = nil
        end
      end
      if stderr ~= "" then
        return failed_result(1, stderr)
      end
    else
      fail("unexpected git command: " .. table.concat(argv, " "))
    end
    return ok_result(table.concat(out))
  end
  rex.ui.pick = function(spec)
    table.insert(run.prompts, spec)
    local answer = answers[#run.prompts]
    if type(answer) == "function" then
      answer = answer(spec)
    end
    if answer == nil then
      return nil, "cancelled"
    end
    return answer
  end
  actions.delete_merged_branches.run(ctx or { block_id = "block:1" }, {})
  return run
end

local function sample_repo()
  return {
    origin = "trunk",
    current = "wip",
    branches = {
      trunk = {}, main = {}, master = {}, develop = {}, wip = {},
      ["in-worktree"] = { worktree = "/work/other" },
      unmerged = { unmerged = true },
      ["feat/a"] = {}, ["feat/b"] = {}, ["feat/c'$(x)"] = {},
    },
  }
end

local function prompt_ids(prompt)
  local ids = {}
  for _, item in ipairs(prompt.items) do
    table.insert(ids, item.id)
  end
  return table.concat(ids, ",")
end

local function contains(text, part)
  return type(text) == "string" and text:find(part, 1, true) ~= nil
end

local YES = delb.CONFIRM_ID

-- Listing and confirmed deletion.
local repo = sample_repo()
local run = run_delete(repo, { { "feat/a", "feat/c'$(x)" }, YES })
assert_eq(run.block_id, "block:1", "cwd comes from the focused block")
assert_eq(run.base, "refs/heads/trunk", "merged against the default branch")
assert_true(run.prompts[1].multiple == true, "multi-select enabled")
assert_eq(prompt_ids(run.prompts[1]), "feat/a,feat/b,feat/c'$(x)", "only deletable branches listed")
assert_eq(#run.prompts[2].items, 3, "confirm row plus one row per target")
assert_eq(run.prompts[2].items[1].id, YES, "confirm row first")
assert_eq(run.prompts[2].items[2].title, "feat/a", "first target row")
assert_eq(run.prompts[2].items[3].title, "feat/c'$(x)", "second target row")
assert_eq(run.reads, 2, "targets re-checked before delete")
assert_eq(#run.deletes, 1, "one delete command")
assert_eq(run.deletes[1], "branch -d -- feat/a feat/c'$(x)", "safe delete argv")
assert_true(repo.branches["feat/b"] ~= nil, "unselected branch kept")
assert_eq(#run.prompts, 2, "success shows no notice")

-- Cancelling, an empty selection and ids that were not offered do nothing.
for _, answers in ipairs({ {}, { {} }, { { "feat/a" } }, { { "feat/a" }, "feat/a" }, { { "main" }, YES } }) do
  run = run_delete(sample_repo(), answers)
  assert_eq(#run.deletes, 0, "nothing deleted without confirmation")
  assert_eq(run.reads, 1, "no re-check without confirmation")
end

-- Selecting any target row on the confirm screen cancels.
for row = 2, 4 do
  repo = sample_repo()
  repo.branches[YES] = {}
  local seen = {}
  run = run_delete(repo, { { YES, "feat/a", "feat/b" }, function(spec)
    for _, item in ipairs(spec.items) do
      assert_true(seen[item.id] == nil, "unique confirm id")
      seen[item.id] = true
    end
    return spec.items[row].id
  end })
  assert_eq(#run.deletes, 0, "target row does not delete: " .. row)
  assert_eq(run.reads, 1, "target row does not re-check: " .. row)
  assert_eq(#run.prompts, 2, "target row ends quietly: " .. row)
end

-- Only branches `git branch -d` accepts are offered.
local UP = "refs/remotes/origin/up"
repo = { current = "old", branches = {
  main = {}, old = {},
  a = {},
  b = { outside_head = true },
  c = { outside_head = true, upstream = UP },
  d = { outside_head = true, upstream = UP, track = "behind 2" },
  e = { upstream = UP, track = "ahead 1" },
  f = { upstream = UP, track = "ahead 1, behind 2" },
  g = { upstream = UP, track = "gone" },
  h = { outside_head = true, upstream = UP, track = "gone" },
} }
run = run_delete(repo, {})
assert_eq(prompt_ids(run.prompts[1]), "a,c,d,g", "branches git would refuse are excluded")
assert_true(contains(run.prompts[1].placeholder, "2 個は main に切り替えると"), "hint to switch")
assert_true(contains(run.prompts[1].placeholder, "2 個は upstream"), "hint for upstream")

run = run_delete({ current = "old", branches = { main = {}, old = {}, b = { outside_head = true } } }, {})
assert_true(contains(run.prompts[1].items[1].subtitle, "main に切り替えると"), "empty notice guides")
run = run_delete({ current = "new", head = failed_result(1, ""), branches = { main = {}, c = { upstream = UP }, b = {} } }, {})
assert_eq(prompt_ids(run.prompts[1]), "c", "unborn HEAD only allows upstream-merged branches")
run = run_delete({ current = "main", head = TIMED_OUT, branches = { main = {}, b = {} } }, {})
assert_true(contains(run.prompts[1].items[1].subtitle, "タイムアウト"), "HEAD lookup failure")

-- Default branch detection.
run = run_delete({ current = "x", branches = { main = {}, master = {}, x = {}, y = {} } }, {})
assert_eq(run.base, "refs/heads/main", "falls back to main")
run = run_delete({ current = "x", branches = { master = {}, x = {} } }, {})
assert_eq(run.base, "refs/heads/master", "falls back to master")
assert_true(contains(run.prompts[1].items[1].title, "ありません"), "empty notice")
assert_true(contains(run.prompts[1].items[1].subtitle, "master"), "empty notice names the base")
run = run_delete({ origin = "trunk", current = "x", branches = { x = {}, y = {} } }, {})
assert_eq(run.base, "refs/remotes/origin/trunk", "remote default without a local copy")

-- Failures before listing: one notice with a reason.
local delete_failures = {
  { { cwd = false }, "作業ディレクトリ" },
  { { fail = { ["rev-parse"] = failed_result(128, "fatal: not a git repository") } }, "/work/my repo" },
  { { fail = { ["rev-parse"] = false } }, "git を実行できませんでした" },
  { { fail = { ["rev-parse"] = TIMED_OUT } }, "タイムアウト" },
  { { fail = { ["for-each-ref"] = failed_result(128, "fatal: broken\n") } }, "fatal: broken" },
  { { merged_fail = TIMED_OUT }, "タイムアウト" },
  { { branches = { solo = {} }, origin = false }, "デフォルトブランチを判定できません" },
}
for _, case in ipairs(delete_failures) do
  repo = sample_repo()
  for k, v in pairs(case[1]) do
    repo[k] = v
  end
  if repo.origin == false then
    repo.origin = nil
  end
  run = run_delete(repo, {})
  local notice = run.prompts[1].items[1]
  assert_true(contains(notice.title .. notice.subtitle, case[2]), "notice: " .. case[2])
  assert_true(not run.prompts[1].multiple, "no selection offered: " .. case[2])
end
run = run_delete(sample_repo(), {}, { server = "studio" })
assert_eq(run.reads, 0, "remote session is refused")
assert_eq(run.prompts[1].items[1].subtitle, "studio", "remote session notice")

-- Targets that stopped qualifying while the confirm screen was open.
local changes = {
  { function(r) r.branches["feat/b"].unmerged = true end, "マージされていません" },
  { function(r) r.current = "feat/b" end, "現在のブランチ" },
  { function(r) r.branches["feat/b"].worktree = "/work/new" end, "/work/new" },
  { function(r) r.branches["feat/b"] = nil end, "存在しません" },
  { function(r) r.origin = "feat/b" end, "デフォルトブランチ" },
  { function(r) r.branches["feat/b"].outside_head = true end, "trunk に切り替えて" },
  { function(r) r.branches["feat/b"] = { upstream = UP, track = "ahead 1" } end, "origin/up" },
}
for _, case in ipairs(changes) do
  repo = sample_repo()
  run = run_delete(repo, { { "feat/a", "feat/b" }, function() case[1](repo); return YES end })
  assert_eq(run.deletes[1], "branch -d -- feat/a", "stale target skipped: " .. case[2])
  assert_eq(prompt_ids(run.prompts[3]), "feat/b", "stale target named: " .. case[2])
  assert_true(contains(run.prompts[3].items[1].subtitle, case[2]), "stale reason: " .. case[2])
end

repo = sample_repo()
run = run_delete(repo, { { "feat/a", "feat/b" }, function()
  repo.fail = { ["for-each-ref"] = TIMED_OUT }
  return YES
end })
assert_eq(#run.deletes, 0, "nothing deleted when the re-check fails")
assert_eq(prompt_ids(run.prompts[3]), "feat/a,feat/b", "re-check failure names every target")

-- git branch -d refusals are reported per branch and never forced.
repo = sample_repo()
repo.refuse = {
  ["feat/a"] = "warning: not deleting branch 'feat/a'\nerror: the branch 'feat/a' is not fully merged.",
  ["feat/b"] = "error: cannot lock ref 'refs/heads/feat/b': File exists.",
}
run = run_delete(repo, { { "feat/a", "feat/b", "feat/c'$(x)" }, YES })
assert_eq(#run.deletes, 1, "refused delete is not retried")
assert_eq(prompt_ids(run.prompts[3]), "feat/a,feat/b", "only refused targets reported")
assert_true(contains(run.prompts[3].items[1].subtitle, "not fully merged"), "error preferred over warning")
assert_true(contains(run.prompts[3].items[2].subtitle, "cannot lock ref"), "each refusal has its reason")
repo = sample_repo()
repo.fail = { branch = false }
run = run_delete(repo, { { "feat/a" }, YES })
assert_true(contains(run.prompts[3].items[1].subtitle, "実行できませんでした"), "delete could not run")

-- Candidates leave room for the confirm row within 2000 items.
repo = { current = "main", branches = { main = {} } }
for i = 1, 2100 do
  repo.branches[string.format("b%04d", i)] = {}
end
run = run_delete(repo, { function(spec)
  local ids = {}
  for _, item in ipairs(spec.items) do
    table.insert(ids, item.id)
  end
  return ids
end })
assert_eq(#run.prompts[1].items, 1999, "delete candidates capped")
assert_eq(#run.prompts[2].items, 2000, "confirm screen within the limit")

if failures > 0 then
  io.stderr:write(string.format("%d test(s) failed\n", failures))
  os.exit(1)
end

print("ALL TESTS PASSED")
