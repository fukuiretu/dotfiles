-- Unit tests for config/rex/delete_merged_branches.lua. Run with: lua tests/rex/run_tests.lua

local t = ...
local assert_eq, assert_true, fail = t.assert_eq, t.assert_true, t.fail
local actions, reset_mocks = t.actions, t.reset_mocks
local ok_result, failed_result, TIMED_OUT = t.ok_result, t.failed_result, t.TIMED_OUT

-- delete_merged_branches execution path with rex.exec, rex.block.call and
-- rex.ui.pick mocked
local delb = require("delete_merged_branches")

-- repo.branches maps name -> { unmerged, worktree, upstream, track, outside_head }.
-- repo.current is HEAD and repo.origin is the branch origin/HEAD points at.
local function run_delete(repo, answers, ctx)
  reset_mocks()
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
        table.insert(
          out,
          "refs/heads/"
            .. name
            .. "\t"
            .. (current and "*" or " ")
            .. "\t"
            .. worktree
            .. "\t\t"
            .. (repo.branches[name].upstream or "")
            .. "\t"
            .. (repo.branches[name].track or "")
            .. "\n"
        )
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
      trunk = {},
      main = {},
      master = {},
      develop = {},
      wip = {},
      ["in-worktree"] = { worktree = "/work/other" },
      unmerged = { unmerged = true },
      ["feat/a"] = {},
      ["feat/b"] = {},
      ["feat/c'$(x)"] = {},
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
  run = run_delete(repo, {
    { YES, "feat/a", "feat/b" },
    function(spec)
      for _, item in ipairs(spec.items) do
        assert_true(seen[item.id] == nil, "unique confirm id")
        seen[item.id] = true
      end
      return spec.items[row].id
    end,
  })
  assert_eq(#run.deletes, 0, "target row does not delete: " .. row)
  assert_eq(run.reads, 1, "target row does not re-check: " .. row)
  assert_eq(#run.prompts, 2, "target row ends quietly: " .. row)
end

-- Only branches `git branch -d` accepts are offered.
local UP = "refs/remotes/origin/up"
repo = {
  current = "old",
  branches = {
    main = {},
    old = {},
    a = {},
    b = { outside_head = true },
    c = { outside_head = true, upstream = UP },
    d = { outside_head = true, upstream = UP, track = "behind 2" },
    e = { upstream = UP, track = "ahead 1" },
    f = { upstream = UP, track = "ahead 1, behind 2" },
    g = { upstream = UP, track = "gone" },
    h = { outside_head = true, upstream = UP, track = "gone" },
  },
}
run = run_delete(repo, {})
assert_eq(prompt_ids(run.prompts[1]), "a,c,d,g", "branches git would refuse are excluded")
assert_true(contains(run.prompts[1].placeholder, "2 個は main に切り替えると"), "hint to switch")
assert_true(contains(run.prompts[1].placeholder, "2 個は upstream"), "hint for upstream")

run = run_delete({ current = "old", branches = { main = {}, old = {}, b = { outside_head = true } } }, {})
assert_true(contains(run.prompts[1].items[1].subtitle, "main に切り替えると"), "empty notice guides")
run = run_delete(
  { current = "new", head = failed_result(1, ""), branches = { main = {}, c = { upstream = UP }, b = {} } },
  {}
)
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
  run = run_delete(repo, {
    { "feat/a", "feat/b" },
    function()
      case[1](repo)
      return YES
    end,
  })
  assert_eq(run.deletes[1], "branch -d -- feat/a", "stale target skipped: " .. case[2])
  assert_eq(prompt_ids(run.prompts[3]), "feat/b", "stale target named: " .. case[2])
  assert_true(contains(run.prompts[3].items[1].subtitle, case[2]), "stale reason: " .. case[2])
end

repo = sample_repo()
run = run_delete(repo, {
  { "feat/a", "feat/b" },
  function()
    repo.fail = { ["for-each-ref"] = TIMED_OUT }
    return YES
  end,
})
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
run = run_delete(repo, {
  function(spec)
    local ids = {}
    for _, item in ipairs(spec.items) do
      table.insert(ids, item.id)
    end
    return ids
  end,
})
assert_eq(#run.prompts[1].items, 1999, "delete candidates capped")
assert_eq(#run.prompts[2].items, 2000, "confirm screen within the limit")
