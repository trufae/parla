#!/usr/bin/env python3
"""GTK lifetime regression and optional Heaptrack workload (requires a display).

    python3 tests/chat_lifetime_test.py builddir/core-compat-test
    python3 tests/chat_lifetime_test.py builddir/core-compat-test \
        --switching --refreshes 60 --heaptrack /tmp/parla-chat-switches

Uses synthetic account data in temporary XDG directories.
"""

import argparse
import json
import os
from pathlib import Path
import shlex
import struct
import subprocess
import sys
import tempfile
import time
import zlib


def fake_core():
    revision = 0
    direct_chat = None
    key_format = "legacy"
    call_ringing = True
    event_request = None
    outbox = "idle"
    checks = 0
    for line in sys.stdin:
        request = json.loads(line)
        method, params = request["method"], request["params"]
        result = None
        if method == "get_next_event":
            event_request = request["id"]
            continue
        if method == "get_system_info":
            result = {}
        elif method == "get_all_accounts":
            result = [{"id": 1}]
        elif method == "is_configured":
            result = True
        elif method == "get_chatlist_entries":
            result = [] if params[1] == 1 else list(range(10, 23 if direct_chat else 22))
        elif method == "get_chatlist_items_by_entries":
            revision += 1
            result = {str(i): dict(id=i, name="Sender" if i == direct_chat else f"Chat {i}",
                                  chatType="Group" if i == 10 else "Single",
                                  summaryText2=f"Message {revision}",
                                  avatarPath=os.environ["PARLA_TEST_AVATAR"])
                      for i in params[1]}
            # Core 2.71 omits isEncrypted. Keep a legacy negative case too.
            for i in params[1]:
                if i != direct_chat:
                    result[str(i)]["isEncrypted"] = False
        elif method == "get_chat_media":
            assert params[:2] == [1, direct_chat], params
            result = []
        elif method == "ice_servers":
            # Stop outgoing calls before opening the microphone or camera.
            print(json.dumps(dict(jsonrpc="2.0", id=request["id"],
                                  error=dict(code=-32000, message="Offline test"))), flush=True)
            continue
        elif method in ("get_fresh_msgs", "list_transports", "get_pinned_messages"):
            result = []
        elif method == "test_key_format":
            key_format, = params
        elif method == "get_full_chat_by_id":
            result = dict(id=params[1], name=f"Chat {params[1]}", chatType="Group", contactIds=[])
            if params == [2, 23]:
                result.update(name="Background caller", chatType="Single", contactIds=[52], canSend=True)
            elif params[1] == direct_chat:
                result.update(name="Sender", chatType="Single", contactIds=[42])
                if key_format != "2.71":
                    result["isEncrypted"] = True
        elif method == "get_contact":
            assert params == [1, 42], params
            result = dict(displayName="Sender", address="sender@example.org",
                          profileImage=os.environ["PARLA_TEST_AVATAR"])
            if key_format != "2.71":
                result["e2eeAvail"] = key_format != "unavailable"
        elif method == "get_contact_encryption_info":
            assert params == [1, 42] and key_format != "unavailable", params
            me, sender = ("Me", "Sender") if key_format == "2.71" else (
                "Me (me@example.org)", "Sender (sender@example.org)")
            result = (f"Messages are end-to-end encrypted.\nFingerprints:\n\n{me}:\n"
                      "2E6F A2CB 23B5 32D7 2863\n4B58 64B0 8F61 A9ED 9443\n\n"
                      f"{sender}:\n"
                      "CCCB 5AA9 F6E1 141C 9431\n65F1 DB18 B18C BCF7 0487\n\nRelays:\nsender@example.org")
        elif method == "get_chat_id_by_contact_id":
            assert params == [1, 42], params
            result = direct_chat
        elif method == "create_chat_by_contact_id":
            assert params == [1, 42] and direct_chat is None, params
            result = direct_chat = 22
        elif method == "get_message_ids":
            result = list(range(params[1] * 100, params[1] * 100 + 30))
        elif method == "get_messages":
            result = {}
            for i in params[1]:
                message = dict(id=i, chatId=i // 100, text=f"Message {i}",
                               timestamp=1700000000 + i, state=16, viewType="Text",
                               sender=dict(id=42, displayName="Sender",
                                           profileImage=os.environ["PARLA_TEST_AVATAR"]))
                if message["chatId"] != direct_chat:
                    message.update(viewType="Image", file=os.environ["PARLA_TEST_AVATAR"],
                                   fileMime="image/png")
                elif i in (2228, 2229):
                    message.update(viewType="Call", timestamp=int(time.time()),
                                   text="Incoming audio call" if i == 2229 else "Missed call")
                result[str(i)] = message
        elif method == "call_info":
            assert params[0] == 1 and params[1] in (2228, 2229), params
            ringing = params[1] == 2229 and call_ringing
            result = dict(state=dict(kind="Alerting" if ringing else "Missed"),
                          hasVideo=False, sdpOffer="test-offer")
        elif method == "test_expire_call":
            call_ringing = False
        elif method in ("test_background_call", "test_background_call_answered"):
            assert event_request is not None
            event = dict(chat_id=23, msg_id=2329)
            if method == "test_background_call":
                event.update(kind="IncomingCall", has_video=False)
            else:
                event.update(kind="IncomingCallAccepted", from_this_device=False)
            print(json.dumps(dict(jsonrpc="2.0", id=event_request,
                                  result=dict(contextId=2, event=event))), flush=True)
            event_request = None
        elif method == "maybe_network":
            assert params == []
        elif method == "test_outbox":
            outbox, = params
        elif method == "test_checks":
            result = checks
        elif method == "is_sending_finished":
            assert params == [], "must include inactive profiles"
            checks += 1
            if outbox == "timeout":
                continue
            if outbox == "legacy":
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"],
                                  "error": {"code": -32601, "message": "Method not found"}}), flush=True)
                continue
            if outbox == "error":
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"],
                                  "error": {"code": -32000, "message": "offline"}}), flush=True)
                continue
            result = outbox == "idle"
        elif method == "get_connectivity":
            result = 1000
        elif method == "get_config":
            if params[1] == "displayname":
                result = "Secondary profile" if params[0] == 2 else "Lifetime profile"
        elif method not in ("get_blob_dir", "select_account", "start_io_for_all_accounts", "batch_set_config",
                             "get_draft", "misc_set_draft", "marknoticed_chat", "markseen_msgs",
                             "get_first_unread_message_of_chat"):
            raise AssertionError(f"Unexpected RPC: {method}")
        print(json.dumps(dict(jsonrpc="2.0", id=request["id"], result=result)), flush=True)


def check_ui(args):
    with tempfile.TemporaryDirectory(prefix="parla-chat-lifetime-") as folder:
        root = Path(folder)
        wrapper = root / "fake-core"
        wrapper.write_text("#!/bin/sh\nexec " + shlex.join(
            [sys.executable, str(Path(__file__).resolve()), "--fake-core"]) + "\n")
        wrapper.chmod(0o700)
        # A synthetic avatar makes retained pixel memory obvious in profiles.
        def chunk(kind, data):
            return (struct.pack(">I", len(data)) + kind + data
                    + struct.pack(">I", zlib.crc32(kind + data)))

        avatar = root / "avatar.png"
        avatar.write_bytes(b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">2I5B", 256, 256, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress((b"\0" + bytes((40, 90, 160)) * 256) * 256))
            + chunk(b"IEND", b""))
        env = dict(os.environ, PARLA_RPC_SERVER=str(wrapper), GTK_A11Y="none",
                   PARLA_TEST_AVATAR=str(avatar))
        for name in ("CONFIG", "DATA", "CACHE", "STATE"):
            env[f"XDG_{name}_HOME"] = str(root / name.lower())
        mode = "--chat-switch-lifetime-ui" if args.switching else "--chat-lifetime-ui"
        if args.navigation:
            mode = "--chat-navigation-window-ui"
            env["GTK_A11Y"] = "test"
        command = [str(Path(args.binary).resolve()), mode, str(args.refreshes)]
        if args.quit:
            command = [str(Path(args.binary).resolve()), "--quit-ui", args.quit]
        if args.heaptrack:
            command = ["heaptrack", "--record-only", "-o", args.heaptrack] + command
        subprocess.run(command, env=env, check=True, timeout=180)


if __name__ == "__main__":
    if sys.argv[1:] == ["--fake-core"]:
        fake_core()
    else:
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("binary")
        parser.add_argument("--refreshes", type=int, default=10,
                            help="number of sidebar refreshes or chat switches")
        parser.add_argument("--heaptrack", metavar="OUTPUT")
        parser.add_argument("--switching", action="store_true")
        parser.add_argument("--quit", choices=("pending", "drain", "idle", "error", "timeout", "legacy"))
        parser.add_argument("--navigation", action="store_true",
                            help="check narrow-window chat navigation and desktop restoration")
        check_ui(parser.parse_args())
