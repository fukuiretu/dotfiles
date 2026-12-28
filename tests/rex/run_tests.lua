-- Unit tests for config/rex/zsh_history.lua, config/rex/ghq_repos.lua,
-- and config/rex/git_branches.lua.
-- Run from the repository root:
--   lua tests/rex/run_tests.lua
--   lua5.4 tests/rex/run_tests.lua

local root = arg and arg[0] and arg[0]:match("(.+)/tests/rex/run_tests%.lua$") or "."
package.path = root .. "/config/rex/?.lua;" .. package.path

-- Mock Rex APIs so require() can load the action modules outside Rex.
rex = {
  action = function() end,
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

if failures > 0 then
  io.stderr:write(string.format("%d test(s) failed\n", failures))
  os.exit(1)
end

print("ALL TESTS PASSED")
