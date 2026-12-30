-- Unit tests for config/rex/git_branches.lua. Run with: lua tests/rex/run_tests.lua

local t = ...
local assert_eq, assert_true = t.assert_eq, t.assert_true

local gitb = require("git_branches")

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
