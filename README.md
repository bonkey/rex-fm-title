# rex-fm-title

[Rex](https://www.superlogical.com/rex) plugin: title each session from its real context (its screen, its branch and its purpose) with Apple's on-device model.

It is the Rex counterpart of [herdr-fm-title](https://github.com/bonkey/herdr-fm-title), whose naming code it carries.

## Install

Requires macOS 26 or newer on Apple silicon with Apple Intelligence turned on (System Settings → Apple Intelligence & Siri) and its model downloaded, Rex 0.1.0-preview.21 or newer, Python 3.9 or newer (standard library only) and git. No build step.

The model is reached through the `fm` command when it is on `PATH` and `fm available` succeeds. Without it, the plugin compiles `runtime/title.swift` with `swiftc` (from Xcode or its Command Line Tools) into `~/.local/state/rex/rex-fm-title/bin/title`, once, in the background; sessions stay untitled until that build is done. No text leaves the Mac.

On the machine running the Rex server:

    git clone https://github.com/bonkey/rex-fm-title ~/.config/rex/plugins/rex-fm-title

Add these lines to `~/.config/rex/init.lua`:

    package.path = os.getenv("HOME") .. "/.config/rex/plugins/?/init.lua;" .. package.path
    require("rex-fm-title").setup({})

and run `rex config reload`.

The naming runs in a polling job under launchd, which starts it at login and restarts it if it dies (`KeepAlive`). launchd gives a job a bare `PATH`, so render the plist with absolute paths for Python, the Rex CLI, git and the model tools, then bootstrap it:

    cd ~/.config/rex/plugins/rex-fm-title

    rex_bin="$(command -v rex || echo "$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex")"
    job_path="$(dirname "$(command -v git)"):/usr/bin:/bin"
    plist="$HOME/Library/LaunchAgents/dev.bauke.rex-fm-title.plist"

    mkdir -p ~/.local/state/rex/rex-fm-title "$(dirname "$plist")"
    sed -e "s|@PYTHON@|$(command -v python3)|" -e "s|@REPO@|$PWD|" \
        -e "s|@PATH@|$job_path|" -e "s|@REX_BIN@|$rex_bin|" -e "s|@HOME@|$HOME|g" \
        launchd/dev.bauke.rex-fm-title.plist > "$plist"
    plutil -lint "$plist"
    launchctl bootstrap gui/$(id -u) "$plist"

`job_path` has to reach `fm` (`/usr/bin/fm` on macOS 26) or `swiftc` (`/usr/bin/swiftc`). `launchctl kickstart -k gui/$(id -u)/dev.bauke.rex-fm-title` restarts the job after a change, and `launchctl bootout gui/$(id -u)/dev.bauke.rex-fm-title` removes it. Its log is `~/.local/state/rex/rex-fm-title/daemon.log`.

To title once by hand, without launchd:

    python3 daemon.py --once

### Stop agents naming their own sessions

An agent that renames its session competes with this plugin, and Rex reads that rename as a person's. Where the Rex CLI supports it, set its skills up without session naming:

    rex skill setup --session-naming=false

On an older Rex, whose `rex skill setup` has no such flag, remove only the SessionStart instruction it installed to rename the session, and leave the rest of the agent's settings as they are. This plugin never edits agent settings, hooks or transcripts.

## Behavior

Every `poll_interval` seconds the job lists the sessions of the local Rex server (`rex session ls --json`) and, for each one:

1. Skips it when its label file says a person renamed it (`renamed`). A protected session never reaches the model.
2. Finds its focused block (`rex session inspect <id> --json`), whether or not the session itself is the one in front, and reads that block's screen (`rex capture -s <id> -b <block> --trim --unwrap`) and folder (`rex block call -s <id> -b <block> pwd`, a path or a `file://` URL). The branch is `git -C <folder> branch --show-current`.
3. Puts the purpose (from `~/.local/state/rex/labels/<session id>.json`, written by [rex-wt-purpose](https://github.com/bonkey/rex-wt-purpose)) and the branch first, then the last 40 lines of the screen, so older scrollback never crowds them out. A missing purpose or branch is left out.
4. Prepares that text as herdr-fm-title does: URLs go, and a ticket URL names the ticket; whitespace collapses; the result is cut to 1500 characters. The prepared text, the ticket or candidate keys and the mode are hashed. When the hash matches what the session was last titled from, nothing more happens, so a screen that only changed its whitespace costs nothing.
5. Asks the model for a name, with the text on its stdin. Text under 3 words gets no name and no model call, unless a ticket URL names it alone (`eng-42`).
6. Writes the name to the label's `base` slot through `label.lua`. Stack and PR glyphs stay in front of it. A name equal to the one last written is not written again, so Rex is not asked to rename.

`label.lua` checks the live label again while it holds the session lock. A label that no longer reads what was last written was renamed by hand, maybe while the model ran; the person's name becomes the base and stays.

Failures leave the label as it is and the other sessions go on. A failed model call is tried again on the next passes, three times in all for the same context, then the session waits for its context to change. A failed Rex read is retried on the next pass. While the Rex server is down every pass fails, is logged and changes nothing; the first pass after Rex comes back lists the sessions again and titles them, in the same process. Every Rex call is bounded by a timeout and none starts a Rex server (`--autostart=false`). `REX_BIN` names the Rex CLI; without it the job looks on `PATH`, then where the Rex app bundles its CLI.

Screen text, purposes and branches go to the model on stdin and never into a log. The cache, `~/.local/state/rex/rex-fm-title/cache.json`, keeps only hashes and the names written.

## Configuration

`setup` takes two options:

    require("rex-fm-title").setup({ mode = "title", poll_interval = 60 })

- `mode`: `"slug"` (default) names a session like `login-crash-fix`, `"title"` like `Login Crash Fix`. A ticket comes first: `eng-42-login-crash` or `ENG-42 Login Crash`.
- `poll_interval`: seconds between passes, 30 by default, at least 5.

The same options can live in `~/.config/rex/rex-fm-title/config.lua`, a Lua table that Rex's own Lua loads (through `load_config.lua`). See `config.example.lua`. The file runs in an empty environment: it is settings, not a script. An option given to `setup` wins over `config.lua`, which wins over the defaults.

`setup` writes its options to `~/.local/state/rex/rex-fm-title/setup-options.json` and refuses an option it does not know. `setup({})` clears what an earlier `setup` wrote. The job reads both files on every pass, so a change takes effect at the next one after `rex config reload`. No `config.lua` means the defaults; one that Rex cannot load right now keeps the settings the job already runs with, and the next pass tries again. `$XDG_CONFIG_HOME` and `$XDG_STATE_HOME` move both directories where they are set.

Runtime artifacts all live in `~/.local/state/rex/rex-fm-title/`: `daemon.log`, `runtime.log` (model failures, capped at 100 KB), `cache.json`, `setup-options.json` and the Swift fallback in `bin/`.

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

The naming seam reads text on stdin and prints a name, without Rex:

    printf 'fix the login crash on ipad' | runtime/bin/fm-title --mode title

`REX_FM_TITLE_BACKEND` replaces the model with any command that takes `fm respond`'s `-i <instructions> [--schema <file>]`, reads the text on stdin and prints a reply.

The tests need no Rex server and no model. Rex is a stub executable on `REX_BIN` whose `rex do` runs the real `label.lua` and `load_config.lua` under a host Lua through `tests/rex_host.lua`, and the model is a stub backend. The headless test dependencies are Python 3.9+, git, a Lua interpreter on `PATH` (`lua5.1` or `lua`, or `LUA=/path/to/lua`) and, for the plist check, macOS's `plutil`:

    python3 -m unittest discover -s tests
    tests/run.sh
    plutil -lint launchd/dev.bauke.rex-fm-title.plist
    lua5.1 tests/test_label.lua

`tests/run.sh` holds the naming cases ported from herdr-fm-title. Without a Lua interpreter the daemon tests are skipped, not failed. `tests/test_label.lua` needs Lua 5.1; without `lua5.1` on PATH, build the stock [Lua 5.1.5](https://www.lua.org/ftp/lua-5.1.5.tar.gz) sources with `make macosx` and pass `src/lua` instead. The tests put their files in temporary directories under `$TMPDIR`.

## License

MIT. The naming code under `runtime/` comes from [herdr-fm-title](https://github.com/bonkey/herdr-fm-title) (commit `a1dc519`), also MIT.
