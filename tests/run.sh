#!/bin/sh
# Offline tests for the naming runtime (runtime/bin/fm-title), ported from herdr-fm-title. No
# Rex or model: a stub backend answers. PATH is a directory of symlinks to basic tools plus
# shims, so each case controls whether fm and swiftc exist. The Python parts run on
# REX_FM_TITLE_PYTHON, by default the 3.9 behind /usr/bin/python3, the oldest one the runtime
# supports.
set -u
repo=$(cd "$(dirname "$0")/.." && pwd -P)
REX_FM_TITLE_PYTHON=$("${REX_FM_TITLE_PYTHON:-/usr/bin/python3}" -c 'import sys; print(sys.executable)') || exit 1
export REX_FM_TITLE_PYTHON
T=$(mktemp -d "${TMPDIR:-/tmp}/rex-fm-title-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0

check() { # check NAME COMMAND… — runs COMMAND in a subshell, counts the result
  name=$1
  shift
  if ("$@"); then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $name"; fi
}
eq() { [ "$1" = "$2" ] || { printf '  expected: [%s]\n  actual:   [%s]\n' "$2" "$1"; return 1; }; }

# --- environment -----------------------------------------------------------------------------
mkdir -p "$T/tools"
for t in sh awk tr sed cut iconv wc find mkdir date tail mv rm cat jq dirname nohup rmdir cp chmod \
  grep ln readlink ls touch sleep env cmp head basename mktemp sort; do
  p=$(command -v "$t") && ln -s "$p" "$T/tools/$t"
done

# Backend stub: fm's interface; stdin to $T/stdin, arguments to $T/stub.args, reply from
# \$STUB_REPLY, exit \$STUB_EXIT.
cat >"$T/stub" <<EOF
#!/bin/sh
cat >"$T/stdin"
printf '%s\n' "\$*" >"$T/stub.args"
echo x >>"$T/stub.calls"
printf '%s\n' "\${STUB_REPLY-Stub Title}"
exit \${STUB_EXIT:-0}
EOF
chmod +x "$T/stub"

reset() { # fresh HOME, XDG dirs and logs for each case
  rm -rf "$T/h" "$T/stdin" "$T/stub.calls" "$T/stub.args" "$T/bin"
  mkdir -p "$T/h" "$T/bin"
  export HOME="$T/h" XDG_STATE_HOME="$T/h/state" XDG_DATA_HOME="$T/h/data" \
    XDG_CONFIG_HOME="$T/h/config"
  export PATH="$T/bin:$T/tools"
  unset REX_FM_TITLE_BACKEND STUB_REPLY STUB_EXIT
}
use_stub() { export REX_FM_TITLE_BACKEND="$T/stub"; }
fm_title() { t=$1; shift; printf '%s' "$t" | "$repo/runtime/bin/fm-title" "$@"; }
calls() { [ -f "$T/stub.calls" ] && wc -l <"$T/stub.calls" | tr -d ' ' || echo 0; }

# --- fm-title: text preparation --------------------------------------------------------------
t_pasted() { reset; use_stub; fm_title 'fix the login
<pasted_content id="1">
secret pasted lines
</pasted_content id="1">
please now' >/dev/null && eq "$(sed -n 3p "$T/stdin")" "fix the login please now"; }
t_slash_args() { reset; use_stub; fm_title '/code-review spec.md in detail' >/dev/null && eq "$(sed -n 3p "$T/stdin")" "spec.md in detail"; }
t_slash_bare() { reset; use_stub; ! fm_title '/clear' && eq "$(calls)" 0; }
t_path_prompt() { reset; use_stub; fm_title '/Users/me/app.swift crashes on launch' >/dev/null &&
  eq "$(sed -n 3p "$T/stdin")" "/Users/me/app.swift crashes on launch"; }
t_short() { reset; use_stub; ! fm_title 'meh' && ! fm_title 'fix it' && eq "$(calls)" 0; }
check "fm-title removes pasted blocks" t_pasted
check "fm-title keeps slash command arguments" t_slash_args
check "fm-title skips a bare slash command" t_slash_bare
check "fm-title keeps a prompt starting with a path" t_path_prompt
check "fm-title skips prompts under 3 words" t_short

# --- fm-title: cleaning ----------------------------------------------------------------------
clean() { reset; use_stub; STUB_REPLY=$1 fm_title 'fix the login crash on ipad' --mode title; }
t_quotes() { eq "$(clean '"Login Crash Fix"')" "Login Crash Fix"; }
t_pathword() { eq "$(clean 'Add Captions to @scripts/promo/intro-video/')" "Add Captions"; }
t_words() { eq "$(clean 'Herdr Plugin for Tab Name Generation')" "Herdr Plugin Tab Name"; }
t_short_keeps() { eq "$(clean 'Add Captions to Video')" "Add Captions to Video"; }
t_article() { eq "$(clean 'The Dark Theme Fix')" "Dark Theme Fix"; }
t_punct() { eq "$(clean 'Stats Task: Show Costs.')" "Stats Task Show Costs"; }
t_lines() { eq "$(clean '

Title Here
second line')" "Title Here"; }
t_empty() { ! clean ''; }
t_oneword() { ! clean 'Ok' && ! clean 'The Fix'; }
t_quoted() { reset; use_stub; fm_title 'fix the login crash on ipad' >/dev/null &&
  eq "$(tr '\n' '|' <"$T/stdin")" 'Task:|"""|fix the login crash on ipad|"""|'; }
t_failed() { reset; use_stub; ! STUB_EXIT=1 fm_title 'fix the login crash on ipad' && grep -q 'backend failed' "$XDG_STATE_HOME/rex/rex-fm-title/runtime.log"; }
t_logcap() { reset; use_stub; log=$XDG_STATE_HOME/rex/rex-fm-title/runtime.log; mkdir -p "$(dirname "$log")"
  head -c 102400 /dev/zero | tr '\0' x >"$log"
  ! STUB_EXIT=1 fm_title 'fix the login crash on ipad' && eq "$(wc -c <"$log" | tr -d ' ')" 51200 && tail -n1 "$log" | grep -q 'backend failed'; }
t_cut() { eq "$(clean 'Supercalifragilistic Internationalization Refactor')" "Supercalifragilistic Internationalizatio"; }
t_endpunct() { eq "$(clean "'Refactor Parser C++'")" "Refactor Parser C"; }
t_apostrophe() { eq "$(clean "Don't Crash Parser")" "Don't Crash Parser"; }
check "fm-title strips quotes" t_quotes
check "fm-title drops path-like words and a trailing small word" t_pathword
check "fm-title drops small words from a long reply, then keeps 4" t_words
check "fm-title keeps small words inside a title of up to 4 words" t_short_keeps
check "fm-title drops a leading article" t_article
check "fm-title strips colons and trailing punctuation" t_punct
check "fm-title takes the first non-empty line" t_lines
check "fm-title fails on an empty reply" t_empty
check "fm-title rejects a one-word title" t_oneword
check "fm-title sends the prompt quoted" t_quoted
check "fm-title logs a failed backend" t_failed
check "fm-title keeps the log under 100 KB by dropping its older half" t_logcap
check "fm-title cuts a title at 40 characters, even mid-word" t_cut
check "fm-title strips leading quotes and trailing punctuation marks" t_endpunct
check "fm-title keeps an apostrophe inside a word" t_apostrophe

# --- fm-title: modes --------------------------------------------------------------------------
slug() { reset; use_stub; STUB_REPLY=$1 fm_title 'fix the login crash on ipad'; }
t_slug_default() { eq "$(slug 'Login Crash Fix')" "login-crash-fix" && grep -q 'at most 3 words' "$T/stub.args"; }
t_title_words() { reset; use_stub; fm_title 'fix the login crash on ipad' --mode title >/dev/null && grep -q 'at most 4 words' "$T/stub.args"; }
t_slug_terse() { eq "$(slug 'Session Duration And Cost Display')" "session-duration-cost" && eq "$(slug 'Add Captions to Video')" "add-captions-video"; }
t_slug_ascii() { eq "$(slug 'Zażółć Gęślą Jaźń')" "zazolc-gesla-jazn" && eq "$(slug "Don't Crash UTF-8 Parser")" "dont-crash-utf-8"; }
t_slug_long() { eq "$(slug 'Supercalifragilistic Internationalization Refactor')" "supercalifragilistic"; }
t_mode_bogus() { reset; use_stub; ! fm_title 'fix the login crash on ipad' --mode bogus && eq "$(calls)" 0; }
check "fm-title: slug is the default, asked for at most 3 words" t_slug_default
check "fm-title: --mode title asks for at most 4 words" t_title_words
check "fm-title: a slug drops small words and keeps 3" t_slug_terse
check "fm-title: a slug is lowercase ASCII" t_slug_ascii
check "fm-title: a slug keeps whole words within 24 characters" t_slug_long
check "fm-title: an unknown --mode gives no title" t_mode_bogus

# --- fm-title: tickets -----------------------------------------------------------------------
LINEAR='the slash probe checks fail, see https://linear.app/acme/issue/ENG-42/probe-fails'
GITHUB='look at https://github.com/bonkey/herdr-fm-title/pull/12 login crash on ipad'
t_url_ticket() { reset; use_stub; out=$(STUB_REPLY='Slash Probe Checks Fail' fm_title "$LINEAR") &&
  eq "$out" "eng-42-slash-probe-checks" && eq "$(sed -n 3p "$T/stdin")" "the slash probe checks fail, see" &&
  eq "$(STUB_REPLY='Slash Probe Checks Fail' fm_title "$LINEAR" --mode title)" "ENG-42 Slash Probe Checks Fail"; }
t_url_github() { reset; use_stub; eq "$(STUB_REPLY='Login Crash Fix' fm_title "$GITHUB")" "herdr-fm-title-12-login-crash-fix" &&
  eq "$(STUB_REPLY='Login Crash Fix' fm_title "$GITHUB" --mode title)" "herdr-fm-title#12 Login Crash Fix"; }
t_url_only() { reset; use_stub; eq "$(fm_title 'https://linear.app/acme/issue/ENG-42/probe-fails')" "eng-42" &&
  eq "$(fm_title 'see https://linear.app/acme/issue/ENG-42/probe-fails' --mode title)" "ENG-42" && eq "$(calls)" 0; }
t_url_plain() { reset; use_stub; ! fm_title 'fix https://example.com/docs/page crash' && eq "$(calls)" 0; }
t_ticket_echo() { reset; use_stub; eq "$(STUB_REPLY='ENG-42 Probe Fix' fm_title "$LINEAR")" "eng-42-probe-fix" &&
  eq "$(STUB_REPLY='Fix #12 Login Crash' fm_title "$GITHUB" --mode title)" "herdr-fm-title#12 Fix Login Crash"; }
check "fm-title: a ticket URL prefixes its key, and the model never sees the URL" t_url_ticket
check "fm-title: a GitHub issue or PR URL prefixes repo#number" t_url_github
check "fm-title: a ticket URL with too little text names the session after the ticket" t_url_only
check "fm-title: a URL without a ticket is dropped like any other" t_url_plain
check "fm-title: the ticket is not repeated when the model echoes it" t_ticket_echo
BARE='fix ENG-42 crash when parsing UTF-8 input on login'
t_bare_schema() { reset; use_stub; out=$(STUB_REPLY='{"title": "Login UTF-8 Parsing Fix", "ticket": "ENG-42"}' fm_title "$BARE") &&
  eq "$out" "eng-42-login-utf-8-parsing" && grep -q -- "--schema $repo/runtime/ticket-schema.json" "$T/stub.args"; }
t_bare_guard() { reset; use_stub; eq "$(STUB_REPLY='{"title": "Node Upgrade Key Fix", "ticket": "ENG-7"}' fm_title 'bump node to 22 and fix the PLAT-9 key loading')" "node-upgrade-key"; }
t_bare_none() { reset; use_stub; eq "$(STUB_REPLY='{"ticket": "", "title": "Cache Hashing Change"}' fm_title 'fix the LOGIN-2 cache hashing' --mode title)" "Cache Hashing Change"; }
t_bare_plain() { reset; use_stub; eq "$(STUB_REPLY='Login Crash Fix' fm_title "$BARE")" "login-crash-fix"; }
t_no_candidates() { reset; use_stub; fm_title 'switch hashing from MD5 to SHA-256 in the cache layer' >/dev/null &&
  ! grep -q -- --schema "$T/stub.args" && fm_title "$LINEAR ENG-7" >/dev/null && ! grep -q -- --schema "$T/stub.args"; }
check "fm-title: with a bare key the model picks the ticket through the schema" t_bare_schema
check "fm-title: a ticket the model invents is ignored" t_bare_guard
check "fm-title: the model may find no ticket among the keys" t_bare_none
check "fm-title: a reply that isn't JSON is a plain title" t_bare_plain
check "fm-title: no schema without bare keys, or with a URL ticket" t_no_candidates

# --- fm-title: backend order -----------------------------------------------------------------
fm_shim() { # fm_shim available|unavailable
  cat >"$T/bin/fm" <<EOF
#!/bin/sh
case \$1 in available) [ "$1" = available ] ;; respond) cat >/dev/null; echo "Fm Title" ;; esac
EOF
  chmod +x "$T/bin/fm"
}
swift_bin() { mkdir -p "$XDG_STATE_HOME/rex/rex-fm-title/bin" && printf '#!/bin/sh\ncat >/dev/null; echo "Swift Title"\n' >"$XDG_STATE_HOME/rex/rex-fm-title/bin/title" &&
  chmod +x "$XDG_STATE_HOME/rex/rex-fm-title/bin/title"; }
swiftc_shim() { # writes a working binary to the -o path; logs every call
  cat >"$T/bin/swiftc" <<EOF
#!/bin/sh
echo "\$*" >>"$T/swiftc.log"
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && out=\$2; shift; done
printf '#!/bin/sh\ncat >/dev/null; echo "Built Title"\n' >"\$out" && chmod +x "\$out"
EOF
  printf '#!/bin/sh\necho called >>"%s/swift.log"\n' "$T" >"$T/bin/swift"
  chmod +x "$T/bin/swiftc" "$T/bin/swift"
}
t_fm_first() { reset; fm_shim available; swift_bin; eq "$(fm_title 'fix the login crash on ipad' --mode title)" "Fm Title"; }
t_swift_next() { reset; fm_shim unavailable; swift_bin; eq "$(fm_title 'fix the login crash on ipad' --mode title)" "Swift Title"; }
t_none() { reset; fm_shim unavailable; ! fm_title 'fix the login crash on ipad'; }
t_build() {
  reset; rm -f "$T/swiftc.log" "$T/swift.log"; swiftc_shim
  ! fm_title 'fix the login crash on ipad' || return 1
  i=0; while [ ! -x "$XDG_STATE_HOME/rex/rex-fm-title/bin/title" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  eq "$(fm_title 'fix the login crash on ipad' --mode title)" "Built Title" && eq "$(wc -l <"$T/swiftc.log" | tr -d ' ')" 1 && [ ! -e "$T/swift.log" ]
}
t_stale() { reset; swiftc_shim; swift_bin; touch -t 200001010000 "$XDG_STATE_HOME/rex/rex-fm-title/bin/title"; rm -f "$T/swiftc.log"
  ! fm_title 'fix the login crash on ipad' || return 1
  i=0; while [ -d "$XDG_STATE_HOME/rex/rex-fm-title/build.lock" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  eq "$(wc -l <"$T/swiftc.log" | tr -d ' ')" 1; }
check "fm-title prefers fm" t_fm_first
check "fm-title uses the Swift binary without fm" t_swift_next
check "fm-title fails with no backend" t_none
check "fm-title builds the Swift binary once in the background, never the interpreter" t_build
t_lock_fresh() { reset; rm -f "$T/swiftc.log"; swiftc_shim; mkdir -p "$XDG_STATE_HOME/rex/rex-fm-title/build.lock"
  ! fm_title 'fix the login crash on ipad' && sleep 0.3 && [ ! -e "$T/swiftc.log" ]; }
t_lock_stale() { reset; rm -f "$T/swiftc.log"; swiftc_shim; mkdir -p "$XDG_STATE_HOME/rex/rex-fm-title/build.lock"
  touch -t 200001010000 "$XDG_STATE_HOME/rex/rex-fm-title/build.lock"
  ! fm_title 'fix the login crash on ipad' || return 1
  i=0; while [ ! -x "$XDG_STATE_HOME/rex/rex-fm-title/bin/title" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  eq "$(wc -l <"$T/swiftc.log" | tr -d ' ')" 1; }
check "fm-title rebuilds a binary older than title.swift" t_stale
check "fm-title leaves a build to the process holding the lock" t_lock_fresh
check "fm-title takes over a build lock older than 10 minutes" t_lock_stale

t_nopython() { reset; use_stub; ! printf 'fix the login crash on ipad' | REX_FM_TITLE_PYTHON=/nonexistent "$repo/runtime/bin/fm-title"; }
check "without Python fm-title gives no title" t_nopython

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
