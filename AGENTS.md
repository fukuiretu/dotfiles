# AGENTS.md

## Layout

- `mise.toml`: the owner's macOS setup (`mise bootstrap`) and the check tasks.
- `config/`: dotfiles. `mise.toml` symlinks some of them into `$HOME`.
- `config/rex/`: Rex extensions, symlinked to `~/.config/rex`. `init.lua` loads each action module. `github_pr_common.lua` is shared code, and `watch_review_prs.lua` is a standalone `rex do` script.
- `tests/rex/`: unit tests. `run_tests.lua` holds the shared mocks and runs every `*_test.lua`.
- `selene.toml`, `rex.yml`, `stylua.toml`: Lua lint and format settings.

## Verify a change

```sh
mise run fmt    # format Lua
mise run check  # Lua 5.1 and zsh syntax, tests, lint, format check
```

CI runs the same `mise run check`. The tasks install their own pinned tools; only `mise` and `zsh` are needed.

## Rex extensions

Docs: [Lua API](https://www.superlogical.com/rex/docs/reference/lua.md), [Custom UI](https://www.superlogical.com/rex/docs/customize/custom-ui).

- Add one module per extension at `config/rex/<name>.lua`, load it with `require("<name>")` in `config/rex/init.lua`, and register it with `rex.action`. `config/rex/git_branches.lua` is a typical example.
- Start the file with the usual header comment. Write the action `title` in English as `"<Category>: <Title>"`, and `description` and picker messages in Japanese.
- Add `rex.bind` only when a keybinding is requested. Otherwise leave the action in the Command Palette.
- Add `tests/rex/<name>_test.lua` for each new extension. Return the helpers under test in a table at the end of the module. Tests run on plain Lua 5.1, so they lack Rex's extra libraries such as `bit` and `utf8` unless mocked or given a fallback.
- Resolve commands from absolute paths first (for example `/opt/homebrew/bin/git`), pass a `timeout`, and handle both a `nil` result and `result.ok == false`.

### Rex constraints

- Rex runs Lua 5.1, plus a few extensions listed in the Lua API docs.
- `io.popen` and `os.execute` raise errors inside Rex. Use `rex.exec(argv, opts)`.
- `rex.exec` runs on the machine that loaded the config, even for a remote session (`ctx.server` is set).
- `rex.ui.input` and `rex.ui.pick` work only inside an action's `run` and the functions it calls directly. They fail through `pcall`/`xpcall`, `rex.invoke`, library callbacks, and functions bound directly to a key.
- `rex.ui.pick` takes at most 2,000 items, and each `id` must be unique.
