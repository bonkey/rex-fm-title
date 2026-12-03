"""python3 -m unittest discover -s tests: whole daemon passes against a stub Rex and a stub model.

Rex is a stub executable on REX_BIN that answers from the scenario file a test writes. Its
`rex do` runs the real label.lua and load_config.lua under a host Lua (LUA, else `lua5.1` or `lua`
on PATH) through tests/rex_host.lua, which keeps the live session labels in a JSON file. The
model is a stub backend on REX_FM_TITLE_BACKEND that records what it was given and answers from
its own scenario file. Folders are real git checkouts in a temporary directory.
"""
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

TESTS = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(TESTS)
sys.path.insert(0, REPO)
import daemon  # noqa: E402

REX_HOST = os.path.join(TESTS, "rex_host.lua")
LABEL_LUA = os.path.join(REPO, "label.lua")
INIT_LUA = os.path.join(REPO, "init.lua")

ALPHA = "session:01a10cf3-2655-7e48-9b9c-43dd6612bef5"
BRAVO = "session:01a10d97-414b-79ee-9988-4d96d804ef90"


def host_lua():
    named = os.environ.get("LUA")
    if named:
        return named
    for name in ("lua5.1", "lua"):
        found = shutil.which(name)
        if found:
            return found
    return None


LUA = host_lua()

# A stand-in for `rex`: logs every argv, then answers from the scenario file. "down" fails every
# call, the way a CLI with no server to talk to does; a block in "capture_fails" fails its
# capture once. `do` runs the script under the host Lua.
REX_STUB = "#!" + sys.executable + " -S\n" + r"""
import json, os, subprocess, sys

argv = sys.argv[1:]
with open(os.environ["REX_CALLS"], "a", encoding="utf-8") as handle:
    handle.write(json.dumps(argv, ensure_ascii=False) + "\n")
with open(os.environ["REX_SCENARIO"], encoding="utf-8") as handle:
    scenario = json.load(handle)


def answer(value):
    if value is None:
        sys.stderr.write("rex: not found\n")
        sys.exit(1)
    sys.stdout.write(value if isinstance(value, str) else json.dumps(value))
    sys.exit(0)


if scenario.get("down"):
    sys.stderr.write("rex: cannot connect to the Rex server\n")
    sys.exit(1)
if argv[:1] == ["--autostart=false"]:
    argv = argv[1:]
if argv[:3] == ["session", "ls", "--json"]:
    answer({"sessions": [{"session_id": s, "label": s} for s in scenario["sessions"]]})
if argv[:2] == ["session", "inspect"]:
    answer(scenario["views"].get(argv[2]))
if argv[:1] == ["capture"] and argv[5:] == ["--trim", "--unwrap"]:
    block = argv[4]
    if block in scenario.get("capture_fails", []):
        scenario["capture_fails"].remove(block)
        with open(os.environ["REX_SCENARIO"], "w", encoding="utf-8") as handle:
            json.dump(scenario, handle, ensure_ascii=False)
        answer(None)
    answer(scenario["screens"].get(block))
if argv[:2] == ["block", "call"] and argv[-1] == "pwd":
    answer(scenario["pwd"].get(argv[5]))
if argv[:1] == ["do"] and argv[2:3] == ["--args"]:
    sys.exit(subprocess.call([os.environ["LUA"], os.environ["REX_HOST"], argv[1], argv[3],
                              os.environ["REX_LABELS"]]))
sys.exit(2)
"""

# A stand-in for the on-device model, with fm's interface: records its stdin, then answers with
# the first reply in the scenario whose "match" is in the text. A reply may rename a session's
# live label first, as a person would while the model runs.
MODEL_STUB = "#!" + sys.executable + " -S\n" + r"""
import json, os, sys

text = sys.stdin.read()
with open(os.environ["MODEL_CALLS"], "a", encoding="utf-8") as handle:
    handle.write(json.dumps(text, ensure_ascii=False) + "\n")
with open(os.environ["MODEL_SCENARIO"], encoding="utf-8") as handle:
    replies = json.load(handle)
reply = next((r for r in replies if r.get("match", "") in text), {"reply": "Stub Title"})
if "rename" in reply:
    with open(os.environ["REX_LABELS"], encoding="utf-8") as handle:
        world = json.load(handle)
    world["labels"][reply["rename"][0]] = reply["rename"][1]
    with open(os.environ["REX_LABELS"], "w", encoding="utf-8") as handle:
        json.dump(world, handle, ensure_ascii=False)
sys.stdout.write(reply.get("reply", "") + "\n")
sys.exit(reply.get("exit", 0))
"""


def executable(path, body):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(body)
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)


def git(*args):
    subprocess.run(["git"] + list(args), check=True, stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL)


class StopLoop(Exception):
    pass


class Collect(object):
    """A stand-in stderr that keeps what the daemon logs."""

    def __init__(self):
        self.text = ""

    def write(self, text):
        self.text += text

    def flush(self):
        pass


@unittest.skipUnless(LUA, "needs a host Lua: install lua, or set LUA")
class RexWorld(unittest.TestCase):
    """A stub Rex, a stub model, real checkouts and every state file in a temporary directory."""

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="rex-fm-title-")
        self.addCleanup(shutil.rmtree, self.root, True)
        bin_dir = os.path.join(self.root, "bin")
        os.makedirs(bin_dir)
        executable(os.path.join(bin_dir, "rex"), REX_STUB)
        executable(os.path.join(bin_dir, "model"), MODEL_STUB)
        self.scenario = {"sessions": [], "views": {}, "screens": {}, "pwd": {}}
        self.env = {
            "HOME": self.root,
            "XDG_STATE_HOME": os.path.join(self.root, "state"),
            "XDG_CONFIG_HOME": os.path.join(self.root, "config"),
            "REX_BIN": os.path.join(bin_dir, "rex"),
            "REX_SCENARIO": os.path.join(self.root, "rex.json"),
            "REX_CALLS": os.path.join(self.root, "rex-calls"),
            "REX_LABELS": os.path.join(self.root, "labels.json"),
            "REX_HOST": REX_HOST,
            "LUA": LUA,
            "REX_FM_TITLE_BACKEND": os.path.join(bin_dir, "model"),
            "MODEL_SCENARIO": os.path.join(self.root, "model.json"),
            "MODEL_CALLS": os.path.join(self.root, "model-calls"),
            # A temporary directory may sit inside a checkout of its own.
            "GIT_CEILING_DIRECTORIES": os.path.dirname(self.root),
        }
        self.stderr = Collect()
        for patcher in (mock.patch.dict(os.environ, self.env),
                        mock.patch.object(sys, "stderr", self.stderr)):
            patcher.start()
            self.addCleanup(patcher.stop)
        self.write_scenario()
        self.given_model([])
        self.given_live_labels({})
        self.settings = daemon.Settings()
        self.cache = {}

    # ------------------------------------------------------------- the world

    def write_scenario(self):
        with open(self.env["REX_SCENARIO"], "w", encoding="utf-8") as handle:
            json.dump(self.scenario, handle, ensure_ascii=False)

    def given(self, **fields):
        self.scenario.update(fields)
        self.write_scenario()

    def given_model(self, replies):
        with open(self.env["MODEL_SCENARIO"], "w", encoding="utf-8") as handle:
            json.dump(replies, handle, ensure_ascii=False)

    def given_live_labels(self, labels):
        with open(self.env["REX_LABELS"], "w", encoding="utf-8") as handle:
            json.dump({"labels": labels, "renames": 0}, handle, ensure_ascii=False)

    def given_record(self, session_id, record):
        os.makedirs(daemon.labels_dir(), exist_ok=True)
        with open(os.path.join(daemon.labels_dir(), session_id + ".json"), "w",
                  encoding="utf-8") as handle:
            json.dump(record, handle, ensure_ascii=False)

    def folder(self):
        return tempfile.mkdtemp(prefix="folder-", dir=self.root)

    def checkout(self, branch):
        path = self.folder()
        git("init", "-q", "-b", branch, path)
        return path

    def switch_branch(self, path, branch):
        git("-C", path, "symbolic-ref", "HEAD", "refs/heads/" + branch)

    def session(self, session_id, screen, path):
        """A session whose active window focuses its second block, which works in `path`."""
        block = "block:" + session_id
        self.scenario["sessions"].append(session_id)
        self.scenario["views"][session_id] = {
            "session_id": session_id,
            "active_window_id": "window:" + session_id,
            "windows": [
                {"window_id": "window:other", "focused_block_id": "block:elsewhere"},
                {"window_id": "window:" + session_id, "focused_block_id": block},
            ],
        }
        self.scenario["screens"][block] = screen
        self.scenario["pwd"][block] = {"pwd": "file://studio.local" + path}
        self.write_scenario()
        self.given_live_labels(dict(self.live_labels(), **{session_id: "quiet-meadow"}))

    def set_screen(self, session_id, screen):
        self.scenario["screens"]["block:" + session_id] = screen
        self.write_scenario()

    # -------------------------------------------------------------- outcomes

    def poll(self):
        return daemon.poll_once(self.settings, self.cache)

    def model_inputs(self):
        try:
            with open(self.env["MODEL_CALLS"], encoding="utf-8") as handle:
                return [json.loads(line) for line in handle]
        except OSError:
            return []

    def world(self):
        with open(self.env["REX_LABELS"], encoding="utf-8") as handle:
            return json.load(handle)

    def live_labels(self):
        return self.world()["labels"]

    def record(self, session_id):
        return daemon.label_record(session_id)

    def label_updates(self):
        """The --args of every label.lua run the daemon asked Rex for."""
        with open(self.env["REX_CALLS"], encoding="utf-8") as handle:
            calls = [json.loads(line) for line in handle]
        return [json.loads(argv[4]) for argv in calls if argv[1:3] == ["do", LABEL_LUA]]


class Poll(RexWorld):

    def test_every_session_names_its_own_screen_branch_and_purpose(self):
        self.session(ALPHA, "$ make test\nlogin crash on ipad", self.checkout("eng-42-login"))
        self.given_record(ALPHA, {"purpose": "Fix the login crash"})
        self.session(BRAVO, "$ npm run build\nsearch filter reset broken", self.checkout("search"))
        self.poll()
        self.assertEqual(self.model_inputs(), [
            'Task:\n"""\nPurpose: Fix the login crash Branch: eng-42-login make test login '
            'crash on ipad\n"""\n',
            'Task:\n"""\nBranch: search npm run build search filter reset broken\n"""\n',
        ])

    def test_purpose_and_branch_come_before_a_long_scrollback(self):
        self.session(ALPHA, "old line\n" * 500 + "fix the cache key", self.checkout("cache"))
        self.given_record(ALPHA, {"purpose": "Cache key rework"})
        self.poll()
        self.assertTrue(self.model_inputs()[0].startswith(
            'Task:\n"""\nPurpose: Cache key rework Branch: cache old line'))
        self.assertTrue(self.model_inputs()[0].endswith('old line fix the cache key\n"""\n'))

    def test_a_title_goes_to_the_base_behind_the_existing_glyphs(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.given_record(ALPHA, {"base": "quiet-meadow", "stack": "◆", "pr": "✅",
                                  "written": "◆✅ quiet-meadow"})
        self.given_live_labels({ALPHA: "◆✅ quiet-meadow"})
        self.given_model([{"reply": "Login Crash Fix"}])
        self.poll()
        self.assertEqual(self.label_updates(),
                         [{"session": ALPHA, "slot": "base", "value": "login-crash-fix"}])
        self.assertEqual(self.live_labels()[ALPHA], "◆✅ login-crash-fix")

    def test_title_mode_writes_a_title(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.given_model([{"reply": "Login Crash Fix"}])
        self.settings = daemon.Settings({"mode": "title"})
        self.poll()
        self.assertEqual(self.live_labels()[ALPHA], "Login Crash Fix")

    def test_a_meaningful_change_names_the_session_again(self):
        for change, mutate in [
            ("screen", lambda path: self.set_screen(ALPHA, "now the settings screen layout")),
            ("branch", lambda path: self.switch_branch(path, "settings")),
            ("purpose", lambda path: self.given_record(ALPHA, {"purpose": "Settings layout"})),
        ]:
            with self.subTest(change=change):
                self.setUp()
                checkout = self.checkout("main")
                self.session(ALPHA, "login crash on ipad", checkout)
                self.poll()
                mutate(checkout)
                self.poll()
                self.assertEqual(len(self.model_inputs()), 2)

    def test_an_unchanged_or_whitespace_only_refresh_asks_the_model_once(self):
        for change, screen in [
            ("unchanged", "login crash on ipad"),
            ("whitespace", "  login   crash\n\n on ipad  \n"),
        ]:
            with self.subTest(change=change):
                self.setUp()
                self.session(ALPHA, "login crash on ipad", self.checkout("main"))
                self.poll()
                self.set_screen(ALPHA, screen)
                self.poll()
                self.assertEqual(len(self.model_inputs()), 1)

    def test_the_same_name_for_a_new_screen_renames_once(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.given_model([{"reply": "Login Crash Fix"}])
        self.poll()
        self.set_screen(ALPHA, "still the login crash on ipad")
        self.poll()
        self.assertEqual(len(self.model_inputs()), 2)
        self.assertEqual(len(self.label_updates()), 1)
        self.assertEqual(self.world()["renames"], 1)

    def test_a_short_screen_is_settled_without_the_model(self):
        self.session(ALPHA, "ok", self.folder())
        self.poll()
        self.poll()
        self.assertEqual(self.model_inputs(), [])
        self.assertEqual(self.live_labels()[ALPHA], "quiet-meadow")

    def test_a_ticket_url_alone_names_the_session_without_the_model(self):
        self.session(ALPHA, "https://linear.app/acme/issue/ENG-42/probe-fails", self.folder())
        self.poll()
        self.assertEqual(self.model_inputs(), [])
        self.assertEqual(self.live_labels()[ALPHA], "eng-42")

    def test_a_session_without_a_focused_block_is_left_alone(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.scenario["views"][ALPHA] = {"session_id": ALPHA, "windows": []}
        self.write_scenario()
        self.poll()
        self.assertEqual(self.model_inputs(), [])

    def test_a_top_level_focused_block_is_used(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.scenario["views"][ALPHA] = {"session_id": ALPHA, "focused_block_id": "block:" + ALPHA}
        self.write_scenario()
        self.given_model([{"reply": "Login Crash Fix"}])
        self.poll()
        self.assertEqual(self.live_labels()[ALPHA], "login-crash-fix")


class Protection(RexWorld):

    def test_a_renamed_session_never_reaches_the_model(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.given_record(ALPHA, {"base": "My Name", "renamed": True, "written": "My Name"})
        self.given_live_labels({ALPHA: "My Name"})
        self.poll()
        self.assertEqual(self.model_inputs(), [])
        self.assertEqual(self.live_labels()[ALPHA], "My Name")

    def test_a_rename_during_generation_keeps_the_manual_name(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.given_record(ALPHA, {"base": "quiet-meadow", "stack": "◆",
                                  "written": "◆ quiet-meadow"})
        self.given_live_labels({ALPHA: "◆ quiet-meadow"})
        self.given_model([{"reply": "Login Crash Fix", "rename": [ALPHA, "◆ My Name"]}])
        self.poll()
        self.set_screen(ALPHA, "now the settings screen layout")
        self.poll()
        self.assertEqual(self.live_labels()[ALPHA], "◆ My Name")
        self.assertEqual(self.record(ALPHA)["renamed"], True)
        self.assertEqual(len(self.model_inputs()), 1)


class Failures(RexWorld):

    def test_a_failed_model_keeps_the_label_and_the_other_sessions_go_on(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.session(BRAVO, "search filter reset broken", self.checkout("main"))
        self.given_model([{"match": "login", "exit": 1}, {"reply": "Search Filter Reset"}])
        self.poll()
        self.assertEqual(self.live_labels(), {ALPHA: "quiet-meadow", BRAVO: "search-filter-reset"})

    def test_a_failed_model_is_retried_a_bounded_number_of_times(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.given_model([{"exit": 1}])
        self.poll()
        self.poll()
        self.poll()
        self.poll()
        self.poll()
        self.assertEqual(len(self.model_inputs()), 3)

    def test_a_failed_screen_read_is_retried_on_the_next_pass(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.session(BRAVO, "search filter reset broken", self.checkout("main"))
        self.given(capture_fails=["block:" + ALPHA])
        self.given_model([{"match": "login", "reply": "Login Crash Fix"},
                          {"reply": "Search Filter Reset"}])
        self.poll()
        self.assertEqual(self.live_labels(), {ALPHA: "quiet-meadow", BRAVO: "search-filter-reset"})
        self.poll()
        self.assertEqual(self.live_labels()[ALPHA], "login-crash-fix")

    def test_the_screen_stays_out_of_the_logs(self):
        self.session(ALPHA, "secret token hunter2 in the login crash", self.checkout("main"))
        self.given_model([{"exit": 1}])
        self.poll()
        with open(os.path.join(daemon.state_dir(), "runtime.log"), encoding="utf-8") as handle:
            runtime_log = handle.read()
        self.assertNotIn("hunter2", self.stderr.text + runtime_log)
        self.assertIn("no title from the model", self.stderr.text)

    def test_the_loop_titles_sessions_again_after_an_outage(self):
        self.session(ALPHA, "login crash on ipad", self.checkout("main"))
        self.given(down=True)
        self.given_model([{"reply": "Login Crash Fix"}])
        sleeps = []

        def sleep(seconds):
            sleeps.append(seconds)
            if len(sleeps) == 1:
                self.given(down=False)
            else:
                raise StopLoop()

        with self.assertRaises(StopLoop):
            daemon.run_loop(sleep=sleep)
        self.assertEqual(self.live_labels()[ALPHA], "login-crash-fix")
        self.assertEqual(sleeps, [30, 30])


class SettingsLoading(RexWorld):

    def write_config(self, text):
        os.makedirs(os.path.dirname(daemon.config_path()), exist_ok=True)
        with open(daemon.config_path(), "w", encoding="utf-8") as handle:
            handle.write(text)

    def write_setup_options(self, options):
        os.makedirs(daemon.state_dir(), exist_ok=True)
        with open(os.path.join(daemon.state_dir(), "setup-options.json"), "w") as handle:
            json.dump(options, handle)

    def test_no_config_gives_the_defaults(self):
        settings = daemon.load_settings(None)
        self.assertEqual((settings.mode, settings.poll_interval), ("slug", 30))

    def test_config_lua_sets_mode_and_interval(self):
        self.write_config('return { mode = "title", poll_interval = 12 }\n')
        settings = daemon.load_settings(None)
        self.assertEqual((settings.mode, settings.poll_interval), ("title", 12))

    def test_setup_options_override_config_lua(self):
        self.write_config('return { mode = "title", poll_interval = 12 }\n')
        self.write_setup_options({"mode": "slug"})
        settings = daemon.load_settings(None)
        self.assertEqual((settings.mode, settings.poll_interval), ("slug", 12))

    def test_unreadable_values_fall_back_to_defaults(self):
        self.write_config('return { mode = "shout", poll_interval = 1 }\n')
        settings = daemon.load_settings(None)
        self.assertEqual((settings.mode, settings.poll_interval), ("slug", 5))

    def test_an_outage_keeps_the_current_settings(self):
        self.write_config('return { mode = "title" }\n')
        self.given(down=True)
        current = daemon.Settings({"poll_interval": 60})
        self.assertIs(daemon.load_settings(current), current)


class Setup(RexWorld):

    def run_setup(self, options_lua):
        script = os.path.join(self.root, "setup.lua")
        with open(script, "w", encoding="utf-8") as handle:
            handle.write('dofile(%s).setup(%s)\nreturn {}\n' % (json.dumps(INIT_LUA), options_lua))
        return subprocess.run([LUA, REX_HOST, script, "{}", self.env["REX_LABELS"]],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def test_setup_options_reach_the_daemon(self):
        self.assertEqual(self.run_setup('{ mode = "title", poll_interval = 10 }').returncode, 0)
        settings = daemon.load_settings(None)
        self.assertEqual((settings.mode, settings.poll_interval), ("title", 10))

    def test_setup_refuses_an_unknown_option(self):
        done = self.run_setup('{ interval = 10 }')
        self.assertNotEqual(done.returncode, 0)
        self.assertIn(b"unknown setup option interval", done.stderr)


if __name__ == "__main__":
    unittest.main()
