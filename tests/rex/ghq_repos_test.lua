-- Unit tests for config/rex/ghq_repos.lua. Run with: lua tests/rex/run_tests.lua

local t = ...
local assert_eq = t.assert_eq

local ghq = require("ghq_repos")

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
