#!/usr/bin/env python3
"""Native retry failure test with an isolated, offline core account.

Run: python3 tests/core_retry_test.py /path/to/deltachat-rpc-server
Sends and retries run without a transport. Network I/O is never started.
"""

from pathlib import Path
import sys
import tempfile

from core_unread_test import Core


def expect_no_transport(core, method, *params):
    try:
        core.call(method, *params)
    except AssertionError as error:
        assert "No self addr configured" in str(error), error
    else:
        raise AssertionError(f"{method} unexpectedly succeeded without a transport")


def add_offline_sender(core, account):
    # Recent cores need a self address to load an outgoing message. Only
    # supply it after all expected send failures, using Core's offline test API.
    try:
        core.call("add_pseudo_transport", account, "sender@example.invalid")
    except AssertionError as error:
        # Core before 2.64 can read messages without this method.
        response = error.args[0]
        if not isinstance(response, dict) or response.get("error", {}).get("code") != -32601:
            raise


def check_retry(binary):
    with tempfile.TemporaryDirectory(prefix="parla-native-retry-") as folder:
        attachment = Path(folder) / "attachment.txt"
        attachment.write_text("Original attachment contents")
        core = Core(binary, Path(folder) / "accounts")
        try:
            account = core.call("add_account")
            chat = core.call("create_group_chat", account, "Retry", False)
            # New groups already contain status messages.
            initial = core.call("get_message_ids", account, chat, False, False)
            payloads = [dict(text="Original text"),
                        dict(text="Original caption", file=str(attachment))]
            ids = []
            for data in payloads:
                expect_no_transport(core, "send_msg", account, chat, data)
                item = core.call("get_chatlist_items_by_entries", account, [chat])[str(chat)]
                assert item["summaryStatus"] == 24
                ids.append(item["lastMessageId"])
            assert core.call("get_message_ids", account, chat, False, False) == initial + ids
            original = [core.call("get_message_info_object", account, i) for i in ids]
            # Retrying must use core's stored blob, not the file selected earlier.
            stored = set(Path(core.call("get_blob_dir", account)).iterdir())
            attachment.unlink()
            for i in ids:
                expect_no_transport(core, "resend_messages", account, [i])
            add_offline_sender(core, account)
            for i, data, info in zip(ids, payloads, original):
                updated = core.call("get_message", account, i)
                assert updated["id"] == i and updated["chatId"] == chat
                assert updated["text"] == data["text"] and updated["state"] == 24
                assert info["error"] and updated["error"] == info["error"]
                assert core.call("get_message_info_object", account, i)["rfc724Mid"] == info["rfc724Mid"]
                if "file" in data:
                    assert Path(updated["file"]) in stored
                    assert Path(updated["file"]).read_text() == "Original attachment contents"
                else:
                    assert not updated.get("file")
            assert core.call("get_message_ids", account, chat, False, False) == initial + ids
        finally:
            core.close()
    print("Native retry of text/attachments, original IDs/blobs, persistent failure reason: PASS")


if __name__ == "__main__":
    check_retry(str(Path(sys.argv[1]).resolve()))
