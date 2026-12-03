#!/usr/bin/env python3
# The Rex side of the daemon: the one place that knows how to launch the Rex
# CLI and what its JSON looks like.
#
#   rex session ls --json                    {"sessions": [{"session_id", "label", ...}]}
#   rex session inspect <id> --json          {"session_id", "focused_block_id"} or
#                                            {"session_id", "active_window_id",
#                                             "windows": [{"window_id", "focused_block_id"}]}
#   rex capture -s <id> -b <block> --trim --unwrap
#                                            the block's screen as plain text
#   rex block call -s <id> -b <block> pwd    {"pwd": "file://host/path"} or a bare path,
#                                            or {} when the shell never reported one
#   rex do label.lua --args <json>           sets one slot of the shared label
#   rex do load_config.lua --args <json> --json
#                                            the table config.lua returns
#
# Every call is bounded by a timeout and never starts a Rex server of its own
# (`--autostart=false`): while Rex is down every call fails, and the daemon
# retries on its next pass rather than launching a server nobody asked for.

import json
import os
import shutil
import subprocess
import sys
from urllib.parse import unquote, urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
LABEL_SCRIPT = os.path.join(HERE, "label.lua")
CONFIG_SCRIPT = os.path.join(HERE, "load_config.lua")
REX_TIMEOUT = 10
# Where the macOS app keeps its CLI. The Versions/Current link is kept
# unresolved, so an app update does not strand the path.
BUNDLED_REX = os.path.join(
    "~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current",
    "Rex Server.app/Contents/MacOS/rex",
)


class RexUnavailable(Exception):
    """Rex did not answer, or answered with something that cannot be read.

    Nothing is known about what it was asked, so the caller retries later.
    """


def run(argv, timeout):
    """(returncode, stdout, stderr). A timed-out command returns 124, like coreutils."""
    try:
        done = subprocess.run(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return 124, "", "timed out after %ss" % timeout
    except OSError as exc:
        return 127, "", str(exc)
    return (
        done.returncode,
        done.stdout.decode("utf-8", "replace"),
        done.stderr.decode("utf-8", "replace"),
    )


def rex_binary():
    """The absolute Rex CLI: REX_BIN, then PATH, then the one the app bundles.

    launchd starts the daemon with a bare PATH, so the bundled location is what
    finds Rex there when nothing else names it.
    """
    named = os.environ.get("REX_BIN")
    if named:
        return os.path.abspath(os.path.expanduser(named))
    found = shutil.which("rex")
    if found:
        return os.path.abspath(found)
    bundled = os.path.expanduser(BUNDLED_REX)
    if sys.platform == "darwin" and os.path.isfile(bundled):
        return bundled
    return "rex"


def rex(*args):
    """stdout of one bounded Rex CLI call; RexUnavailable when it fails.

    Rex's error text goes into the exception, never what a screen holds: the
    capture is only ever returned.
    """
    rc, out, err = run([rex_binary(), "--autostart=false"] + list(args), REX_TIMEOUT)
    if rc != 0:
        detail = err.strip().splitlines()
        raise RexUnavailable(
            "rex %s: %s" % (args[0], detail[-1] if detail else "exited %d" % rc)
        )
    return out


def rex_json(*args):
    """One Rex CLI call whose answer is a JSON object."""
    out = rex(*args)
    try:
        answer = json.loads(out)
    except ValueError:
        answer = None
    if not isinstance(answer, dict):
        raise RexUnavailable("rex %s: unreadable answer" % args[0])
    return answer


def list_sessions():
    """The full ID of every session, in the order Rex lists them.

    A list Rex cannot give, or one with a record that is not a session, raises:
    a partial list would read as the other sessions having closed.
    """
    rows = rex_json("session", "ls", "--json").get("sessions")
    if not isinstance(rows, list):
        raise RexUnavailable("rex session ls: no session list")
    sessions = []
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("session_id"), str) \
                or not row["session_id"]:
            raise RexUnavailable("rex session ls: unreadable session record")
        sessions.append(row["session_id"])
    return sessions


def focused_block(session_id):
    """The session's focused block; "" when it has none.

    Rex names it at the top of the view, or on the active window of a view
    that lists its windows. A view that describes another session raises.
    """
    view = rex_json("session", "inspect", session_id, "--json")
    if view.get("session_id") != session_id:
        raise RexUnavailable("rex session inspect: unexpected view of %s" % session_id)
    block = view.get("focused_block_id")
    if isinstance(block, str) and block:
        return block
    active = view.get("active_window_id")
    windows = view.get("windows")
    for window in windows if isinstance(windows, list) else []:
        if isinstance(window, dict) and active and window.get("window_id") == active:
            block = window.get("focused_block_id")
            return block if isinstance(block, str) else ""
    return ""


def capture(session_id, block_id):
    """The block's screen, trimmed and with wrapped lines joined."""
    return rex("capture", "-s", session_id, "-b", block_id, "--trim", "--unwrap")


def block_pwd(session_id, block_id):
    """The block's working directory as a local path; "" when it reports none."""
    answer = rex_json("block", "call", "-s", session_id, "-b", block_id, "pwd")
    reported = answer.get("pwd")
    return path_from_pwd(reported) if isinstance(reported, str) else ""


def path_from_pwd(reported):
    """A local path from what `pwd` reports: a file:// URL or a bare path."""
    if reported.startswith("file://"):
        return unquote(urlsplit(reported).path)
    return reported if reported.startswith("/") else ""


def update_label(session_id, slot, value):
    """Set one slot of the session's shared label through label.lua.

    The arguments go as one JSON object rather than KEY=VALUE pairs, so the
    value arrives as the exact string, whatever it reads like.
    """
    args = json.dumps(
        {"session": session_id, "slot": slot, "value": value}, ensure_ascii=False
    )
    rex("do", LABEL_SCRIPT, "--args", args)


def load_lua_table(path):
    """The table a Lua file returns, loaded by Rex's own Lua, as a dict."""
    answer = rex("do", CONFIG_SCRIPT, "--args", json.dumps({"path": path}), "--json")
    try:
        table = json.loads(answer)
    except ValueError:
        raise RexUnavailable("rex do %s: unreadable answer" % CONFIG_SCRIPT)
    if table == []:
        # An empty Lua table has no way to say it is not a list.
        return {}
    if not isinstance(table, dict):
        raise ValueError("%s does not return a table" % path)
    return table
