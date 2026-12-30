# Terminal UI library

`terminal/` builds `libparla-terminal.a`, `parla-terminal.h`, and
`parla-terminal.vapi`. Its Vala API is in `Parla.Terminal`; Meson consumers
link `parla_terminal_dep`. It depends only on GLib/GIO and a small POSIX C
adapter for termios, terminal size, and SIGWINCH. It does not depend on GTK,
JSON, curses, or Parla's backend. The current backend supports ANSI/VT
terminals on Linux and macOS. Windows continues to build the plain REPL.

```sh
meson setup builddir-cli -Dgui=false
meson compile -C builddir-cli
./builddir-cli/parla-cli  # opens the TUI with the saved default profile
meson test -C builddir-cli terminal terminal-pty terminal-commands cli --print-errorlogs
```

Interactive stdin/stdout select the TUI automatically; piped input uses the
line-oriented REPL. The Parla tab welcomes you with a short introduction and
an invitation to use `/help`. Its timestamped activity feed records connection
changes, unread conversation names and counts (with `/join ID` shortcuts),
incoming reactions, delivery failures, and Core warnings/errors. Unchanged
connection states and unread snapshots are suppressed. Read receipts update
the summary without adding a notification badge; reaching zero unread shows
an all-caught-up message. Background activity preserves your scroll position.
Each account keeps its own activity history, including events received while
another account is selected. The status bar puts connection state first and
shows the account's total unread count when outside a chat.

The Contacts tab lists conversations, including contacts and groups,
with unread counts. Open one to load its latest 100 messages. Core events
refresh the conversation list and active tab; switching tabs refreshes that
tab. Group/channel labels have a `#` prefix and direct chats an `@` prefix
in the contacts list, tabs and `/list`; commands accept prefixed or plain names.
Messages use `HH:MM <nick> text`, with a stable color for each sender
and Markdown in the body. In the compact layout, continuation lines align
just after the opening `<` of the nick. Leading spaces are trimmed from
continued prose. Code keeps its indentation. Your messages use your profile's
Name or `me` when the field is empty. Run `/name` to see it, `/name New Name`
to change it, or `/name ""` to clear it. GTK edits the same field under
**Profile → Name**. Run `/refresh` in the terminal to reload a change made
there. Your nick uses a separate color from remote senders. Pending messages
show `--:--` until Core reports delivery, when the timestamp updates in place.
Unicode dividers mark the start of each local calendar day. They use the
same date labels as GTK, such as `3 June` or `3 June 2023`.
Unread contacts have a `●` marker and bold names; pinned chats have 📌 in a separate
column. Both marker columns reserve their space so every name, time and
grey message preview stays aligned. Open conversations are cyan and the
selected contact has a background highlight. Unread chat tabs show their
own count; the Contacts badge totals unread messages from chats without an
open tab. Merely visiting Contacts does not mark those messages read.
Opening a chat marks its
displayed incoming messages as read and clears its unread marker.

Commands work from every chat. Their replies and errors go to the permanent
Parla tab, which gets an unread marker when output arrives in the background.
Esc+1 selects Parla. Contacts starts in tab 2 and `/contacts` opens or focuses
it. The tab strip shows `«` or
`»` at an edge when more tabs are off-screen in that direction.
`/help` lists commands and keys, `/version` prints the version, and `/quit`
exits. `/close`, `/part`, and a bare `/query` close the current tab. Reopening a contact
restores its draft, history and scroll position for this session.
Use `//text` to send a literal leading slash.

`/offline` pauses background mail sync for every account. You can still read
local chats and queue outgoing messages. `/online` resumes sync and sends queued
messages. The mode applies to the current session and stays in effect when you
switch accounts. Both commands also work with piped input.

`/account` and `/accounts` open a picker with the ID and address of every
configured account. The picker highlights the current account and marks it
with `*`. Use `j`/`k` or the arrows to move, Enter or click to switch, and
Esc to close the picker. Switch directly with `/account ID`, `/account next`,
or `/account prev`. Next and previous wrap at the ends of the list.
Account views retain their chat tabs and drafts, and input recall is shared
across all tabs and accounts. `/query NAME|ADDRESS|ID` opens a conversation
or starts a direct chat with a contact. Any of your profile's relay addresses
opens Saved Messages. With Chatmail Core 2.70 or later, a contact address
must match a single known contact. Use `/invite self` to share your link
with someone new. Older versions can add an unknown address.
Names accept an optional `@` prefix. `#NAME` and numeric IDs refer to existing
chats. Use an address to distinguish contacts with the same name.
`/join ID|NAME` opens existing conversations only.
New accounts are still configured in the GUI.

Click a message to select it. Drag across messages, or Shift-click a second
message to select the range if your terminal passes Shift-click through.
The composer prompt shows the chat name. While a picker or editor is
active, the prompt shows the action, such as `reply›` or `edit›`.
In `/select`, `j`/`k` or the arrows move to a single message; `J`/`K` or
Shift-Up/Down extend the range. Enter confirms the selection and Escape
restores the previous one. The status line shows the focused message ID
and the count for a range. Escape outside the picker clears the selection.

`/copy` opens the picker. Press Enter to save the selection in Parla's
session clipboard. Open the destination chat, switching accounts with
`/account ID` if needed, and run `/paste` to forward the messages.

A bare `/forward` opens the same picker as `/select`. After
confirming the selection, enter a chat name or ID, or use `ACCOUNT_ID:CHAT`
to choose a chat on another account. `/forward CHAT` can also send a current
selection directly. Core forwards the selection in conversation order,
including between accounts. The originals must still be available when you
forward or paste them. Download attachments before forwarding. If forwarding
is interrupted, check the destination for messages that already arrived.
Use `/copy` again to select only the missing messages before retrying `/paste`.

`/reply TEXT` quotes the focused message, or the latest incoming message
if there is no selection. Reactions also use the focused message.
`/reply` alone enters selection mode: j/k or arrows move between messages,
Enter selects one and prepares `/reply ` in the input, and Escape cancels.
`/reply @USER TEXT` targets that user's latest message. Use your profile name
or `@me` for your own messages. `/reply #ID TEXT`
targets an explicit message in the current chat. Default/sender lookup
searches older history in batches if the target is outside the visible
100-message scrollback.

`/edit` opens the single-message picker. Confirm a message with Enter to
load it into the input. Change the text and press Enter to update it.
Escape cancels. The status line shows which message is being edited. Edits
stay with their chat and account when switching tabs, and failed updates keep
the text for retrying. While editing, leading slashes are literal text.
Only your own editable messages can be changed.

`/delete` opens the picker. Select one or more messages and press Enter.
At the `delete›` prompt, type `me` to remove them from your own history or
`everyone` when available, then press Enter. Escape cancels. Parla offers
`everyone` when all selected messages were sent by you in a supported
encrypted chat.

`/react EMOJI` adds a reaction to the selected/latest incoming message while
preserving your other reactions. `/unreact EMOJI` removes that reaction;
`/unreact` removes all your reactions on the target. Both accept `#ID` before
the emoji. Reactions from other people are unaffected. `/react` alone also
enters message selection mode. Command results are printed in Parla.

Drop one or more local files into an open conversation, or paste their absolute
paths. Plain paths, shell-escaped paths, and local file URLs work. The draft
shows `[File]` for general attachments and `[Image]` for an image-only queue.
Press Enter to send or Escape to remove the attachments. Parla sends files in
drop order and includes your optional caption with the first file.

Local attachments use OSC 8 links. Images display as `[Image]` and other
files display by name. Use your terminal's link-opening gesture (often
Ctrl/Cmd-click) to open the file. An ordinary click selects the message.
Undownloaded attachments are labelled as such.

`/invite` (also `/qr`) prints the current group's invite link and QR code in
Parla. In a direct chat or Parla it shares your own contact; `/invite self`
always shares your contact. The QR uses black and white half blocks with a
quiet zone, independent of theme colors. Enlarge the terminal to fit the
reported dimensions, and hide panels if necessary. A narrow viewport shows
a width notice instead of wrapping and corrupting the QR. The link remains
available if a future Core version returns an unsupported SVG format.

## Preferences and colors

Layout preferences are saved in `$XDG_CONFIG_HOME/parla/terminal.ini` (normally
`~/.config/parla/terminal.ini`), separate from GUI preferences. The selected theme
and color overrides live alongside it in `colors.ini`. Older colors saved in
`terminal.ini` are moved automatically. Contact grouping
and sorting changed with the keyboard also persist. Pins are stored by Core
and shared with the GUI. Existing saved choices take precedence over defaults.

```text
/set contacts_grouped=on
/set contacts_sort=alphabetical
/set chat_info=on
/set timestamps=on
/set time_format=%H:%M:%S
/set message_layout=compact
/set markdown=on
/set nick_colors=on
/set notracklinks=on
/theme ocean
/color status=white:blue
/color selected_contact=white:blue
/color contact_preview=#999999
/color selected_message=white:#334155
/color own_nick=#4ade80
/color message=#e2e8f0:#0f172a
/color status=inherit
/theme reset
```

`/set` lists preferences and `/set NAME` shows one value. Assignments
accept either `NAME=VALUE` or `NAME VALUE`.

`/set notracklinks=on` strips known tracking parameters when you paste
links into a draft and when you send messages, replies, edits or captions.
It also applies to `/msg` and the plain REPL's `send` command. Use
`/set notracklinks=off` to keep links as entered. This switch defaults to
off and shares the GUI's **Remove Link Tracking** setting in `settings.ini`.
If you enabled a custom filter list in the GUI, the CLI uses the cached list
in place of the built-in rules.

Ctrl-G selects Contacts. While navigating the list, `g` toggles private/group
sections, `a` toggles alphabetical
and recent-message ordering, and `p` pins/unpins the selected conversation.
`?` toggles a key guide above the list. Escape also dismisses the guide.
Pinned chats stay first in either order. Press `/` to filter by name as
you type. Matching is case-insensitive. Use Up/Down to move, Enter to open
the highlighted match, or Escape to clear the filter. Enter after the exact
`/close` command closes the tab. Ctrl-G switches to command input when the
list or filter is focused. From the list you can also press Escape or click
the input to enter commands.
Parla stays open. Use `/contacts` or Ctrl-G to reopen Contacts after closing it.

`chat_info=on` displays a separate right-side panel with the chat name, type,
members, permission to send, and disappearing-message duration. `/info` also
prints these details in Parla. The panel hides below 72 columns.

`/theme` lists the current theme and available presets: `default` (lavender and
teal), `ocean` (blue and cyan), `forest` (green), `ember` (orange), `ansi` (basic
ANSI colors), and `mono` (terminal defaults without color). The four RGB palettes
share the shipped backgrounds. `ansi` and `mono` keep the terminal's background
and use reverse video for selections; neither requires RGB or 256-color support.
The old `light` preset falls back to `default`.

`/color` lists effective colors. Overrides persist across theme changes and
restarts. `/color ROLE=inherit` removes one override. `/theme reset` removes
`colors.ini`, selects `default`, and clears all overrides without changing layout
preferences. Deleting `colors.ini` manually restores shipped colors on the next
run. `/color theme=NAME` and `/set theme=NAME` remain supported.
Active tabs retain their highlight even when
they have unread messages; the count remains visible. The input uses a `›`
prompt, and Parla shows a `/help` hint when the draft is empty.
Roles include `text`, `message`, `timestamp`, `own_nick`, `nick1`–`nick4`,
`status`, `tab`, `active_tab`, `unread_tab`, `contact`, `active_contact`,
`open_contact`, `selected_contact`, `input`, `separator`, `info`, `completion`,
`code`, `accent`, `error`, `contact_preview`, and `selected_message`. Values accept ANSI names (including `bright_`
variants), `#RRGGBB`, or `foreground:background`. `inherit` restores the preset
value. Remote nick colors that match the configured own-nick color fall back
to a contrasting color. Tab completes roles, presets and color names.
Code uses `code_keyword`, `code_type`, `code_function`, `code_string`,
`code_number`, and `code_comment`. Unified diffs use `diff_header`,
`diff_hunk`, `diff_added`, and `diff_removed`.

## API example

```vala
using Parla.Terminal;

int main () {
    var loop = new MainLoop ();
    var view = new View ();
    var alice = view.add_tab ("alice", "Alice");
    alice.append_message ("14:05", "Alice", "Hello **world**.");
    view.set_contacts ({ new Contact ("alice", "Alice", "online", 2) });
    view.set_status ("Connected · Alice");
    view.contact_activated.connect ((contact) => view.select_tab (contact.id));
    view.submitted.connect ((buffer, text) => {
        // Start your async send here. The draft has already been cleared.
        buffer.append_text ("You: " + text);
    });
    try {
        var terminal = new Session (view);
        view.quit_requested.connect (() => terminal.close ());
        terminal.closed.connect (() => loop.quit ());
        terminal.failed.connect ((message) => stderr.printf ("%s\n", message));
        loop.run ();
        terminal.close ();
    } catch (Error e) {
        stderr.printf ("%s\n", e.message);
        return 1;
    }
    return 0;
}
```

Use the default GLib main context for all API calls. `Session` owns raw mode,
the alternate screen, bracketed paste, SGR mouse reporting and resize handling. Call `close()`
before releasing it or quitting your main loop. Closing is idempotent;
stdin EOF/hangup, SIGINT, SIGTERM and SIGHUP also restore terminal state.
Only one session can own stdin/stdout at a time. Redirect application logs
away from stdout/stderr while the screen is active. A non-interactive or
`TERM=dumb` terminal is rejected before entering raw mode.

`View` provides the Contacts tab, tab strip, message viewport, status
line and input editor. `add_tab(id, title)` returns the existing tab for a
known ID; `select_tab(id)` activates it. Each `Buffer` owns its draft and
scroll offset. `append()` parses Markdown; `append_text()` displays literal
text; `append_message(time, nick, markdown)` adds an IRC-style message.
`append_notice(time, label, text, style)` adds a sanitized plain-text activity
entry with a colored label and aligned continuation lines. `input_hint` supplies
display-only text for an empty draft.
`clear()` clears history while preserving the draft. `set_contacts()`
preserves selection by ID and synchronizes tab unread counts from each
`Contact.unread_count`; `Buffer.set_unread()` also works independently.
`close_tab(id)` retains the buffer for reopening with `add_tab()`.
`focus_contacts()` opens the Contacts tab and focuses the list.
`set_contacts_grouped()` and `set_contacts_sort()` organize the list.
`contact_pin_requested` lets the application persist pin changes.
`Contact` metadata supplies type, pin, timestamp and preview; the library
does not fetch per-message data to populate previews. `set_status()` ignores unchanged values.
Supply `message_id` to `append_message()` for click/keyboard selection.
`begin_message_selection()` emits `message_selected` and
`message_selection_confirmed`. Use `begin_message_selection(action, true)`
to allow extending a range. `Buffer.get_selected_message_ids()` returns the
selection in message order. `Text.link()` and optional message attachment
arguments provide sanitized OSC 8 links, including during incremental redraws.
`input_cancelled` reports Escape outside message selection so applications can
cancel their current input action.
`set_info_visible()` and `set_info(title, text)` control the information pane.
`option_changed` reports interactive preference changes for application-side
persistence. `Session.set_view()` swaps account views while retaining terminal
ownership; `Session.use_theme()` applies a `Theme`. Share one `InputHistory`
between views to share recall while keeping drafts separate. `Completion`
handles prefix matching and cycling over application-provided candidates.

`Frame`, `Row`, `Renderer`, `Text`, `Editor`, and `Input` can also be used
independently. For custom layouts, build a `Row`, fill it using `text()`, and
install it with `Frame.set_row()`. Treat installed rows as immutable and
replace changed rows. `Renderer.render(frame)` returns a single ANSI batch
or an empty string. Set `cursor_x`/`cursor_y` and `cursor_visible` on the frame; `invalidate()`
forces a repaint if external output has disturbed the screen. `View.draw()`
and `Input.feed()` work without a terminal, making them usable in tests.
`View.pasted` lets an application consume a paste before it is inserted as
text. Setting `Buffer.input_attachment` displays a label beside the draft
and lets Enter submit the attachment even when the editor is empty.
`Input.mouse` emits `MouseEvent` objects with zero-based coordinates, a button,
Shift state and press/release/motion state. `View.handle_mouse()` routes
clicks, drags and wheel events using the rendered layout. Motion is reported
while a button is held. Mouse reporting is disabled when the session closes.

## Interaction

| Key | Action |
| --- | --- |
| Ctrl-G | Open Contacts or switch between the list and command input |
| `/` in Contacts | Filter by name. Up / Down move, Enter opens, Escape clears |
| g / a / p in Contacts | Group chats / alphabetical vs recent / pin or unpin |
| Esc+x / middle-click a tab | Close tab; preserve its draft for reopening |
| Esc+1…9 / Esc+0 | Select tab 1…9 / tab 10 |
| Ctrl-W / Ctrl-U | Delete the previous word / clear input |
| Click a contact / tab | Open the conversation / select the tab |
| Click the input | Focus input and place the caret |
| Click / drag / Shift-click messages | Select one message or a range |
| j/k / J/K in `/select` | Move to a message / extend the range |
| Wheel over history / contacts / tabs | Scroll one row / move one contact / switch one tab |
| Tab / Shift-Tab | Complete `/commands`, settings, or `@members`; cycle forwards/backwards |
| Up / Down in the input | Recall previous / next submitted input across tabs and accounts |
| Ctrl-N / Ctrl-P or Alt-Right / Alt-Left | Next / previous tab |
| Ctrl-B / Ctrl-F or Page Up / Page Down | Page up / down through message history |
| Enter | Submit the draft or update the message being edited |
| Shift-Enter / Alt-Enter / Ctrl-J | Insert a newline |
| Left / Right, Home / End, Backspace / Delete | Edit the draft |
| Escape | Return focus to input, cancel an edit or message selection, or clear its target |
| Ctrl-L | Force a redraw |
| Ctrl-C / Ctrl-D | Request exit |

Shift-Enter works in terminals that distinguish it from Enter. Alt-Enter
and Ctrl-J also insert newlines. The input grows to five visible rows and
scrolls around the caret. Bracketed paste inserts literal text in one event.
Embedded newlines never submit the draft.
Contact time/preview columns hide below 48 columns, leaving room for names.
No function keys are bound. The status line shows account, chat, unread count,
connection state and scroll offset; binding help is in `/help`. Input recall
retains the last 100 distinct consecutive submissions for this session.

## Rendering and bounds

There is no periodic repaint or terminal-size polling. Invalidations schedule
one 16 ms timeout, coalescing input and data bursts. Input changes rebuild
only the footer unless its height changes. History is parsed on insertion
and wrapped once for the current viewport width; appending extends the
cache. Hidden-tab message updates do not invalidate the active viewport;
unread count changes update the tab strip. A resize
rewraps the active buffer and repaints the screen.

The renderer retains row references, skips unchanged rows, compares cells in
changed rows, and writes only their changed spans. It batches cursor and
style changes with the text. An unchanged frame produces **zero output**.
Full screen clearing occurs on startup, resize or explicit redraw. Scrollback
uses cell differences rather than terminal scroll regions, so panels
and the footer remain fixed. New messages preserve a scrolled-up viewport and
follow the bottom when already there.

Each tab retains at most 300 entries and 1 MiB of source text, with at most
4,000 wrapped rows. An entry is limited to 16 KiB, with a visible ellipsis
when truncated; drafts and pastes are limited to 64 KiB. The CLI additionally
limits loaded history to 100 messages. These limits bound allocation and
wrapping work when opening large conversations.

Markdown covers headings, bold, italics, inline code, fenced code, bullets,
blockquotes, links, and pipe tables. Links use OSC 8, and named links in prose
also show their destination. Tables share GTK's pipe and alignment syntax,
wrap long cells to fit the chat pane, and use compact rows at very narrow
widths. Use `/set markdown=off` to display the original message text.

Fenced code blocks highlight comments, keywords, types, function calls,
strings, numbers, and constants. Use a `diff` or `patch` fence for unified
diffs. Untagged fences also recognize unified diff headers. Use a `text`
fence for plain code.

Raw ESC/C0/C1 control characters are stripped from all displayed text.
Unicode wide characters occupy two cells and
combining marks stay with their base; complex emoji grapheme clusters and
terminal-specific ambiguous widths are not fully modeled. Job-control
suspension is not implemented.

Tests cover cell diffs, zero-output idle frames, UTF-8 fragmentation, paste
boundaries, editing, scrolling, small terminal sizes and bounded history.
PTY tests exercise real raw-mode setup/restoration, resize signals, incremental
typing output, idle behavior, and the CLI's fake RPC backend.
