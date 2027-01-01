#!/usr/bin/env python3
"""Exercise TUI commands and persisted settings through real PTY/RPC IO."""
import codecs
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unicodedata
import zipfile

cli, backend = (str(Path(arg).resolve()) for arg in sys.argv[1:])


class Terminal:
    def __init__(self, env, width=120, height=42):
        self.master, self.slave = pty.openpty()
        self.width, self.height = width, height
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ,
                    struct.pack("HHHH", self.height, self.width, 0, 0))
        self.process = subprocess.Popen([cli], stdin=self.slave, stdout=self.slave,
                                        stderr=subprocess.PIPE, env=env)
        self.decoder = codecs.getincrementaldecoder("utf-8")()
        self.pending = ""
        self.raw = b""
        self.x = self.y = 0
        self.cells = [[" "] * self.width for _ in range(self.height)]

    @property
    def lines(self):
        return ["".join(row) for row in self.cells]

    @property
    def screen(self):
        return "\n".join(self.lines)

    def pump(self, delay=0.1):
        if not select.select([self.master], [], [], delay)[0]:
            return False
        data = os.read(self.master, 65536)
        self.raw += data
        self.pending += self.decoder.decode(data)
        while self.pending:
            if self.pending.startswith("\x1b]8;;"):
                end = self.pending.find("\x1b\\", 5)
                if end < 0: break
                self.pending = self.pending[end + 2:]
                continue
            if self.pending.startswith("\x1b"):
                match = re.match(r"\x1b\[([0-9;?<>]*)([A-Za-z~])", self.pending)
                if not match:
                    break
                args, command = match.groups()
                self.pending = self.pending[match.end():]
                if command in "Hf":
                    coords = [int(n or 1) for n in args.split(";")]
                    self.y, self.x = coords[0] - 1, (coords[1] if len(coords) > 1 else 1) - 1
                elif command == "J" and args == "2":
                    self.cells = [[" "] * self.width for _ in range(self.height)]
                continue
            char, self.pending = self.pending[0], self.pending[1:]
            if char == "\r":
                self.x = 0
            elif char == "\n":
                self.y += 1
            elif char >= " ":
                width = 2 if unicodedata.east_asian_width(char) in "WF" else 1
                if self.x >= self.width:
                    self.x = 0
                    self.y += 1
                if 0 <= self.y < self.height:
                    self.cells[self.y][self.x] = char
                    if width == 2 and self.x + 1 < self.width:
                        self.cells[self.y][self.x + 1] = ""
                self.x += width
        return True

    def until(self, text):
        deadline = time.monotonic() + 5
        while text not in self.screen and time.monotonic() < deadline:
            self.pump()
        assert text in self.screen, (text, self.screen)

    def until_raw(self, sequence):
        deadline = time.monotonic() + 5
        while sequence not in self.raw and time.monotonic() < deadline:
            self.pump()
        assert sequence in self.raw, (sequence, self.screen)

    def send(self, data):
        os.write(self.master, data.encode() if isinstance(data, str) else data)
        while self.pump(0.18):
            pass

    def command(self, text):
        self.send("\x15" + text + "\r")

    def close(self):
        try:
            if self.process.poll() is None:
                self.send("\x03")
            status = self.process.wait(timeout=5)
            errors = self.process.stderr.read()
            assert status == 0 and errors == b"", (status, errors)
        finally:
            if self.process.poll() is None:
                self.process.kill()
                self.process.wait()
            os.close(self.master)
            os.close(self.slave)


with tempfile.TemporaryDirectory(prefix="parla-commands-") as folder:
    log = Path(folder) / "rpc.log"
    env = dict(os.environ, TERM="xterm-256color", TZ="UTC", LC_TIME="C", G_DEBUG="fatal-warnings",
               XDG_CONFIG_HOME=folder, XDG_DATA_HOME=folder + "/data",
               XDG_CACHE_HOME=folder + "/cache", PARLA_CHECK_UPDATES="0",
               PARLA_RPC_SERVER=backend, PARLA_TEST_SERVER="terminal",
               PARLA_TEST_LOG=str(log),
               PARLA_TEST_QR_SVG=str(Path(__file__).parent / "fixtures/terminal-qr.svg"))
    env.pop("DC_ACCOUNTS_PATH", None)
    env.pop("LC_ALL", None)
    attachment = Path(folder) / "test image.png"
    attachment.write_bytes(b"\x89PNG\r\n\x1a\n")
    markdown = Path(folder) / "test notes.md"
    markdown.write_text("# Notes\n")
    archive = Path(folder) / "test archive.zip"
    with zipfile.ZipFile(archive, "w") as zipped:
        zipped.write(markdown, arcname=markdown.name)
    env["PARLA_TEST_ATTACHMENT"] = str(attachment)
    profile_name = Path(folder) / "profile-name"
    profile_name.write_text("Ada Lovelace")
    env["PARLA_TEST_NAME_FILE"] = str(profile_name)

    def requests(method):
        return [call for line in log.read_text().splitlines() if line.startswith("{")
                if (call := json.loads(line))["method"] == method]

    chat_prompt = "#Profile 1 chat›"
    other_chat_prompt = "#Profile 2 chat›"
    terminal = Terminal(env)
    try:
        terminal.until("Contacts (2)")
        terminal.until("2 unread messages in 1 conversation.")
        assert "Welcome to Parla" in terminal.screen
        assert "Type /help to see all commands" in terminal.screen
        assert "#Profile 1 chat · 2 unread · /join 10" in terminal.screen
        assert "Your conversations are up to date." in terminal.screen
        assert "Parla commands" not in terminal.screen
        terminal.send("\x1b2")
        terminal.until("Profile 1 chat")
        assert "[focus]" not in terminal.screen
        assert "22:13" in terminal.lines[2] and "Latest message preview" in terminal.lines[2]
        terminal.send("/close")
        terminal.until("Enter closes this tab")
        terminal.send("\r")
        assert "Contacts" not in terminal.lines[0]
        terminal.command("/refresh")
        assert "Contacts" not in terminal.lines[0]
        terminal.command("/contacts")
        assert "2:Contacts (2)" in terminal.lines[0]
        assert "[input inactive]" in terminal.lines[-1]
        terminal.send("/does not match")
        terminal.until("No matching conversations")
        terminal.send("\x1b")
        terminal.until("Latest message preview")
        terminal.send("/PrOf\r")
        terminal.until("My own text")
        terminal.until("[🫣]")
        terminal.until("[🫣x2 👍]")
        date_rows = [line for line in terminal.lines if line.startswith("─")]
        assert len(date_rows) == 2, date_rows
        assert re.fullmatch(r"─+ 13 November 2023 ─+", date_rows[0])
        assert re.fullmatch(r"─+ 14 November 2023 ─+", date_rows[1])
        assert "Earlier own text" in terminal.lines[terminal.lines.index(date_rows[0]) + 1]
        assert "My own text" in terminal.lines[terminal.lines.index(date_rows[1]) + 1]
        assert "--:-- <Ada Lovelace> My own text" in terminal.screen
        assert "[pending]" not in terminal.screen
        assert any(line.startswith("       second line") for line in terminal.lines)
        assert requests("markseen_msgs")[-1]["params"] == [1, [42]]
        assert requests("marknoticed_chat")[-1]["params"] == [1, 10]
        assert "0 unread" in terminal.lines[-2]
        # A bare /query closes the current chat tab instead of opening the picker.
        terminal.command("/query 10")
        terminal.until("3:#Profile 1 chat")
        terminal.command("/query")
        assert "#Profile 1 chat" not in terminal.lines[0]
        assert "My own text" not in terminal.screen
        terminal.send("\x07")  # Closing the chat returns to the Contacts list.
        terminal.command("/query 10")
        terminal.until("My own text")

        terminal.command("/refresh")
        terminal.until("22:13 <Ada Lovelace> My own text")
        assert [line for line in terminal.lines if line.startswith("─")] == date_rows
        terminal.command("/version")
        assert "Parla 0." not in "\n".join(terminal.lines[1:-2])
        assert "1:Parla (1)" in terminal.lines[0]
        terminal.send("\x1b1")
        terminal.until("Parla 0.")
        terminal.send("\x10\x1b[A")  # Ctrl-P wraps to the chat. Up recalls history.
        terminal.until("My own text")
        assert terminal.lines[-1].startswith(f"{chat_prompt} /version")  # Shared recall.
        terminal.send("\x0e")
        terminal.until("Parla 0.")
        terminal.send("\x10")
        assert terminal.lines[-1].startswith(f"{chat_prompt} /version")  # Switching preserves the draft.
        terminal.send("\x15hello world\x17")
        assert terminal.lines[-1].rstrip() == f"{chat_prompt} hello"
        assert "3:#Profile 1 chat" in terminal.lines[0]
        terminal.send("\x15/vers\t")
        assert terminal.lines[-1].startswith(f"{chat_prompt} /version ")
        terminal.send("\x15hello @al\t")
        assert terminal.lines[-1].startswith(f"{chat_prompt} hello @Alice ")
        terminal.send("\x15@\t")
        assert "@Alice" in terminal.screen and "@Ada Lovelace" in terminal.screen
        terminal.send("\t")
        assert terminal.lines[-1].startswith(f"{chat_prompt} @Ada Lovelace ")

        assert (b"\x1b]8;;" + attachment.as_uri().encode() + b"\x1b\\") in terminal.raw
        stored_attachment = attachment.with_suffix(".stored")
        attachment.rename(stored_attachment)
        terminal.command("/refresh")
        terminal.until("(not downloaded)")
        stored_attachment.rename(attachment)
        restored_output = len(terminal.raw)
        terminal.command("/refresh")
        terminal.until("[Image]")
        assert "(not downloaded)" not in terminal.screen
        assert (b"\x1b]8;;" + attachment.as_uri().encode() + b"\x1b\\") in terminal.raw[restored_output:]
        assert str(attachment) not in terminal.screen

        # Terminal drops arrive as paths, sometimes shell-escaped or bracketed.
        dropped_path = str(attachment).replace(" ", "\\ ")
        sent = len(requests("send_msg"))
        terminal.send(dropped_path)
        assert terminal.lines[-1].strip() == f"{chat_prompt} [Image]", terminal.lines[-1]
        assert len(requests("send_msg")) == sent
        terminal.send("\r")
        image = requests("send_msg")[-1]["params"]
        assert len(requests("send_msg")) == sent + 1 and image[:2] == [1, 10]
        assert image[2]["text"] is None and image[2]["file"] == str(attachment)
        assert image[2]["filename"] == "test image.png"
        assert image[2]["viewtype"] == "Image"
        assert terminal.lines[-1].strip() == chat_prompt

        terminal.send("A caption")
        escaped_archive = str(archive).replace(" ", "\\ ")
        terminal.send(f"\x1b[200~{markdown.as_uri()} {dropped_path} {escaped_archive}\x1b[201~")
        assert terminal.lines[-1].strip() == f"{chat_prompt} [File] ×3 A caption"
        terminal.send("\x1b1")
        assert "[File]" not in terminal.lines[-1]
        terminal.send("\x1b3")
        assert terminal.lines[-1].strip() == f"{chat_prompt} [File] ×3 A caption"
        sent = len(requests("send_msg"))
        stored_archive = archive.with_suffix(".stored")
        archive.rename(stored_archive)
        terminal.send("\r")
        assert len(requests("send_msg")) == sent
        assert terminal.lines[-1].strip() == f"{chat_prompt} [File] ×3 A caption"
        stored_archive.rename(archive)
        terminal.send("\r")
        files = [request["params"][2] for request in requests("send_msg")[sent:]]
        expected = [markdown, attachment, archive]
        assert [file["file"] for file in files] == [str(path) for path in expected]
        assert [file["filename"] for file in files] == [path.name for path in expected]
        assert [file["text"] for file in files] == ["A caption", None, None]

        terminal.send(f"\x1b[200~{markdown}\r\n{archive}\x1b[201~")
        assert terminal.lines[-1].strip() == f"{chat_prompt} [File] ×2"
        terminal.send("\x1b")
        assert terminal.lines[-1].strip() == chat_prompt

        row = next(i for i, line in enumerate(terminal.lines) if "Account 1 history" in line)
        terminal.send(f"\x15\x1b[<0;20;{row + 1}M")
        assert "Selected #42" in terminal.lines[-2]
        terminal.command("/reply clicked reply")
        assert requests("send_msg")[-1]["params"][2]["quotedMessageId"] == 42
        terminal.command("/reply latest incoming")
        assert requests("send_msg")[-1]["params"][2]["quotedMessageId"] == 42
        terminal.command("/reply @Me own reply")
        assert requests("send_msg")[-1]["params"][2]["quotedMessageId"] == 44
        terminal.command("/reply @Ada Lovelace profile name reply")
        assert requests("send_msg")[-1]["params"][2]["quotedMessageId"] == 44
        assert requests("send_msg")[-1]["params"][2]["text"] == "profile name reply"
        terminal.command("/reply @Alice named reply")
        assert requests("send_msg")[-1]["params"][2]["quotedMessageId"] == 42
        terminal.command("/reply")
        assert "Selecting #44" in terminal.lines[-2]
        terminal.send("k\r")
        assert terminal.lines[-1].startswith(f"{chat_prompt} /reply ")
        terminal.send("selected reply\r")
        assert requests("send_msg")[-1]["params"][2]["quotedMessageId"] == 42
        terminal.command("/select")
        terminal.send("K\r")
        assert terminal.lines[-1].rstrip() == chat_prompt
        terminal.until("Selected #42 (2 messages)")
        terminal.command("/reply range reply")
        assert requests("send_msg")[-1]["params"][2]["quotedMessageId"] == 42
        assert "Selected #42 (2 messages)" in terminal.lines[-2]
        terminal.send("\x1b")
        assert "Selected #" not in terminal.lines[-2]
        terminal.command("/react #44 👍")
        assert requests("send_reaction")[-1]["params"] == [1, 44, ["❤", "👍"]]
        terminal.command("/react #44 😃")
        assert requests("send_reaction")[-1]["params"] == [1, 44, ["❤", "👍", "😃"]]
        terminal.command("/unreact #44 👍")
        assert requests("send_reaction")[-1]["params"] == [1, 44, ["❤", "😃"]]
        terminal.command("/unreact #44")
        assert requests("send_reaction")[-1]["params"] == [1, 44, []]
        sent = len(requests("send_msg"))
        terminal.command("/reply #999 unavailable")
        assert len(requests("send_msg")) == sent
        terminal.send("\x15")

        terminal.send("First line\x1b[13;2usecond line")
        assert terminal.lines[-2].rstrip() == f"{chat_prompt} First line"
        assert terminal.lines[-1].strip() == "second line"
        assert len(requests("send_msg")) == sent
        terminal.send("\r")
        assert requests("send_msg")[-1]["params"][2]["text"] == "First line\nsecond line"

        terminal.command("/me waves **hello**")
        assert requests("send_msg")[-1]["params"][2]["text"] == "/me waves **hello**"

        # A paste visibly loses the share token before Enter. Typed commands
        # also clean their message bodies, while account links stay intact.
        reel = "https://www.instagram.com/reel/Example-88-/"
        tracked = reel + "?gwpx=c2hhcmU"
        terminal.send("/set notr\t")
        assert terminal.lines[-1].strip() == f"{chat_prompt} /set notracklinks"
        terminal.send("on\r")
        terminal.send(f"See \x1b[200~{tracked}\x1b[201~")
        assert terminal.lines[-1].rstrip() == f"{chat_prompt} See {reel}"
        terminal.send("\r")
        assert requests("send_msg")[-1]["params"][2]["text"] == f"See {reel}"
        terminal.command(f"/msg 10 {tracked}&img_index=2#comments")
        assert requests("send_msg")[-1]["params"][2]["text"] == reel + "?img_index=2#comments"
        terminal.command(f"/reply #42 {tracked}")
        assert requests("send_msg")[-1]["params"][2]["text"] == reel
        terminal.send(f"/account accept \x1b[200~{tracked}\x1b[201~")
        assert terminal.lines[-1].rstrip() == f"{chat_prompt} /account accept {tracked}"
        terminal.command("/set notracklinks=off")
        terminal.send(f"\x1b[200~{tracked}\x1b[201~")
        assert terminal.lines[-1].rstrip() == f"{chat_prompt} {tracked}"
        terminal.send("\r")
        assert requests("send_msg")[-1]["params"][2]["text"] == tracked

        # Pick an editable message, then update it with literal slashes/newlines.
        sent = len(requests("send_msg"))
        terminal.send("/ed\t")
        assert terminal.lines[-1].startswith(f"{chat_prompt} /edit ")
        terminal.send("\r")
        terminal.until("Selecting #44")
        assert terminal.lines[-1].startswith("edit› j/k move")
        assert len(requests("send_edit_request")) == 0
        terminal.send("\r")
        terminal.until("Editing #44")
        assert terminal.lines[-1].rstrip() == "edit› My own text"
        terminal.send("\x15/quit\x0asecond line\r")
        assert requests("send_edit_request")[-1]["params"] == [1, 44, "/quit\nsecond line"]
        assert len(requests("send_msg")) == sent
        assert "Editing #" not in terminal.lines[-2]
        terminal.until("<Ada Lovelace> /quit")

        # Clicking an older own message edits that target, even after tab switches.
        row = next(i for i, line in enumerate(terminal.lines) if "Earlier own text" in line)
        terminal.send(f"\x1b[<0;20;{row + 1}M")
        terminal.send("/edit\r\r")
        assert terminal.lines[-1].rstrip() == "edit› Earlier own text"
        terminal.send(" revised\x1b1")
        terminal.command("/account 2")
        terminal.command("/query 10")
        assert "Editing #" not in terminal.lines[-2]
        terminal.command("/account 1")
        terminal.send("\x1b3")
        terminal.until("Editing #41")
        assert terminal.lines[-1].rstrip() == "edit› Earlier own text revised"
        terminal.send("\r")
        assert requests("send_edit_request")[-1]["params"] == [1, 41, "Earlier own text revised"]
        terminal.until("<Ada Lovelace> Earlier own text revised")

        # Failed updates retain edit mode and the draft for a corrected retry.
        terminal.send("/edit\r\r")
        terminal.send("\x15Rejected edit\r")
        assert "Editing #44" in terminal.lines[-2]
        assert terminal.lines[-1].rstrip() == "edit› Rejected edit"
        terminal.send("\x15Retried edit\r")
        assert requests("send_edit_request")[-1]["params"] == [1, 44, "Retried edit"]
        terminal.until("<Ada Lovelace> Retried edit")

        edits = len(requests("send_edit_request"))
        terminal.command("/edit")
        terminal.send("\x1b")
        assert terminal.lines[-1].rstrip() == chat_prompt
        terminal.send("/edit\r\r")
        terminal.send(" abandoned\x1b")
        assert "Editing #" not in terminal.lines[-2]
        assert terminal.lines[-1].rstrip() == chat_prompt
        assert len(requests("send_edit_request")) == edits

        # An incoming selection is rejected instead of silently editing our last message.
        row = next(i for i, line in enumerate(terminal.lines) if "Account 1 history" in line)
        terminal.send(f"\x1b[<0;20;{row + 1}M")
        terminal.send("/edit\r\r")
        assert "Editing #" not in terminal.lines[-2]
        terminal.send("\x1b1")
        terminal.until("Selected message cannot be edited")
        terminal.send("\x1b3\x15\x1b")
        assert len(requests("send_edit_request")) == edits
        assert len(requests("send_msg")) == sent

        terminal.send("\x1b2")
        assert "2:Contacts" in terminal.lines[0]
        assert "[focus]" not in terminal.lines[1]
        terminal.send("gap")
        assert "Pinned" in terminal.screen
        assert requests("set_chat_visibility")[-1]["params"] == [1, 10, "Pinned"]
        terminal.send("p")
        assert requests("set_chat_visibility")[-1]["params"] == [1, 10, "Normal"]
        terminal.send("\r")
        terminal.until("Account 1 history")
        terminal.command("/set chat_info=on")
        terminal.until("Disappearing messages")
        assert "Members (2)" in terminal.screen and "Alice" in terminal.screen
        terminal.command("/theme ocean")
        terminal.command("/color status=#123456:#abcdef")
        terminal.until_raw(b"38;2;18;52;86;48;2;171;205;239")

        first_row = next(i for i, line in enumerate(terminal.lines, 1) if "Account 1 history" in line)
        last_row = next(i for i, line in enumerate(terminal.lines, 1) if "Retried edit" in line)
        terminal.send(f"\x1b[<0;20;{last_row}M\x1b[<32;20;{first_row}M\x1b[<0;20;{first_row}m")
        terminal.until("Selected #42 (2 messages)")
        terminal.command("/copy")
        terminal.until("Selecting #42 (2 messages)")
        assert terminal.lines[-1].startswith("copy› j/k move")
        terminal.send("\r")
        assert terminal.lines[-1].strip() == chat_prompt
        forwards = len(requests("forward_messages"))
        terminal.command("/forward #Profile 1 chat")
        assert [request["params"] for request in requests("forward_messages")[forwards:]] == [[1, [42, 44], 10]]
        terminal.send("\x1b")
        terminal.command("/paste")
        assert [request["params"] for request in requests("forward_messages")[forwards + 1:]] == [[1, [42, 44], 10]]

        terminal.command("/account 2")
        terminal.until("Account 2 user2@example.org")
        terminal.send("\x1b[A")
        assert terminal.lines[-1].startswith(f"{other_chat_prompt} /account 2")
        terminal.command("/query 10")
        terminal.until("Account 2 history")
        terminal.until("<me> My own text")
        assert "Account 1 history" not in terminal.screen
        sent = len(requests("send_msg"))
        cross = len(requests("forward_messages_to_account"))
        attachment.rename(stored_attachment)
        terminal.command("/paste")
        assert len(requests("forward_messages_to_account")) == cross
        assert len(requests("send_msg")) == sent, "pasted part of a range with a missing attachment"
        terminal.send("\x1b1")
        terminal.until("Download the attachment for #44")
        stored_attachment.rename(attachment)
        terminal.send("\x1b3")
        terminal.command("/paste")
        assert len(requests("send_msg")) == sent, "pasting must preserve forward metadata"
        assert [r["params"] for r in requests("forward_messages_to_account")[cross:]] == [[1, [42, 44], 2, 10]]

        # After an ambiguous RPC failure, neither Enter nor /paste should
        # replay the potentially committed prefix without a new selection.
        fail_forward = Path(str(log) + ".fail-forward")
        fail_forward.touch()
        terminal.command("/paste")
        fail_forward.unlink()
        assert terminal.lines[-1].strip() == other_chat_prompt
        terminal.send("\x1b1")
        terminal.until("avoid duplicates")
        terminal.send("\x1b3")
        terminal.command("/paste")
        assert len(requests("forward_messages_to_account")) == cross + 2
        terminal.send("\x15")

        terminal.command("/forward")
        assert "Selecting #44" in terminal.lines[-2]
        assert terminal.lines[-1].startswith("forward› j/k move")
        terminal.send("K\r")
        assert terminal.lines[-1].startswith(f"{other_chat_prompt} /forward ")
        sent = len(requests("send_msg"))
        terminal.send("1:#Profile 1 chat\r")
        assert len(requests("send_msg")) == sent
        assert [r["params"] for r in requests("forward_messages_to_account")[cross + 2:]] == [[2, [42, 44], 1, 10]]
        assert "Account 2 user2@example.org" in terminal.lines[-2]
        terminal.send("\x1b")
        terminal.command("/msg 10 from account two")
        assert requests("send_msg")[-1]["params"][0:2] == [2, 10]
        terminal.send("/edit\r\r")
        assert terminal.lines[-1].rstrip() == "edit› My own text"
        terminal.send("\x15Account two edit\r")
        assert requests("send_edit_request")[-1]["params"] == [2, 44, "Account two edit"]
        terminal.command("/account 1")
        terminal.until("Account 1 history")
        profile_name.write_text("Ada Byron")
        terminal.command("/refresh")
        terminal.until("<Ada Byron> Retried edit")
        terminal.command("/name")
        terminal.send("\x1b1")
        terminal.until("Profile name = Ada Byron")
        terminal.send("\x1b3")
        terminal.command("/name Grace Hopper")
        assert requests("batch_set_config")[-1]["params"] == [1, {"displayname": "Grace Hopper"}]
        terminal.until("<Grace Hopper> Retried edit")
        terminal.command('/name ""')
        assert requests("batch_set_config")[-1]["params"] == [1, {"displayname": ""}]
        assert profile_name.read_text() == ""
        terminal.until("<me> Retried edit")
        terminal.command("/query Alice")
        assert requests("get_chat_id_by_contact_id")[-1]["params"] == [1, 2]
        terminal.command("/query @Alice")
        assert requests("get_chat_id_by_contact_id")[-1]["params"] == [1, 2]
        terminal.command("/query alice@example.org")
        assert requests("lookup_contact_id_by_addr")[-1]["params"] == [1, "alice@example.org"]
        assert not requests("create_contact")
        lookups = len(requests("get_contact_ids"))
        terminal.command("/query #missing")
        assert len(requests("get_contact_ids")) == lookups
        terminal.command("/query new@example.org")
        assert requests("create_contact")[-1]["params"][:2] == [1, "new@example.org"]
        assert requests("create_chat_by_contact_id")[-1]["params"] == [1, 3]
        assert "4:@Alice" in terminal.lines[0]
        edits = len(requests("send_edit_request"))
        terminal.command("/edit")
        assert "Editing #" not in terminal.lines[-2]
        terminal.send("\x1b1")
        terminal.until("No messages to select in this chat")
        terminal.command("/edit")
        terminal.until("Open a conversation first")
        assert len(requests("send_edit_request")) == edits
        terminal.send("\x15\x1b4")
        terminal.send("\x1bx")
        assert "4:@Alice" not in terminal.lines[0]
        terminal.send("\x1b3")
        terminal.command("/invite")
        assert requests("get_chat_securejoin_qr_code")[-1]["params"] == [1, 10]
        assert requests("create_qr_svg")[-1]["params"] == [1, "https://i.delta.chat/#example"]
        terminal.send("\x1b1")
        terminal.until("https://i.delta.chat/#example")
        assert "QR code (37 columns × 19 rows" in terminal.screen
        assert "▄" in terminal.screen and "▀" in terminal.screen
        terminal.until_raw(b"38;2;0;0;0;48;2;255;255;255")
        # Round-trip the displayed half blocks back to Core's module grid,
        # including its quiet zone; catches clipping, wrapping and polarity.
        qr_lines = terminal.lines[-21:-2]
        actual = set()
        for row, line in enumerate(qr_lines):
            for x, char in enumerate(line[:37]):
                if char in "█▀": actual.add((x - 4, row * 2 - 4))
                if char in "█▄": actual.add((x - 4, row * 2 - 3))
        expected = {(int(x), int(y)) for x, y in re.findall(r"M(\d+),(\d+)h1v1h-1z",
                    Path(env["PARLA_TEST_QR_SVG"]).read_text())}
        assert actual == expected, (actual ^ expected)
        terminal.command("/invite self")
        assert requests("get_chat_securejoin_qr_code")[-1]["params"] == [1, None]
        terminal.send("\x1b3")

        terminal.command("/delete")
        terminal.until("delete› j/k move")
        terminal.send("K\r")
        terminal.until("delete› Type me to delete locally")
        terminal.send("everyone\r")
        assert not requests("delete_messages") and not requests("delete_messages_for_all")
        terminal.send("\x15me\r")
        assert requests("delete_messages")[-1]["params"] == [1, [42, 44]]
        assert "Account 1 history" not in terminal.screen and "Retried edit" not in terminal.screen

        terminal.send("/delete\r\r")
        terminal.until("delete› Type me or everyone")
        terminal.send("\x1b")
        assert terminal.lines[-1].strip() == chat_prompt
        assert not requests("delete_messages_for_all")
        terminal.send("/delete\r\r")
        terminal.until("delete› Type me or everyone")
        terminal.send("everyone\r")
        assert requests("delete_messages_for_all")[-1]["params"] == [1, [41]]
        assert "Earlier own text" not in terminal.screen

        terminal.command("/part")
        assert "Profile 1 chat" not in terminal.lines[0]
        terminal.send("\x1b1")
        terminal.send("\x02")
        assert "[scroll " in terminal.lines[-2]
        terminal.send("\x06")
        assert "[scroll " not in terminal.lines[-2]
    finally:
        terminal.close()

    saved = (Path(folder) / "parla/terminal.ini").read_text()
    for setting in ("contacts_grouped=on", "contacts_sort=alphabetical", "chat_info=on"):
        assert setting in saved, saved
    assert "theme=" not in saved and "color_" not in saved, saved
    colors = Path(folder) / "parla/colors.ini"
    saved = colors.read_text()
    assert "theme=ocean" in saved and "color_status=#123456:#abcdef" in saved, saved
    terminal = Terminal(env)
    try:
        terminal.until("2:Contacts")
        terminal.until("Account 1 user1@example.org")
        assert "Contacts" not in terminal.lines[1]  # Contacts only appears in its own tab.
        terminal.until_raw(b"38;2;18;52;86;48;2;171;205;239")
        terminal.command("/query 10")
        terminal.until("Disappearing messages")
        terminal.send("\x1b2")
        assert "Group chats" in terminal.screen and "A–Z" in terminal.lines[1]
        terminal.send("\x1b1")
        terminal.command("/theme")
        terminal.until("Themes: default, ocean, forest, ember, ansi, mono")
        terminal.send("\x15/theme fo\t")
        assert terminal.lines[-1].strip() == "› /theme forest"
        terminal.send("\r")
        terminal.until("theme = forest")
        terminal.command("/color status")
        terminal.until("status = #123456:#abcdef")  # Overrides survive a theme switch.
        terminal.command("/color status=inherit")
        assert "color_status=" not in colors.read_text()
        terminal.command("/theme reset")
        terminal.until("Colors reset to the default theme; overrides removed.")
        assert not colors.exists()
        terminal.command("/set chat_info")
        terminal.until("chat_info = on")
        terminal.command("/theme mono")
        terminal.raw = b""
        terminal.send("\x0c")  # A full monochrome redraw emits no RGB escapes.
        assert b";38;2;" not in terminal.raw and b";48;2;" not in terminal.raw
        assert b";7m" in terminal.raw
        terminal.command("/theme reset")
    finally:
        terminal.close()

    event_file = Path(folder) / "event.json"
    terminal = Terminal(dict(env, PARLA_TEST_EVENT=str(event_file)))
    try:
        terminal.until("2 unread messages in 1 conversation.")
        initial = terminal.screen
        terminal.send("\r")
        assert terminal.screen == initial, "the input hint was submitted as a command"
        terminal.command("/refresh")
        assert terminal.screen == initial, "unchanged unread snapshot was repeated"

        def emit(kind, account=1, **fields):
            update = {"contextId": account, "event": {"kind": kind, "chatId": 10, "msgId": 42}}
            for key, value in fields.items():
                (update if key in ("connectivity", "unread") else update["event"])[key] = value
            event_file.write_text(json.dumps(update))
            terminal.command("/refresh")
            deadline = time.monotonic() + 5
            while event_file.exists() and time.monotonic() < deadline:
                terminal.pump()
            assert not event_file.exists(), "event was not consumed"

        emit("ConnectivityChanged", connectivity=1000)
        terminal.until("Not connected. Waiting for the connection to return.")
        emit("ConnectivityChanged", connectivity=1000)
        assert terminal.screen.count("Not connected. Waiting for the connection to return.") == 1
        emit("ConnectivityChanged", connectivity=3000)
        terminal.until("Sending and syncing messages…")
        emit("ConnectivityChanged", connectivity=4000)
        terminal.until("Connected · Account 1")

        terminal.command("/window contacts")
        terminal.send("\x07")  # Switch to command input before /refresh.
        emit("IncomingMsg", unread=3)
        terminal.until("1:Parla (1)")
        assert "Contacts (3)" in terminal.lines[0]
        terminal.send("\x1b1")
        terminal.until("3 unread messages in 1 conversation.")
        assert "1:Parla (" not in terminal.lines[0]
        emit("MsgsNoticed", unread=0)
        terminal.until("You're all caught up. No unread messages.")

        emit("IncomingReaction", reaction="👍")
        terminal.until("New reaction in #Profile 1 chat: 👍 · /join 10")
        emit("MsgFailed")
        terminal.until("Message #42 could not be sent to #Profile 1 chat.")
        emit("Warning", msg="Server maintenance")
        terminal.until("Server maintenance")
        emit("IncomingMsg", account=2, unread=4)
        assert "4 unread messages" not in terminal.screen
        terminal.command("/account 2")
        terminal.until("4 unread messages in 1 conversation.")
        assert "#Profile 2 chat · 4 unread · /join 10" in terminal.screen
        assert "Server maintenance" not in terminal.screen
        assert "1:Parla (" not in terminal.lines[0]

        terminal.command("/help")
        terminal.send("\x02")
        anchored = terminal.lines[1]
        emit("Error", account=2, msg="An asynchronous error")
        assert terminal.lines[1] == anchored, "activity moved the scrolled viewport"
        terminal.command("/bottom")
        terminal.until("An asynchronous error")

        terminal.command("/offline")
        terminal.until("Mail sync paused for all accounts.")
        terminal.until("Offline (paused) · Account 2")
        assert [call["params"] for call in requests("stop_io_for_all_accounts")] == [[]]
        terminal.command("/account 1")
        terminal.until("Offline (paused) · Account 1")
        assert len(requests("start_io_for_all_accounts")) == 1
        terminal.command("/online")
        terminal.until("Mail sync enabled for all accounts.")
        terminal.until("Connected · Account 1")
        assert [call["params"] for call in requests("start_io_for_all_accounts")] == [[], []]
    finally:
        terminal.close()
    saved = (Path(folder) / "parla/terminal.ini").read_text()
    assert "contacts_side" not in saved and "contacts_width" not in saved and "contacts=" not in saved, saved
    terminal = Terminal(env)
    try:
        terminal.until("Account 1 user1@example.org")
        assert "Contacts" not in terminal.lines[1]
        terminal.until("1 conversation")  # Wait for the startup chat-list RPC.
        assert not terminal.pump(0.3), "idle refresh after restoring settings"

        # Both aliases open the same picker. Closing it restores the chat.
        switches = len(requests("select_account"))
        terminal.command("/query 10")
        terminal.until("Account 1 history")
        terminal.command("/account")
        terminal.until("* 1  user1@example.org")
        terminal.until("2  user2@example.org")
        assert "Account 1 history" not in terminal.screen
        terminal.send("\x1b")
        terminal.until("Account 1 history")
        assert len(requests("select_account")) == switches

        terminal.command("/accounts")
        terminal.until("Enter switch")
        terminal.send("\x1b[B\r")
        terminal.until("Account 2 user2@example.org")
        terminal.command("/account")
        terminal.until("* 2  user2@example.org")
        row = next(i for i, line in enumerate(terminal.lines) if "1  user1@example.org" in line)
        terminal.send(f"\x1b[<0;8;{row + 1}M")
        terminal.until("Account 1 history")

        terminal.command("/account next")
        terminal.until("Account 2 user2@example.org")
        terminal.command("/account next")
        terminal.until("Account 1 user1@example.org")
        terminal.command("/account prev")
        terminal.until("Account 2 user2@example.org")
        terminal.command("/accounts prev")
        terminal.until("Account 1 user1@example.org")
        assert [call["params"] for call in requests("select_account")[switches:]] == [[2], [1], [2], [1], [2], [1]]
    finally:
        terminal.close()

    terminal = Terminal(dict(env, PARLA_TEST_SERVER="empty"), width=80, height=24)
    try:
        terminal.until("Use /account new to create a profile")
        terminal.until("No configured account")
        assert "Welcome to Parla" in terminal.screen
        assert "No configured account" in terminal.lines[-2]
        terminal.command("/accounts")
        terminal.until("No configured accounts")
        terminal.send("\x1b")
        terminal.until("Welcome to Parla")
        terminal.command("/window contacts")
        terminal.until("No conversations yet")
        assert "Use /invite self to share your link." in terminal.screen
    finally:
        terminal.close()

    terminal = Terminal(dict(env, PARLA_TEST_SERVER="empty"))
    try:
        terminal.until("Use /account new to create a profile")
        terminal.command("/account new reject.example")
        terminal.until("Relay unavailable")
        assert requests("remove_account")[-1]["params"] == [3]

        terminal.command("/account new cancel.example")
        terminal.until("Setting up profile")
        terminal.command("/account cancel")
        terminal.until("Account setup cancelled")
        assert requests("stop_ongoing_process")[-1]["params"] == [4]
        assert requests("remove_account")[-1]["params"] == [4]

        terminal.command("/account new relay.example")
        terminal.until("Profile 5 is ready")
        assert requests("init_transports")[-1]["params"] == [5, "DCACCOUNT:https://relay.example/new"]
        terminal.command("/account default")
        terminal.until("Profile 5 will open on startup")
        assert "default_account_addr=user5@example.org" in (Path(folder) / "parla/settings.ini").read_text()
        terminal.command("/account relay add other.example")
        terminal.until("Relay added")
        assert requests("add_transport_from_qr")[-1]["params"] == [5, "DCACCOUNT:https://other.example/new"]
        terminal.command("/account relay remove gone@example.org")
        terminal.until("Use /account relay remove ADDRESS confirm")
        assert not requests("delete_transport")
        terminal.command("/account relay remove gone@example.org confirm")
        terminal.until("Removed relay gone@example.org")
        assert requests("delete_transport")[-1]["params"] == [5, "gone@example.org"]

        terminal.command("/account invite revoke")
        terminal.until("Contact invite revoked")
        terminal.command("/account invite")
        terminal.until("Use /account invite restore")
        assert not requests("create_qr_svg")
        terminal.command("/account invite restore")
        terminal.until("Contact invite restored")
        terminal.command("/account invite")
        terminal.until("QR code (37 columns × 19 rows")
        assert requests("create_qr_svg")[-1]["params"] == [5, "https://i.delta.chat/#example"]

        terminal.command("/account transfer")
        terminal.until("DCBACKUP:example-transfer")
        assert requests("provide_backup")[-1]["params"] == [5]
        assert requests("create_qr_svg")[-1]["params"] == [5, "DCBACKUP:example-transfer"]
        terminal.command("/account cancel")
        terminal.until("Profile transfer cancelled")
        assert "Device transfer" not in terminal.lines[0]
        assert "DCBACKUP:example-transfer" not in terminal.screen

        terminal.command("/account import DCBACKUP:example-import")
        terminal.until("Profile 6 is ready")
        assert requests("get_backup")[-1]["params"] == [6, "DCBACKUP:example-import"]
        terminal.command("/account remove 6")
        terminal.until("This deletes the local profile, chats, and keys")
        assert [call["params"] for call in requests("remove_account")] == [[3], [4]]
        terminal.command("/account remove 6 confirm")
        terminal.until("Removed profile 6")
        terminal.command("/account remove 5 confirm")
        terminal.until("No configured account")
        terminal.until("Removed profile 5")

        terminal.command("/account login private-invalid-token")
        terminal.until("Enter the contents of a DCLOGIN QR code")
        assert "private-invalid-token" not in terminal.screen
        terminal.send("\x1b[A")
        assert "private-invalid-token" not in terminal.screen
        terminal.command("/account accept https://i.delta.chat/#group")
        terminal.until("Shared history")
        assert requests("secure_join")[-1]["params"] == [8, "https://i.delta.chat/#group"]

        terminal.command("/account login mail@example.org")
        terminal.until("Password for mail@example.org (Esc cancels)")
        terminal.send("test-email-secret")
        terminal.until("[hidden]")
        assert b"test-email-secret" not in terminal.raw
        terminal.send("\r")
        terminal.until("Profile 9 is ready")
        account, settings = requests("add_or_update_transport")[-1]["params"]
        assert account == 9 and settings["addr"] == "mail@example.org" and settings["password"] == "test-email-secret"
        terminal.send("\x1b[A")
        assert "test-email-secret" not in terminal.screen

        terminal.command("/account relay login user9@example.org")
        terminal.until("Password for user9@example.org")
        terminal.send("cancel-this-password")
        terminal.send("\x1b")
        assert b"cancel-this-password" not in terminal.raw
        assert len(requests("add_or_update_transport")) == 1
    finally:
        terminal.close()

    terminal = Terminal(dict(env, PARLA_TEST_SERVER="polls",
        PARLA_TEST_POLL=str(Path(__file__).resolve().parents[1] / "data/digues-poll-1.0.0.xdc")))
    try:
        terminal.until("Contacts (2)")
        terminal.command("/query 10")
        terminal.until("renamed.xdc")
        terminal.command("/poll --multi Dinner? | Rice | Soup | Pasta")
        terminal.until("[Poll #43 · anonymous · multiple] Dinner?")
        terminal.until("/vote #43 1,2")
        terminal.command("/vote #43 2,3")
        terminal.until("[x] 2. Soup  100%")
        terminal.until("[x] 3. Pasta  100%")
        terminal.command("/unvote #43")
        terminal.until("0 votes")
        terminal.command("/closepoll #43 confirm")
        terminal.until("Final results · 0 votes")
    finally:
        terminal.close()
