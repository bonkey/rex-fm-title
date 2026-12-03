#!/usr/bin/env python3
# One long-lived loop: every pass, read each Rex session's purpose, the branch
# of the folder its focused block works in, and the recent part of that block's
# screen, and when that context changed, ask Apple's on-device model for a
# title and put it in the `base` slot of the session's shared label.
#
#   python3 daemon.py           loop; launchd keeps it running
#   python3 daemon.py --once    one pass, then exit (manual refresh, development)
#
# Rex going away is ordinary: the server restarts, the app updates. A pass that
# cannot reach Rex changes nothing and the next one tries again, inside the
# same process.
#
# The context goes to the model on its stdin and never into a log.

import hashlib
import json
import os
import sys
import time

import rex_session
from rex_session import RexUnavailable, run

sys.path.insert(0, os.path.join(rex_session.HERE, "runtime"))
from rex_fm_title import prefilter, title  # noqa: E402

SLOT = "base"
MODES = title.MODES
DEFAULT_MODE = "slug"
DEFAULT_POLL_INTERVAL = 30
MIN_POLL_INTERVAL = 5
GIT_TIMEOUT = 5
# A model call that fails is tried again on this many passes in all, then the
# session waits for its context to change.
MAX_ATTEMPTS = 3
# What of the context goes to the model: the purpose and the branch first,
# then the most recent lines of the screen, so older scrollback never crowds
# them out of what the pre-filter keeps.
PURPOSE_CHARS = 300
SCREEN_LINES = 40
SCREEN_CHARS = 1000


def base_dir(variable, fallback, *parts):
    """A directory under an XDG base directory, or under its usual default."""
    return os.path.join(os.environ.get(variable) or os.path.expanduser(fallback), *parts)


def state_dir():
    return base_dir("XDG_STATE_HOME", "~/.local/state", "rex", "rex-fm-title")


def config_path():
    return os.path.join(base_dir("XDG_CONFIG_HOME", "~/.config", "rex", "rex-fm-title"),
                        "config.lua")


def labels_dir():
    """Where label.lua keeps one file per session."""
    return base_dir("XDG_STATE_HOME", "~/.local/state", "rex", "labels")


def log(message):
    sys.stderr.write("%s fm-title: %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), message))
    sys.stderr.flush()


# ------------------------------------------------------------------ settings


def is_number(value):
    """True for a Lua number as JSON carries it; a boolean is not one."""
    return isinstance(value, (int, float)) and not isinstance(value, bool)


class Settings(object):
    """The naming mode and the seconds between passes, defaults for anything
    the options leave out or set to something unreadable."""

    def __init__(self, values=None):
        values = values or {}
        self.mode = values.get("mode") if values.get("mode") in MODES else DEFAULT_MODE
        interval = values.get("poll_interval")
        self.poll_interval = DEFAULT_POLL_INTERVAL
        if is_number(interval):
            self.poll_interval = max(MIN_POLL_INTERVAL, int(interval))


def read_setup_options(path):
    """The explicit options a setup call left behind; empty without them."""
    try:
        with open(path, "r", encoding="utf-8") as handle:
            options = json.load(handle)
    except (OSError, ValueError):
        return {}
    return options if isinstance(options, dict) else {}


def load_settings(previous):
    """config.lua, loaded by Rex's Lua, under the options setup wrote.

    No config.lua means the defaults. One Rex cannot load right now keeps the
    settings the daemon already runs with, and the next pass tries again.
    """
    values = {}
    path = config_path()
    if os.path.exists(path):
        try:
            values = rex_session.load_lua_table(path)
        except (RexUnavailable, ValueError) as exc:
            log("config %s: %s; keeping the current settings" % (path, exc))
            return previous
    values.update(read_setup_options(os.path.join(state_dir(), "setup-options.json")))
    return Settings(values)


# ------------------------------------------------------------------- context


def label_record(session_id):
    """The session's shared label file as label.lua keeps it; empty for a
    session that has none or one that cannot be read."""
    if not session_id or "/" in session_id or session_id.startswith("."):
        return {}
    try:
        with open(os.path.join(labels_dir(), session_id + ".json"), encoding="utf-8") as handle:
            record = json.load(handle)
    except (OSError, ValueError):
        return {}
    return record if isinstance(record, dict) else {}


def git_branch(path):
    """The checked-out branch, or "" for no checkout, a detached head or a git
    that could not answer."""
    if not path or not os.path.isdir(path):
        return ""
    rc, out, _ = run(["git", "-C", path, "branch", "--show-current"], GIT_TIMEOUT)
    return out.strip() if rc == 0 else ""


def compose(purpose, branch, screen):
    """The text the model summarizes: purpose and branch, then the recent screen."""
    lines = []
    if purpose:
        lines.append("Purpose: " + purpose[:PURPOSE_CHARS])
    if branch:
        lines.append("Branch: " + branch)
    recent = "\n".join(screen.splitlines()[-SCREEN_LINES:])[-SCREEN_CHARS:]
    lines.append(recent)
    return "\n".join(lines)


def read_context(session_id, record):
    """The composed context of the session's focused block, or None for a
    session with no focused block. Raises RexUnavailable when Rex cannot say."""
    block = rex_session.focused_block(session_id)
    if not block:
        return None
    screen = rex_session.capture(session_id, block)
    branch = git_branch(rex_session.block_pwd(session_id, block))
    purpose = record.get("purpose")
    return compose(purpose.strip() if isinstance(purpose, str) else "", branch, screen)


def input_key(prepared, mode):
    """What decides the title: the prepared text, the ticket or candidate keys
    and the mode, hashed so the cache keeps no context."""
    effective = json.dumps([prepared.text, prepared.ticket, prepared.candidates, mode])
    return hashlib.sha256(effective.encode("utf-8")).hexdigest()


# ---------------------------------------------------------------------- cache


def cache_path():
    return os.path.join(state_dir(), "cache.json")


def load_cache():
    """{session_id: entry} as the last pass saved it; empty without one.

    An entry is {"input": key, "name": the base last applied, "done": whether
    that input is settled, "attempts": failed tries at it}.
    """
    try:
        with open(cache_path(), encoding="utf-8") as handle:
            cache = json.load(handle)
    except (OSError, ValueError):
        return {}
    if not isinstance(cache, dict):
        return {}
    return {key: entry for key, entry in cache.items() if isinstance(entry, dict)}


def save_cache(cache):
    """Write the cache whole, through a rename."""
    path = cache_path()
    temporary = path + ".tmp"
    try:
        os.makedirs(state_dir(), exist_ok=True)
        with open(temporary, "w", encoding="utf-8") as handle:
            json.dump(cache, handle, indent=2, sort_keys=True, ensure_ascii=False)
        os.replace(temporary, path)
    except OSError as exc:
        log("cache file: %s" % exc)


def settled(entry, key):
    """True when this input needs no model call: it was applied, or it failed
    as often as it may."""
    return entry.get("input") == key and (
        entry.get("done") or entry.get("attempts", 0) >= MAX_ATTEMPTS)


def failed(entry, key):
    """The entry after one more failed try at this input."""
    attempts = entry.get("attempts", 0) + 1 if entry.get("input") == key else 1
    return {"input": key, "name": entry.get("name", ""), "done": False, "attempts": attempts}


# ----------------------------------------------------------------------- pass


def apply_name(session_id, name):
    """True once label.lua took the name for the session's base."""
    try:
        rex_session.update_label(session_id, SLOT, name)
    except RexUnavailable as exc:
        log("session %s: %s" % (session_id, exc))
        return False
    if label_record(session_id).get("renamed") is True:
        log("session %s keeps the name a person gave it" % session_id)
    return True


def refresh(session_id, entry, mode):
    """The session's cache entry after this pass; the same entry when nothing
    could be learned."""
    record = label_record(session_id)
    if record.get("renamed") is True:
        return entry
    try:
        context = read_context(session_id, record)
    except RexUnavailable as exc:
        log("session %s: %s" % (session_id, exc))
        return entry
    if context is None:
        return entry
    prepared = prefilter.prepare(context)
    key = input_key(prepared, mode)
    if settled(entry, key):
        return entry
    name = title.name_for(prepared, mode)
    if name is None and title.needs_model(prepared):
        log("session %s: no title from the model" % session_id)
        return failed(entry, key)
    if name and name != entry.get("name") and not apply_name(session_id, name):
        return failed(entry, key)
    return {"input": key, "name": name or entry.get("name", ""), "done": True, "attempts": 0}


def poll_once(settings, cache):
    """One pass over every session, updating `cache` in place and saving it.
    False when Rex could not list its sessions."""
    try:
        sessions = rex_session.list_sessions()
    except RexUnavailable as exc:
        log("rex unavailable: %s" % exc)
        return False
    for session_id in sessions:
        try:
            cache[session_id] = refresh(session_id, cache.get(session_id, {}), settings.mode)
        except Exception as exc:
            log("session %s: %r" % (session_id, exc))
    for gone in set(cache) - set(sessions):
        del cache[gone]
    save_cache(cache)
    return True


def run_loop(sleep=time.sleep):
    """Pass forever. A Rex that is down costs the passes it is down for and
    nothing more: sessions are listed afresh on every pass, so titles resume as
    soon as Rex is back, without a restart of this job."""
    settings, cache = Settings(), load_cache()
    while True:
        settings = load_settings(settings)
        poll_once(settings, cache)
        sleep(settings.poll_interval)


def main(argv):
    if argv == ["--once"]:
        return 0 if poll_once(load_settings(Settings()), load_cache()) else 1
    if argv:
        sys.stderr.write("usage: daemon.py [--once]\n")
        return 2
    run_loop()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
