-- Unit tests for config/rex/screen_links.lua. Run with: lua tests/rex/run_tests.lua

local t = ...
local assert_eq, assert_true = t.assert_eq, t.assert_true
local actions, reset_mocks = t.actions, t.reset_mocks
local ok_result, failed_result, TIMED_OUT = t.ok_result, t.failed_result, t.TIMED_OUT

-- screen_links execution path with rex.block.call, rex.exec and rex.ui.pick mocked
local links_mod = require("screen_links")

-- opts.files: absolute paths that exist. opts.errors[method]: error text.
local function run_links(opts)
  reset_mocks()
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
assert_eq(
  s.titles,
  "https://new.test/ https://old.test/ src/a.lua build/out.js README.md /etc/hosts",
  "newest first, deduped, existing paths only"
)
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
  screen = tricky,
  files = { "/work/" .. tricky },
  answer = "1",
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
  {
    { screen = "/etc/hosts", files = { "/etc/hosts" }, answer = "1", errors = { input = "x", write = "closed" } },
    2,
    "closed",
  },
}
for _, case in ipairs(error_cases) do
  local item = notice(run_links(case[1]), case[2])
  assert_eq(item.id, "__screen_links_error__", "error notice: " .. case[3])
  assert_true(
    (item.subtitle or ""):find(case[3], 1, true) ~= nil,
    "error reason: " .. case[3] .. ": " .. tostring(item.subtitle)
  )
end
