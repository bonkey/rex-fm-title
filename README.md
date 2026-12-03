# rex-fm-title

[Rex](https://www.superlogical.com/rex) plugin: title each session from its real context (its screen, its branch and its purpose) with Apple's on-device model.

It is the Rex counterpart of [herdr-fm-title](https://github.com/bonkey/herdr-fm-title).

## Status

Port planned. Nothing is installable yet.

## Session label

`label.lua` sets one slot of a session's label and keeps the others. rex-stack-icon owns `stack`, rex-pr-emoji owns `pr` and rex-fm-title owns `base`. The label reads the stack and PR glyphs, one space, then the base. State lives in `~/.local/state/rex/labels/<session-id>.json`.

The file is a byte-for-byte copy of the shared helper in [rex-pr-emoji](https://github.com/bonkey/rex-pr-emoji/blob/main/label.lua). Change it there first, then copy it here unchanged, so every slot writer locks and stores labels the same way.

```sh
rex do label.lua session=<session-id> slot=<stack|pr|base> value=<text>
rex do label.lua --args '{"session":"<session-id>","slot":"base","value":"42"}'
```

From Lua, `dofile("label.lua").update(session_id, slot, value)` returns `{ label, changed }`, where `changed` says whether Rex was asked to rename, or `nil` and an error.

Once a person renames a session, its name becomes the base and base updates leave it alone. Stack and PR glyphs still change in front of it.

Every writer holds the session lock, the directory `<session-id>.json.lock`, while it reads and saves the state file. A lock older than 30 seconds was left by a writer that died, and the next writer breaks it.

## Development

The tests run headless with a stub Rex API and need Lua 5.1.

```sh
lua5.1 tests/test_label.lua
```

Without `lua5.1` on PATH, build the stock [Lua 5.1.5](https://www.lua.org/ftp/lua-5.1.5.tar.gz) sources with `make macosx` and pass `src/lua` instead. The tests put their label files in a `mktemp -d` directory under `$TMPDIR`.

## License

MIT
