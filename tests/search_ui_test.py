#!/usr/bin/env python3
"""Display integration: GDK_BACKEND=broadway python3 tests/search_ui_test.py builddir/core-compat-test.

Uses isolated settings and an offline core with 2,000 messages per chat.
Pass --restore-account-chats to test chat restoration across profiles.
"""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


def fake_core(variable_heights=False):
    seen = set()
    saved = {}
    deleted = set()
    removed_chats = set()
    drafts = []
    batches = []
    hold = None
    held = None

    def message(i):
        text = f"Message {i}\nContext around the search result."
        if variable_heights:
            text = f"Message {i}" + "\nA line of message text for scrolling." * (45 if i % 9 == 0 else i % 5)
        return dict(kind="message", id=i, chatId=20 if i >= 20000 else 10,
                    savedMessageId=saved.get(i), originalMsgId=i - 20000 if i in saved.values() else None,
                    fromId=42, state=16 if i in seen else 13, viewType="Text",
                    text=text,
                    timestamp=1700000000 + i,
                    sender=dict(id=42, displayName="Sender"))

    for line in sys.stdin:
        request = json.loads(line)
        method, params = request["method"], request["params"]
        result = None
        failure = None
        if method == "get_next_event":
            continue
        if method == "get_system_info":
            result = {}
        elif method == "get_all_accounts":
            result = [{"id": 1}, {"id": 2}]
        elif method == "is_configured":
            result = True
        elif method == "get_chatlist_entries":
            chat_id = 20 if params[1] == 1 else 10
            result = [] if (params[0], chat_id) in removed_chats else [chat_id]
        elif method == "get_chatlist_items_by_entries":
            result = {str(i): dict(id=i, name=f"Chat {i}", chatType="Single", isArchived=i == 20)
                      for i in params[1] if (params[0], i) not in removed_chats}
        elif method == "get_full_chat_by_id":
            result = dict(id=params[1], name=f"Chat {params[1]}", chatType="Single", contactIds=[], canSend=True, isSelfTalk=bool(saved) and params[1] == 20)
        elif method in ("get_fresh_msgs", "list_transports", "get_pinned_messages"):
            result = []
        elif method == "get_connectivity":
            result = 1000
        elif method == "get_config":
            result = "Search profile" if params[1] == "displayname" else None
        elif method == "get_message_ids":
            start = 20000 if params[1] == 20 else 10
            result = [i for i in range(start, start + 2000) if i not in deleted]
        elif method == "get_messages":
            batches.append(params[1])
            result = {str(i): message(i) for i in params[1] if i not in deleted}
        elif method == "save_msgs":
            assert params[0] == 1
            for i in params[1]:
                assert i not in saved and i < 20000
                saved[i] = i + 20000
        elif method == "test_delete_original":
            deleted.add(params[0])
        elif method == "get_message":
            result = message(params[1]) if params[1] not in deleted else None
        elif method == "search_messages":
            query, chat = params[1:]
            result = [] if query == "empty" else [20, 50] if chat else [20020, 20]
            if query == "far":
                result = [800]
            if query == "same-chat":
                result = [1000, 1020]
            if query == "many":
                result = list(range(2009, 1009, -1))
            if query == "deleted":
                result = [25] if chat else [25, 20]
                deleted.add(25)
        elif method == "message_ids_to_search_results":
            result = {}
            for i in params[1]:
                if i in deleted:
                    failure = "Message not found"
                    break
                result[str(i)] = dict(id=i, chatId=20 if i >= 20000 else 10,
                    chatName="Archived chat" if i >= 20000 else "Chat 10",
                    authorName="Sender", message=f"Match <{i}> & context",
                    isChatArchived=i >= 20000, timestamp=1700000000 + i)
        elif method == "markseen_msgs":
            seen.update(params[1])
        elif method == "test_hold":
            hold = params[0] if params else "get_messages"
        elif method == "test_held":
            result = held is not None
        elif method == "test_release":
            assert held is not None
            print(json.dumps(held), flush=True)
            held = None
            hold = None
        elif method == "test_seen":
            result = params[0] in seen
        elif method == "test_batches":
            result = batches
        elif method == "test_remove_chat":
            removed_chats.add(tuple(params))
        elif method == "misc_set_draft":
            drafts.append(params[:3])
        elif method == "test_drafts":
            result = drafts
        elif method not in ("get_blob_dir", "get_draft", "select_account", "get_first_unread_message_of_chat",
                             "start_io_for_all_accounts", "batch_set_config", "marknoticed_chat"):
            raise AssertionError(f"Unexpected RPC: {method}")
        response = dict(jsonrpc="2.0", id=request["id"])
        if failure:
            response["error"] = dict(code=-32000, message=failure)
        else:
            response["result"] = result
        if method == hold:
            held = response
        else:
            print(json.dumps(response), flush=True)


def check_ui(binary, mode):
    with tempfile.TemporaryDirectory(prefix="parla-search-ui-") as folder:
        root = Path(folder)
        wrapper = root / "fake-core"
        wrapper.write_text("#!/bin/sh\nexec " + shlex.join(
            [sys.executable, str(Path(__file__).resolve()), "--fake-core"]) + "\n")
        wrapper.chmod(0o700)
        env = dict(os.environ, PARLA_RPC_SERVER=str(wrapper), GTK_A11Y="none", DC_ACCOUNTS_PATH="")
        for name in ("CONFIG", "DATA", "CACHE", "STATE"):
            env[f"XDG_{name}_HOME"] = str(root / name.lower())
        subprocess.run([str(Path(binary).resolve()), mode], env=env,
                       check=True, timeout=60)


if __name__ == "__main__":
    if sys.argv[1] in ("--fake-core", "--fake-scroll-core"):
        fake_core(sys.argv[1] == "--fake-scroll-core")
    elif len(sys.argv) == 4 and sys.argv[2] == "--saved-messages-core":
        with tempfile.TemporaryDirectory(prefix="parla-saved-") as folder:
            result = subprocess.run([*sys.argv[1:], folder], timeout=25, check=False)
            sys.exit(result.returncode)
    elif "--saved-messages-ui" in sys.argv[2:]:
        check_ui(sys.argv[1], "--saved-messages-ui")
    else:
        mode = "--restore-account-chats-ui" if "--restore-account-chats" in sys.argv[2:] else "--search-ui"
        check_ui(sys.argv[1], mode)
