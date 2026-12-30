-- Unit tests for config/rex/zsh_history.lua. Run with: lua tests/rex/run_tests.lua

local t = ...
local assert_eq, assert_true = t.assert_eq, t.assert_true

local hist = require("zsh_history")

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
