#!/usr/bin/env python3
"""Exercise the linked backend and REPL without GTK, network or real accounts."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

cli, backend = (str(Path(arg).resolve()) for arg in sys.argv[1:])
with tempfile.TemporaryDirectory(prefix="parla-cli-") as folder:
    root = Path(folder)
    settings = root / "config/parla/settings.ini"
    settings.parent.mkdir(parents=True)
    store = root / "shared-accounts"
    escaped_store = str(store).replace("\\", "\\\\")
    original = ("[General]\ndefault_account_addr=user2@example.org\n"
                "auto_download_limit=262144\nfuture_setting=preserved\n"
                f"accounts_path={escaped_store}\n")
    settings.write_text(original, encoding="utf-8")
    log = root / "rpc.log"
    env = dict(os.environ, XDG_CONFIG_HOME=str(root / "config"),
               XDG_DATA_HOME=str(root / "data"), XDG_CACHE_HOME=str(root / "cache"),
               PARLA_RPC_SERVER=backend, PARLA_CHECK_UPDATES="0", LANGUAGE="C",
               PARLA_TEST_LOG=str(log))
    env.pop("DC_ACCOUNTS_PATH", None)
    env.pop("PARLA_TEST_SERVER", None)
    subprocess.run([backend], env=env, check=True, timeout=15)
    settings.write_text(original, encoding="utf-8")
    env["PARLA_TEST_SERVER"] = "normal"

    def run(commands, **changes):
        result = subprocess.run([cli], input=commands, encoding="utf-8", capture_output=True,
                                env=dict(env, **changes), timeout=15)
        assert result.returncode == 0, result.stderr
        assert not result.stderr, result.stderr
        return result.stdout

    assert subprocess.run([cli, "--help"], env=env, capture_output=True,
                          timeout=5).returncode == 0
    text = "hello \"world\" \\ café " + "x" * 12000
    output = run("settings\naccounts\nchats\nmessages 10\nsend 10 " + text +
                 '\nsend 10 /me waves back\nrpc test_echo ["quoted text", 42]\naccount 1\nquit\n')
    assert "account 2" in output and "Account 1" in output, output
    assert str(store) in output and "Startup updates: false" in output, output
    assert "10\tShared chat\t2 unread" in output, output
    assert "Alice: Shared history" in output and "Sent 43" in output, output
    assert "\t* Alice waves hello\n" in output, output
    assert '["quoted text",42]' in output, output
    lines = log.read_text(encoding="utf-8").splitlines()
    assert lines[0] == str(store) and lines[-1] == "EOF", lines
    calls = [json.loads(line) for line in lines[1:-1]]
    assert [c["params"] for c in calls if c["method"] == "select_account"] == [[2], [1]]
    downloads = [c["params"] for c in calls if c["method"] == "batch_set_config"]
    assert downloads == [[1, {"download_limit": "262144"}], [2, {"download_limit": "262144"}]] * 2
    sent = [c["params"] for c in calls if c["method"] == "send_msg"]
    assert [params[:2] for params in sent] == [[2, 10], [2, 10]], sent
    assert [params[2]["text"] for params in sent] == [text, "/me waves back"], sent
    assert settings.read_text(encoding="utf-8") == original  # Reading never rewrites GUI preferences.

    # The REPL and GUI share both the switch and the cached filter list.
    reel = "https://www.instagram.com/reel/Example-88-/"
    tracked = reel + "?gwpx=c2hhcmU"
    output = run(f"/set\nsend 10 {tracked}\n/set notracklinks=on\nsend 10 See {tracked}!\n")
    assert "notracklinks = off" in output and "notracklinks = on" in output
    calls = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()[1:-1]]
    assert [c["params"][2]["text"] for c in calls if c["method"] == "send_msg"] == [tracked, f"See {reel}!"]
    assert "future_setting=preserved" in settings.read_text(encoding="utf-8")
    assert "notracklinks = on" in run("/set notracklinks\n")
    settings.write_text(original + "clean_pasted_links=true\ntracking_filter_enabled=true\n"
                        "tracking_filter_url=https://example.org/filter.txt\n", encoding="utf-8")
    settings.with_name("tracking_filter.txt").write_text("||instagram.com^$removeparam=custom\n", encoding="utf-8")
    output = run(f"send 10 {tracked}&custom=test\n/set notracklinks off\nsend 10 {tracked}&custom=test\n")
    assert "notracklinks = off" in output
    calls = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()[1:-1]]
    assert [c["params"][2]["text"] for c in calls if c["method"] == "send_msg"] == [tracked, tracked + "&custom=test"]
    settings.write_text(original, encoding="utf-8")

    output = run("/offline\naccount 1\nchats\n/online\nquit\n")
    assert "Mail sync paused for all accounts." in output, output
    assert "Mail sync enabled for all accounts." in output, output
    assert "10\tShared chat\t2 unread" in output, output
    calls = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()[1:-1]]
    assert [(c["method"], c["params"]) for c in calls if c["method"] in (
        "select_account", "start_io_for_all_accounts", "stop_io_for_all_accounts",
        "get_chatlist_entries",
    )] == [
        ("select_account", [2]),
        ("start_io_for_all_accounts", []),
        ("stop_io_for_all_accounts", []),
        ("select_account", [1]),
        ("get_chatlist_entries", [1, 2, None, None]),
        ("start_io_for_all_accounts", []),
    ]

    poll_env = dict(PARLA_TEST_SERVER="polls", G_DEBUG="fatal-warnings",
                    PARLA_TEST_POLL=str(Path(__file__).resolve().parents[1] / "data/digues-poll-1.0.0.xdc"))

    def poll_run():
        output = run("poll 10 --multi Lunch? | Pizza | Curry | Salad\nmessages 10\n"
                     "vote 43 1,3\nmessages 10\nunvote 43\nclosepoll 43 confirm\nquit\n", **poll_env)
        assert "[Poll #43 · anonymous · multiple] Lunch?" in output, output
        assert output.count("[x] 3. Salad  100%") == 2 and "[ ] 2. Curry  0%" in output, output
        assert "Final results · 0 votes" in output and "renamed.xdc" in output
        calls = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()[1:-1]]
        attach = next(c["params"] for c in calls if c["method"] == "send_msg")
        assert attach[:2] == [2, 10] and not Path(attach[2]["file"]).exists()
        updates = [json.loads(c["params"][2]) for c in calls if c["method"] == "send_webxdc_status_update"]
        assert [x["payload"]["t"] for x in updates] == ["create", "vote", "retract", "close"], updates
        vote = updates[1]["payload"]
        assert vote["ids"] == ["o1", "o3"] and vote["voter"].startswith("a:") and "name" not in vote
        assert updates[2]["payload"]["voter"] == vote["voter"] and updates[3]["payload"]["by"] == "self-id"
        return vote["voter"]

    assert poll_run() == poll_run()  # Anonymous identity survives process restarts.
    output = run("poll 10 --public --quiz=2 Addition? | Three | Four\nmessages 10\nvote 43 2\nquit\n", **poll_env)
    assert "[Quiz #43 · public]" in output and "Four  100% (correct) · self-id" in output, output

    rejected = subprocess.run([cli], env=dict(env, **poll_env), capture_output=True, timeout=15,
        encoding="utf-8", input="poll 10 Coffee? | Yes | No\nmessages 10\nvote 43 1,2\nvote 43 3\n"
        "vote 44 1\nclosepoll 43\nquit\n")
    assert rejected.returncode == 0 and "exactly one" in rejected.stderr and "out of range" in rejected.stderr
    assert "Not a downloaded Digues poll" in rejected.stderr and "confirm" in rejected.stderr
    assert log.read_text(encoding="utf-8").count('"send_webxdc_status_update"') == 1

    # EOF, a fresh store, environment path precedence, and repeat launches.
    run("")
    output = run("settings\nquit\n", DC_ACCOUNTS_PATH=str(root / "override"))
    assert str(root / "override") in output
    assert log.read_text(encoding="utf-8").splitlines()[0] == str(root / "override")
    assert "No profiles configured" in run("quit\n", PARLA_TEST_SERVER="empty")

    result = subprocess.run([cli], input="", encoding="utf-8", capture_output=True,
                            env=dict(env, PARLA_RPC_SERVER=str(root / "missing")), timeout=5)
    assert result.returncode != 0 and "RPC server not found" in result.stderr, result
    result = subprocess.run([cli], input="", encoding="utf-8", capture_output=True,
                            env=dict(env, PARLA_TEST_SERVER="locked"), timeout=5)
    assert result.returncode != 0 and "accounts.lock" in result.stderr, result

    # A disconnected core must wake the main loop even with stdin still open.
    with subprocess.Popen([cli], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, encoding="utf-8", env=env) as process:
        process.stdin.write("rpc test_disconnect\n")
        process.stdin.flush()
        assert process.wait(timeout=5) != 0
        assert "Disconnected" in process.stderr.read()

    # The POSIX TUI uses the same configured account and RPC facade. Exercise
    # contact selection and a bracketed multiline paste through a real PTY.
    if os.name == "posix":
        import fcntl
        import pty
        import select
        import struct
        import termios
        import time

        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 100, 0, 0))
        process = subprocess.Popen([cli], stdin=slave, stdout=slave,
                                   stderr=subprocess.PIPE,
                                   env=dict(env, TERM="xterm-256color", G_DEBUG="fatal-warnings"))

        def wait_text(needle):
            data = b""
            deadline = time.monotonic() + 5
            while needle not in data and time.monotonic() < deadline:
                if select.select([master], [], [], 0.1)[0]:
                    data += os.read(master, 65536)
            assert needle in data, data
            return data

        try:
            wait_text(b"Contacts (2)")
            os.write(master, b"\x07")
            wait_text(b"Shared chat")
            os.write(master, b"\x1b[<0;2;3M\x1b[<0;2;3m")  # Click the first contact.
            history = wait_text(b"waves hello")
            import re
            plain = re.sub(rb"\x1b\[[0-9;?]*[A-Za-z]", b"", history)
            assert b"--:-- <Alice> Shared history" in plain, plain
            assert b"--:-- * Alice waves hello" in plain, plain
            assert b"Shared chat" in plain, history
            os.write(master, b"\x1b[200~hello\nworld\x1b[201~")
            wait_text(b"world")
            assert '"method":"send_msg"' not in log.read_text(encoding="utf-8")
            os.write(master, b"\r")
            deadline = time.monotonic() + 5
            sent = []
            while time.monotonic() < deadline:
                requests = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()[1:] if line.startswith("{")]
                sent = [call for call in requests if call["method"] == "send_msg"]
                if sent:
                    break
                select.select([], [], [], 0.02)
            assert len(sent) == 1 and sent[0]["params"][0:2] == [2, 10], sent
            assert sent[0]["params"][2]["text"] == "hello\nworld", sent
            os.write(master, b"\x03")
            assert process.wait(timeout=5) == 0
            assert not process.stderr.read()
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
            os.close(master)
            os.close(slave)
