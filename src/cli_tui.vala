using Dc;
using Parla.Terminal;

/** All RPC operations capture an account before yielding. */
internal class CliTerminal : Object {
    private class MessageEdit : Object {
        public int id;
        public bool saving;
    }
    private class MessageBatch : Object {
        public int account_id;
        public int chat_id;
        public int[] ids;

        public MessageBatch (int account_id, int chat_id, owned int[] ids) {
            this.account_id = account_id;
            this.chat_id = chat_id;
            this.ids = (owned) ids;
        }
    }
    private class MessageDelete : Object {
        public MessageBatch batch;
        public bool checking = true;
        public bool allow_everyone;
        public bool saving;
        public MessageDelete (MessageBatch batch) { this.batch = batch; }
    }
    private class Attachment : Object {
        public string path;
        public bool is_image;

        public Attachment (string path, bool is_image) {
            this.path = path;
            this.is_image = is_image;
        }
    }
    private class History : Object {
        public Buffer buffer;
        public string[] signatures = {};
        public Message[] messages = {};
        public HashTable<int, PollSession?> polls = new HashTable<int, PollSession?> (direct_hash, direct_equal);
        public bool poll_busy;
        public int date_label_year;
        public string[]? members;
        public MessageEdit? edit;
        public MessageDelete? deletion;
        public Attachment[] attachments = {};
        public bool sending_attachments;
        public History (Buffer buffer) { this.buffer = buffer; }
    }
    private class PasswordPrompt : Object {
        public Buffer buffer;
        public string address;
        public string previous_hint;
        public bool add_relay;

        public PasswordPrompt (Buffer buffer, string address, bool add_relay) {
            this.buffer = buffer;
            this.address = address;
            this.add_relay = add_relay;
            previous_hint = buffer.input_hint;
        }
    }
    private class AccountState : Object {
        public int id;
        public string address = "";
        public string display_name = "";
        public string? contact_invite;
        public bool invite_pending;
        public string self_name { get { return display_name == "" ? "me" : display_name; } }
        public bool name_command_pending;
        public uint name_generation;
        public string connection = "Checking connection";
        public bool unread_loaded;
        public HashTable<int, int> unread = new HashTable<int, int> (direct_hash, direct_equal);
        public View view = new View ();
        public ChatEntry[] chats = {};
        public HashTable<string, History> histories = new HashTable<string, History> (str_hash, str_equal);
        public HashTable<int, string> contact_names = new HashTable<int, string> (direct_hash, direct_equal);
        public HashTable<string, bool> pinning = new HashTable<string, bool> (str_hash, str_equal);
        public HashTable<int, bool> reacting = new HashTable<int, bool> (direct_hash, direct_equal);
        public AccountState (int id) { this.id = id; }
    }
    private const string[] COMMANDS = { "account", "accounts", "bottom", "clear", "close", "closepoll", "color", "contacts", "copy", "delete", "edit", "forward", "help",
        "info", "invite", "join", "list", "me", "msg", "name", "offline", "online", "part", "paste", "poll", "qr", "query", "quit", "react", "refresh", "reply", "select",
        "set", "theme", "unreact", "unvote", "version", "vote", "window" };
    private const string[] ACCOUNT_COMMANDS = { "help", "list", "info", "new", "login", "import", "accept",
        "name", "status", "avatar", "default", "remove", "relay", "invite", "transfer", "cancel", "next", "prev" };
    private const string ACCOUNT_HELP = """# Account commands
/account [ID|next|prev]       Pick or switch profiles
/account list                Show all profile IDs and addresses
/account info                Show the current profile
/account new [RELAY|LINK]    Create a profile on a relay, or let Chatmail choose
/account login LINK|ADDRESS  Use a DCLOGIN link or enter a classic email password
/account import LINK         Receive a profile from another device
/account accept LINK         Accept a contact, group, or broadcast invitation
/account name [NAME]          Show or change the profile name
/account status [TEXT]        Show or change the profile status
/account avatar [PATH|clear]  Show, set, or clear the profile picture
/account default [ID]         Choose the profile to open on startup
/account remove ID confirm    Permanently remove a local profile and its data
/account relay                List the current profile's relays
/account relay add RELAY|LINK Add a relay by domain, DCACCOUNT, or DCLOGIN link
/account relay login ADDRESS Add an email relay or update its password
/account relay remove ADDRESS confirm
                             Stop receiving mail at an address
/account invite [new|revoke|restore]
                             Show, renew, revoke, or restore your contact invite
/account transfer             Show a second-device transfer QR code
/account cancel               Cancel a running account setup or device transfer
Use "" to clear the name or status. Paste the text encoded in a QR code as LINK.
""";
    private const string HELP_TEXT = """# Parla commands
/help [COMMAND]             Show help
/account [ID|next|prev]      Open the account picker or switch directly (/accounts also works)
/account help              Set up and manage profiles, relays, and device transfers
/offline                    Pause mail sync for all accounts
/online                     Resume mail sync for all accounts
/name [NAME]                Show or change the current profile name. /name "" clears it
/contacts                   Open or focus the Contacts tab
/list [FILTER]              List conversations in this account
/query [NAME|ADDRESS|ID]    Open a contact or chat. No argument closes this tab
                            Your address opens Saved Messages. On Core 2.70+
                            use /invite self to connect with someone new
/join CHAT                  Open an existing conversation by ID or name
/me ACTION                 Send an action to this conversation
/msg CHAT_ID TEXT           Send to a conversation in this account
/select                     Move with j/k, extend with J/K, confirm with Enter
/copy                       Pick messages to copy to the session clipboard
/paste                      Forward copied messages to this chat
/forward [CHAT]             Pick messages, then enter CHAT or ACCOUNT_ID:CHAT
/delete                    Pick messages, then choose who to delete them for
/edit                      Pick a message to edit. Enter updates, Escape cancels
/reply [TEXT]               Reply to selected/latest incoming message; no text selects with j/k then Enter
/reply @USER TEXT           Reply to that user's latest message; #ID targets a message explicitly
/react [#ID] EMOJI          Add your reaction to selected/latest incoming message
/unreact [#ID] [EMOJI]      Remove one reaction, or all your reactions if omitted
/poll [--public] [--multi|--quiz=N] QUESTION | OPTION | OPTION
/vote [#ID] N[,N...]        Vote by number in the selected or specified poll
/unvote [#ID]               Retract your vote
/closepoll [#ID] confirm    Stop a poll you created
/window next|prev|CHAT      Switch tabs or open a conversation
/close, /part               Close this tab, preserving its draft
/set [OPTION[=VALUE]]       Show or save terminal preferences
/set notracklinks=on|off    Remove link trackers from messages (shared with GUI)
/theme [NAME|reset]         List or save a theme; reset restores shipped colors
/color [ROLE[=FG[:BG]]]     Show or save overrides; ROLE=inherit clears one
/info                       Show current chat information
/invite [self]              Show an invite link and QR code; self shares your account
/refresh, /bottom, /clear   Reload, follow latest, or clear this view
/version                    Show the Parla version
/quit                       Exit from any chat
Tab completes /commands, options and @members; Shift-Tab cycles backwards.
Ctrl-G switches between Contacts and command input. In the list, j/k or arrows move.
Type / to filter contacts by name. Up/Down moves, Enter opens, and Esc clears the filter.
Enter after /close closes Contacts.
In contacts: ? shows keys, g groups private/group chats, a toggles A–Z/recent, p pins/unpins.
In the account picker, use j/k or arrows to move, Enter or click to switch, and Esc to close.
Esc+1..9 selects a tab. Esc+0 selects tab 10. Esc+x or middle-click closes a tab.
Ctrl-N/P or Alt-Right/Left switch tabs. Ctrl-W deletes the word before the caret.
Ctrl-B/F or Page Up/Down scroll history; the wheel scrolls one row.
Up/Down recall shared input history. Ctrl-U clears the draft.
Enter sends. Shift-Enter, Alt-Enter, or Ctrl-J inserts a newline. Ctrl-L redraws.
Drop local files into a conversation to attach them. Escape removes queued attachments.
Use //text to send a literal leading slash.
/set chat_info=on shows members and disappearing message settings.
/theme ocean selects a palette; /color status=cyan customizes it.
/theme reset removes colors.ini and restores the default theme without overrides.
Command output goes to the Parla tab.
Click a message to select it. Drag or Shift-click to select a range. Escape clears the selection.
Image/file links use terminal hyperlinks.
""";
    private CoreSession core = new CoreSession ();
    private CliOptions options = new CliOptions ();
    private Parla.Terminal.Completion completion = new Parla.Terminal.Completion ();
    private InputHistory input_history = new InputHistory ();
    private MessageBatch? copied_messages;
    private HashTable<int, AccountState> accounts = new HashTable<int, AccountState> (direct_hash, direct_equal);
    private int[] account_ids = {};
    private AccountState current;
    private Session? terminal;
    private MainLoop loop = new MainLoop ();
    private uint refresh_source;
    private uint options_source;
    private bool refreshing;
    private bool refresh_pending;
    private bool switching;
    private bool account_busy;
    private bool setting_up_profile;
    private bool setup_cancelled;
    private int setup_id;
    private AccountState? transfer_account;
    private Buffer? transfer_buffer;
    private bool transfer_cancelled;
    private PasswordPrompt? password_prompt;
    private uint shutdown_source;
    private const string TRANSFER_TAB = "__transfer";
    private bool forwarding;
    private bool applying_options;
    private bool running = true;
    private int status;

    private AccountState state_for (int id) {
        var state = accounts[id];
        if (state != null) return state;
        state = new AccountState (id);
        accounts[id] = state;
        state.view.input_history = input_history;
        var home = state.view.add_tab ("home", "Parla");
        home.closable = false;
        home.input_hint = "Type /help to explore";
        home.append ("""
#   ◈  Welcome to Parla
  Your conversations, at home in the terminal.

  Press `Ctrl-G` to open Contacts, pick a chat, and say hello.
  Use `/query NAME` or `/query ADDRESS` for a known contact.
  Run `/invite self` to share your invite link.
  Type `/help` to see all commands and keyboard shortcuts.

##   Activity
""");
        state.view.set_contacts ({});
        options.apply (state.view);
        state.view.quit_requested.connect (() => terminal.close ());
        state.view.submitted.connect ((buffer, text) => submit.begin (state, buffer, text));
        state.view.private_submission.connect ((buffer, text) => private_account_input (text));
        state.view.pasted.connect ((buffer, text) => paste (state, buffer, text));
        state.view.contact_activated.connect ((contact) => open_chat (state, contact.id, contact.name));
        state.view.contact_pin_requested.connect ((contact, pinned) => pin_chat.begin (state, contact, pinned));
        state.view.account_activated.connect ((id) => select_account.begin (state, id));
        state.view.message_selected.connect (() => update_status (state));
        state.view.input_cancelled.connect ((buffer) => {
            if (password_prompt != null && password_prompt.buffer == buffer) { clear_password_prompt (); return; }
            var history = state.histories[buffer.id];
            if (history == null) return;
            if (history.deletion != null) {
                if (history.deletion.saving) return;
                history.deletion = null;
                buffer.editor.clear ();
            } else if (history.edit != null) {
                if (history.edit.saving) return;
                history.edit = null;
                buffer.editor.clear ();
            } else {
                if (history.attachments.length == 0) return;
                history.attachments = {};
            }
            update_composer (history);
            completion.reset ();
            update_status (state);
        });
        state.view.message_selection_confirmed.connect ((buffer, action) => {
            if (action == "/edit") {
                begin_edit.begin (state, buffer);
            } else if (action == "/delete") {
                begin_delete.begin (state, buffer);
            } else if (action == "/copy") {
                copy_messages (state, buffer);
            } else if (action != "/select") {
                buffer.editor.clear ();
                buffer.editor.insert (action + " ");
            }
            update_status (state);
        });
        state.view.tab_changed.connect ((buffer) => {
            if (password_prompt != null && password_prompt.buffer != buffer) clear_password_prompt ();
            completion.reset ();
            if (buffer.id == "home") buffer.set_unread (0);
            state.view.set_info ("Chat information", state.histories.contains (buffer.id) ? "Loading…" : "Select a conversation");
            update_status (state);
            if (state == current) schedule_refresh ();
        });
        state.view.completion_requested.connect ((buffer, backwards) => {
            complete.begin (state, buffer, backwards);
        });
        state.view.option_changed.connect ((name, value) => {
            if (applying_options) return;
            try {
                options.change (name, value, false);
                if (options_source == 0) options_source = Timeout.add (200, () => {
                    options_source = 0;
                    try { options.save (); }
                    catch (Error e) { reply (state, "Cannot save preference: " + e.message); }
                    return Source.REMOVE;
                });
            }
            catch (Error e) { reply (state, "Cannot save preference: " + e.message); }
        });
        return state;
    }

    public int run () {
        current = state_for (0);
        activity (current, "Starting", "Connecting to Chatmail Core…");
        current.view.set_status ("Starting Chatmail Core…");
        try { terminal = new Session (current.view); }
        catch (Error e) { stderr.printf ("%s\n", e.message); return 1; }
        terminal.closed.connect (close_session);
        terminal.failed.connect ((message) => { status = 1; stderr.printf ("%s\n", message); });
        terminal.use_theme (options.theme ());
        start.begin ();
        if (running) loop.run ();
        running = false;
        if (shutdown_source != 0) Source.remove (shutdown_source);
        if (refresh_source != 0) Source.remove (refresh_source);
        if (options_source != 0) {
            Source.remove (options_source);
            try { options.save (); } catch (Error e) { stderr.printf ("%s\n", e.message); }
        }
        terminal.close ();
        core.rpc.stop ();
        return status;
    }

    private void close_session () {
        clear_password_prompt ();
        running = false;
        if (!account_busy && transfer_account == null) {
            loop.quit ();
            return;
        }
        shutdown_source = Timeout.add_seconds (5, () => {
            shutdown_source = 0;
            loop.quit ();
            return Source.REMOVE;
        });
        cancel_account_process.begin ((obj, result) => {
            try { cancel_account_process.end (result); }
            catch (Error e) { /* The core may already have disconnected. */ }
        });
    }

    private void finish_account_shutdown () {
        if (!running && !account_busy && transfer_account == null) loop.quit ();
    }

    private async void start () {
        try {
            yield core.start ();
            if (!running) return;
            core.rpc.disconnected.connect ((reason) => {
                if (!running) return;
                status = 1;
                terminal.close ();
                stderr.printf ("Disconnected: %s\n", reason);
            });
            string? description, notice;
            yield core.prepare_accounts (out description, out notice);
            if (!running) return;
            current = state_for (core.rpc.account_id);
            if (current.id > 0) {
                current.address = (yield core.rpc.get_account_address (current.id)) ?? "";
                yield load_self_name (current);
            }
            if (!running) return;
            terminal.set_view (current.view);
            activity (current, "Core", "Chatmail Core is ready.");
            if (current.id > 0)
                activity (current, "Account", "Signed in as " + current.address);
            else
                activity (current, "Welcome", "Use /account new to create a profile, or /account help for setup options.");
            if (description != null) activity (current, "Account", description);
            if (notice != null) activity (current, "Notice", notice, Style.ERROR, true);
            update_status (current);
            schedule_refresh ();
            events.begin ();
            yield load_connection (current);
            yield load_accounts ();
        } catch (Error e) {
            status = 1;
            terminal.close ();
            stderr.printf ("%s\n", e.message);
        }
    }

    private void update_status (AccountState state) {
        if (state.id <= 0) { state.view.set_status ("No configured account"); return; }
        var buffer = state.view.active_buffer;
        int64 unread = 0;
        foreach (var item in state.chats) unread += item.unread_count;
        string chat = buffer == null || !state.histories.contains (buffer.id) ? ("%d conversation%s · %" + int64.FORMAT + " unread").printf (state.chats.length, state.chats.length == 1 ? "" : "s", unread) :
            "%s (#%s) · %d unread".printf (buffer.title, buffer.id, buffer.unread_count);
        if (buffer != null && buffer.selected_message_count > 1) {
            chat = "%s #%s (%u messages) · %s".printf (state.view.selecting_messages ? "Selecting" : "Selected",
                buffer.selected_message_id, buffer.selected_message_count, chat);
        } else if (buffer != null && buffer.selected_message_id != "") {
            chat += (state.view.selecting_messages ? " · Selecting #" : " · Selected #") + buffer.selected_message_id;
        }
        var history = buffer == null ? null : state.histories[buffer.id];
        if (history != null && history.edit != null) {
            var edit = history.edit;
            string editing = "Loading edit… (Esc cancels)";
            if (edit.id != 0)
                editing = edit.saving ? "Saving edit #%d…".printf (edit.id) :
                    "Editing #%d (Enter updates, Esc cancels)".printf (edit.id);
            chat = editing + " · " + chat;
        }
        string connection = core.is_offline ? "Offline (paused)" : state.connection;
        state.view.set_status ("%s · Account %d %s · %s".printf (connection, state.id, state.address, chat));
    }

    private void update_display_name (AccountState state, string value) {
        string name = value.replace ("\n", " ").strip ();
        if (state.display_name == name) return;
        state.display_name = name;
        foreach (var history in state.histories.get_values ()) history.members = null;
        if (state == current) {
            completion.reset ();
            state.view.set_completion_hint ("");
        }
    }

    private async void load_self_name (AccountState state) {
        if (state.id <= 0 || state.name_command_pending) return;
        uint generation = ++state.name_generation;
        try {
            string name = (yield core.rpc.get_config ("displayname", state.id)) ?? "";
            if (running && generation == state.name_generation) update_display_name (state, name);
        } catch (Error e) {
            // A profile lookup failure should not prevent using the account.
        }
    }

    private async void name_command (AccountState state, string arg) throws Error {
        if (state.id <= 0) throw new IOError.NOT_INITIALIZED ("Select an account first");
        if (state.name_command_pending) throw new IOError.PENDING ("A profile name request is already in progress");
        state.name_command_pending = true;
        // An earlier refresh must not overwrite the result of this command.
        state.name_generation++;
        try {
            string name;
            if (arg == "") {
                name = (yield core.rpc.get_config ("displayname", state.id)) ?? "";
            } else {
                name = arg == "\"\"" ? "" : arg.replace ("\n", " ").strip ();
                yield core.rpc.batch_set_config ("displayname", name, state.id);
            }
            if (!running) return;
            update_display_name (state, name);
            if (state.display_name == "") {
                reply (state, arg == "" ? "Profile name is empty. Your messages show <me>." :
                    "Cleared the profile name. Your messages show <me>.");
            } else {
                reply (state, (arg == "" ? "Profile name = " : "Changed profile name to ") + state.display_name);
            }
            if (state == current) schedule_refresh ();
        } finally { state.name_command_pending = false; }
    }

    private void activity (AccountState state, string label, string text, Style style = Style.INFO, bool notify = false) {
        var home = state.view.add_tab ("home", "Parla");
        home.append_notice (new DateTime.now_local ().format (options.value ("time_format")), label, text, style);
        if (notify && (state != current || state.view.active_buffer != home))
            home.set_unread (home.unread_count + 1);
    }

    private async void load_connection (AccountState state) {
        if (state.id <= 0 || core.is_offline) return;
        try {
            int connectivity = yield core.rpc.get_connectivity (state.id);
            if (!running || core.is_offline) return;
            string connection = connectivity >= 4000 ? "Connected" : connectivity >= 3000 ? "Syncing" :
                connectivity >= 2000 ? "Connecting" : connectivity >= 1000 ? "Offline" : "Connection unknown";
            if (connection == state.connection) return;
            state.connection = connection;
            string detail = connectivity >= 4000 ? "Your conversations are up to date." :
                connectivity >= 3000 ? "Sending and syncing messages…" :
                connectivity >= 2000 ? "Reaching your mail server…" :
                connectivity >= 1000 ? "Not connected. Waiting for the connection to return." :
                "Waiting for connection information.";
            activity (state, connection, detail, connectivity >= 1000 && connectivity < 2000 ? Style.ERROR : Style.INFO);
            update_status (state);
        } catch (Error e) {
            if (running && !core.is_offline && state.connection != "Connection unknown") {
                state.connection = "Connection unknown";
                activity (state, "Connection", "Status unavailable: " + e.message, Style.ERROR);
                update_status (state);
            }
        }
    }

    private void report_unread (AccountState state) {
        int64 total = 0;
        int conversations = 0, shown = 0;
        var details = new StringBuilder ();
        bool changed = !state.unread_loaded, increased = false, notify = false;
        var counts = new HashTable<int, int> (direct_hash, direct_equal);
        foreach (var chat in state.chats) {
            if (chat.unread_count <= 0) continue;
            counts[chat.id] = chat.unread_count;
            total += chat.unread_count;
            conversations++;
            if (state.unread[chat.id] != chat.unread_count) changed = true;
            if (chat.unread_count > state.unread[chat.id]) {
                increased = true;
                if (state != current || state.view.active_buffer.id != chat.id.to_string ()) notify = true;
            }
            if (shown++ < 5) details.append_printf ("\n%s · %d unread · /join %d", chat_label (chat).replace ("\n", " "), chat.unread_count, chat.id);
        }
        if (counts.size () != state.unread.size ()) changed = true;
        bool first = !state.unread_loaded;
        state.unread_loaded = true;
        state.unread = counts;
        if (!changed) return;
        // Read receipts update the overview without creating a notification.
        if (total == 0) {
            activity (state, "Caught up", state.chats.length > 0
                ? "You're all caught up. No unread messages."
                : core.rpc.supports_address_contacts
                    ? "No conversations yet. Use /query ADDRESS to say hello."
                    : "No conversations yet. Use /invite self to share your invite link.");
        } else {
            if (conversations > 5) details.append_printf ("\n… and %d more. Use /list or Ctrl-G to see all.", conversations - 5);
            activity (state, first || !increased ? "Unread" : "New", ("%" + int64.FORMAT + " unread message%s in %d conversation%s.%s").printf (
                total, total == 1 ? "" : "s", conversations, conversations == 1 ? "" : "s", details.str), Style.CODE, notify && (!first || state != current));
        }
    }

    private void reply (AccountState state, string text) {
        var home = state.view.add_tab ("home", "Parla");
        home.append_text (text);
        if (state.view.active_buffer == home) state.view.scroll (-int.MAX);
        else home.set_unread (home.unread_count + 1);
    }

    private void open_chat (AccountState state, string id, owned string name) {
        foreach (var chat in state.chats) if (chat.id.to_string () == id) { name = chat_label (chat); break; }
        var buffer = state.view.add_tab (id, name, true);
        if (!state.histories.contains (id)) state.histories[id] = new History (buffer);
        state.view.select_tab (id);
        state.view.set_info ("Chat information", "Loading…");
        if (state == current) schedule_refresh ();
        update_status (state);
    }

    private void schedule_refresh () {
        if (!running || current.id <= 0) return;
        refresh_pending = true;
        if (refresh_source != 0 || refreshing) return;
        refresh_source = Timeout.add (100, () => {
            refresh_source = 0; refresh.begin (); return Source.REMOVE;
        });
    }

    private void show_contacts (AccountState state) {
        Parla.Terminal.Contact[] contacts = {};
        foreach (var chat in state.chats) {
            string label = chat_label (chat);
            ContactKind kind = label.has_prefix ("#") ? ContactKind.GROUP : label.has_prefix ("@") ? ContactKind.DIRECT : ContactKind.OTHER;
            string time = chat.timestamp > 0 && !chat.is_draft ? new DateTime.from_unix_local (chat.timestamp).format (options.value ("time_format")) : "";
            string preview = chat.last_message ?? "";
            if (chat.is_draft) preview = "Draft: " + preview;
            else if (chat.summary_prefix != null && chat.summary_prefix != "") preview = chat.summary_prefix + ": " + preview;
            contacts += new Parla.Terminal.Contact (chat.id.to_string (), chat_label (chat),
                chat.unread_count > 0 ? "(%d)".printf (chat.unread_count) : "", chat.unread_count,
                kind, chat.is_pinned, chat.timestamp, time, preview);
        }
        state.view.set_contacts (contacts);
    }

    private async void pin_chat (AccountState state, Parla.Terminal.Contact contact, bool pinned) {
        if (state.pinning.contains (contact.id)) return;
        state.pinning[contact.id] = true;
        try {
            yield core.rpc.set_chat_visibility_for (state.id, int.parse (contact.id), pinned ? "Pinned" : "Normal");
            if (!running) return;
            foreach (var chat in state.chats) if (chat.id.to_string () == contact.id) chat.is_pinned = pinned;
            show_contacts (state);
            if (state == current) schedule_refresh ();
        } catch (Error e) { if (running) reply (state, "Cannot change pin: " + e.message); }
        finally { state.pinning.remove (contact.id); }
    }

    private static string chat_label (ChatEntry chat) {
        string prefix = chat.kind == ChatKind.GROUP || chat.chat_type == "InBroadcast" || chat.chat_type == "Mailinglist" ? "#" :
            chat.kind == ChatKind.DIRECT ? "@" : "";
        return chat.name.has_prefix (prefix) ? chat.name : prefix + chat.name;
    }

    private async void load_chats (AccountState state) throws Error {
        var ids = yield core.rpc.get_chatlist_entries_for (state.id, null, RpcClient.GCL_NO_SPECIALS);
        if (!running || ids == null) return;
        var items = yield core.rpc.get_chatlist_items_by_entries_for (state.id, ids);
        if (!running || items == null) return;
        ChatEntry[] chats = {};
        for (uint i = 0; i < ids.get_length (); i++) {
            int id = (int) ids.get_int_element (i);
            var item = json_obj (items, id.to_string ());
            if (item != null) chats += RpcParsers.parse_chat_item (id, item);
        }
        state.chats = chats;
        show_contacts (state);
        report_unread (state);
    }

    private static string sender_nick (AccountState state, Message message) {
        return message.is_outgoing ? state.self_name : (message.sender_name ?? message.sender_address ?? "?");
    }

    private static string reaction_badges (GenericArray<MessageReaction>? reactions) {
        if (reactions == null || reactions.length == 0) return "";
        var badges = new StringBuilder (" [");
        for (int i = 0; i < reactions.length; i++) {
            if (i > 0) badges.append_c (' ');
            var reaction = reactions[i];
            badges.append (reaction.emoji);
            if (reaction.count > 1) badges.append_printf ("x%d", reaction.count);
        }
        return badges.append_c (']').str;
    }

    private void render_history (AccountState state, History history, Message[] messages, bool force = false) {
        string[] signatures = {};
        foreach (var message in messages)
            signatures += ("%d:%" + int64.FORMAT + ":%d:%s:%s:%s:%s:%s:%s:%s:%d:%s:%s:%s:%s:%s:%s").printf (message.id, message.timestamp, message.state,
                message.is_outgoing.to_string (), sender_nick (state, message), message.sender_address ?? "",
                message.text ?? "", message.file_name ?? "", message.file_path ?? "", message.reactions ?? "",
                message.quote_msg_id, message.quote_text ?? "", message.quote_sender_name ?? "",
                message.file_mime ?? "", message.has_local_file.to_string (),
                message.is_info.to_string (), message.is_forwarded.to_string ())
                + (history.polls[message.id] == null ? "" : ":" + history.polls[message.id].state.serial.to_string ());
        int year = new DateTime.now_local ().get_year ();
        bool prefix = !force && history.date_label_year == year && history.signatures.length <= signatures.length;
        for (int i = 0; prefix && i < history.signatures.length; i++)
            if (history.signatures[i] != signatures[i]) prefix = false;
        var buffer = history.buffer;
        int offset = buffer.scroll_offset;
        var selection = buffer.message_selection;
        int start = prefix ? history.signatures.length : 0;
        if (!prefix) buffer.clear ();
        DateTime? previous_date = null;
        for (int i = start - 1; i >= 0 && previous_date == null; i--) {
            if (messages[i].timestamp > 0) previous_date = new DateTime.from_unix_local (messages[i].timestamp);
        }
        for (int i = start; i < messages.length; i++) {
            var message = messages[i];
            var date = message.timestamp > 0 ? new DateTime.from_unix_local (message.timestamp) : null;
            if (date != null && !same_day (date, previous_date)) {
                buffer.append_separator (format_date_label (message.timestamp));
                previous_date = date;
            }
            string time = "";
            if (options.enabled ("timestamps"))
                time = !message.is_pending && date != null ? date.format (options.value ("time_format")) : "--:--";
            string nick = sender_nick (state, message);
            string label = "", uri = "";
            var poll = history.polls[message.id];
            bool show_poll = poll != null && poll.state.ready;
            if (message.has_file && !show_poll) {
                label = message.is_image_file () ? "[Image]" : "[File: %s]".printf (message.display_file_name ());
                if (message.has_local_file) {
                    uri = File.new_for_path (message.file_path).get_uri ();
                } else label += " (not downloaded)";
            }
            string? action = message.get_action_text ();
            string body = action ?? message.text ?? "";
            if (show_poll) {
                action = null;
                body = CliPoll.describe (poll, message.id, true) + (message.has_text ? "\n" + message.text : "");
            }
            if (message.quote_text != null && message.quote_text != "") {
                string quote = "> " + (message.quote_sender_name ?? "") + ": "
                    + message.quote_text.replace ("\n", " ");
                body = action != null ? body + "\n" + quote : quote + "\n" + body;
            }
            string suffix = (message.is_failed ? "[failed]" : "") + reaction_badges (message.reaction_details);
            buffer.append_message (time, nick, body, suffix,
                message.sender_address ?? nick, message.is_outgoing, !show_poll && options.enabled ("markdown"),
                options.enabled ("nick_colors"), options.value ("message_layout") == "compact",
                message.is_info ? "" : message.id.to_string (), label, uri, action != null);
        }
        if (!prefix) buffer.restore_message_selection (selection);
        if (!prefix && offset > 0 && state.view.active_buffer == buffer) state.view.scroll (offset);
        history.signatures = signatures;
        history.messages = messages;
        history.date_label_year = year;
    }

    private async void refresh () {
        refreshing = true;
        refresh_pending = false;
        var state = current;
        try {
            yield load_chats (state);
            if (!running) return;
            var buffer = state.view.active_buffer;
            if (buffer == null || !state.histories.contains (buffer.id)) return;
            var history = state.histories[buffer.id];
            int chat_id = int.parse (buffer.id);
            var entries = yield core.rpc.get_message_ids_for (state.id, chat_id);
            if (!running || entries == null) return;
            int[] ids = {};
            for (int i = int.max (0, (int) entries.get_length () - 100); i < entries.get_length (); i++)
                ids += (int) entries.get_int_element (i);
            var messages = yield core.rpc.get_parsed_messages_for (state.id, ids);
            if (!running) return;
            history.polls.foreach_remove ((id, poll) => !(id in ids));
            foreach (var msg in messages) {
                if (!msg.is_webxdc () || !msg.has_local_file || msg.download_state != "Done") {
                    history.polls.remove (msg.id);
                    continue;
                }
                try {
                    yield CliPoll.load (core.rpc, state.id, msg, history.polls);
                } catch (Error e) {
                    debug ("Loading poll: %s", e.message);
                }
                if (!running) return;
            }
            render_history (state, history, messages);
            if (state.view.info_visible) yield load_info (state, buffer);
            if (state == current && state.view.active_buffer == buffer) {
                int[] unread = {};
                foreach (var message in messages)
                    if (!message.is_outgoing && message.state < MessageState.IN_SEEN) unread += message.id;
                if (unread.length > 0) yield core.rpc.mark_seen_msgs_for (state.id, unread);
                if (!running || state != current || state.view.active_buffer != buffer) return;
                if (buffer.unread_count > 0) yield core.rpc.marknoticed_chat_for (state.id, chat_id);
                if (!running) return;
                foreach (var chat in state.chats) if (chat.id == chat_id) chat.unread_count = 0;
                show_contacts (state);
                report_unread (state);
                buffer.set_unread (0);
            }
        } catch (Error e) {
            if (running) reply (state, "Refresh failed: " + e.message);
        } finally {
            update_status (state);
            refreshing = false;
            if (refresh_pending) schedule_refresh ();
        }
    }

    private async void events () {
        while (running && core.rpc.is_connected) {
            try {
                var ev = yield core.rpc.get_next_event ();
                if (!running || ev == null) return;
                int account_id = (int) json_int (ev, "contextId");
                if (account_id <= 0) continue;
                var state = state_for (account_id);
                var detail = json_obj (ev, "event");
                if (detail == null) continue;
                switch (json_str (detail, "kind") ?? "") {
                case "ContactsChanged":
                    state.contact_names.remove_all ();
                    foreach (var history in state.histories.get_values ()) history.members = null;
                    yield load_self_name (state);
                    break;
                case "ChatModified":
                    foreach (var history in state.histories.get_values ()) history.members = null;
                    break;
                case "IncomingReaction":
                    activity (state, "Reaction", "New reaction in " + event_chat (state, detail) + ": " +
                        (json_str (detail, "reaction") ?? "") + event_join (detail), Style.ACCENT, true);
                    break;
                case "MsgFailed":
                    activity (state, "Failed", ("Message #%" + int64.FORMAT + " could not be sent to %s.%s").printf (
                        json_int (detail, "msgId"), event_chat (state, detail), event_join (detail)), Style.ERROR, true);
                    break;
                case "Warning": case "Error":
                    activity (state, json_str (detail, "kind"), json_str (detail, "msg") ??
                        json_str (detail, "message") ?? "Chatmail Core reported a problem.", Style.ERROR, true);
                    continue;
                case "IncomingMsg": case "IncomingMsgBunch": case "MsgsChanged": case "MsgsNoticed":
                case "ChatlistChanged": case "ChatlistItemChanged": case "ChatDeleted":
                case "MsgDelivered": case "MsgRead": case "MsgDeleted":
                case "WebxdcStatusUpdate": case "WebxdcInstanceDeleted":
                case "ChatEphemeralTimerModified": case "ReactionsChanged":
                    break;
                case "ConnectivityChanged":
                    yield load_connection (state);
                    continue;
                default: continue;
                }
                if (state == current) schedule_refresh ();
                else {
                    try { yield load_chats (state); }
                    catch (Error e) {
                        if (running) activity (state, "Error", "Cannot refresh conversations: " + e.message, Style.ERROR, true);
                    }
                }
            } catch (Error e) {
                if (running) activity (current, "Error", "Event stream: " + e.message, Style.ERROR, true);
                return;
            }
        }
    }

    private string event_chat (AccountState state, Json.Object detail) {
        int id = (int) json_int (detail, "chatId");
        foreach (var chat in state.chats) if (chat.id == id) return chat_label (chat);
        return "conversation #%d".printf (id);
    }

    private string event_join (Json.Object detail) {
        return (" · /join %" + int64.FORMAT).printf (json_int (detail, "chatId"));
    }

    private async void load_accounts () throws Error {
        var node = yield core.rpc.get_all_accounts ();
        if (node == null) return;
        int[] ids = {};
        var list = node.get_array ();
        for (uint i = 0; i < list.get_length (); i++) {
            int id = (int) json_int (list.get_object_element (i), "id");
            if (id > 0 && (yield core.rpc.is_configured (id))) ids += id;
        }
        account_ids = ids;
    }

    private async string load_info (AccountState state, Buffer buffer) throws Error {
        if (!state.histories.contains (buffer.id)) return "Select a conversation";
        var chat = yield core.rpc.get_full_chat_by_id_for (state.id, int.parse (buffer.id));
        if (chat == null) {
            if (state.view.active_buffer == buffer) state.view.set_info ("Chat information", "Unavailable");
            return "Chat information unavailable";
        }
        int64 timer = json_int (chat, "ephemeralTimer");
        int64 amount = timer;
        string unit = "second";
        if (timer > 0 && timer % 86400 == 0) { amount = timer / 86400; unit = "day"; }
        else if (timer > 0 && timer % 3600 == 0) { amount = timer / 3600; unit = "hour"; }
        else if (timer > 0 && timer % 60 == 0) { amount = timer / 60; unit = "minute"; }
        string expiry = timer <= 0 ? "Off" : ("%" + int64.FORMAT + " %s%s").printf (amount, unit, amount == 1 ? "" : "s");
        var text = new StringBuilder ();
        text.append_printf ("%s\n%s\n\nDisappearing messages\n%s\n\n%s\n",
            json_str (chat, "name") ?? buffer.title, json_str (chat, "chatType") ?? "Chat", expiry,
            json_bool (chat, "canSend") ? "Can send messages" : "Read-only");
        string[] members = {};
        if (chat.has_member ("contactIds")) {
            var ids = chat.get_array_member ("contactIds");
            text.append_printf ("\nMembers (%u)\n", ids.get_length ());
            for (uint i = 0; i < uint.min (ids.get_length (), 200); i++) {
                int id = (int) ids.get_int_element (i);
                string? name = id == 1 ? state.self_name : state.contact_names[id];
                if (name == null) {
                    var contact = yield core.rpc.get_contact_for (state.id, id);
                    if (!running) return "";
                    if (contact != null) {
                        name = json_str (contact, "displayName") ?? json_str (contact, "name") ?? json_str (contact, "address") ?? id.to_string ();
                        // Completion inserts trusted plain text, never control sequences.
                        name = new Parla.Terminal.Text.plain (name).wrap (80).get (0).plain_text ().strip ();
                        state.contact_names[id] = name;
                    }
                }
                if (name != null && name != "") { members += name; text.append (name + "\n"); }
            }
            if (ids.get_length () > 200) text.append ("… more members\n");
        }
        state.histories[buffer.id].members = members;
        if (state.view.active_buffer == buffer) state.view.set_info ("Chat information", text.str);
        return text.str;
    }

    private async void show_accounts (AccountState state, Buffer buffer) throws Error {
        yield load_accounts ();
        AccountChoice[] choices = {};
        foreach (int id in account_ids) {
            string address = (yield core.rpc.get_account_address (id)) ?? "";
            choices += new AccountChoice (id, address);
        }
        if (running && state == current && state.view.active_buffer == buffer && !switching)
            state.view.show_accounts ((owned) choices, state.id);
    }

    private async void select_account (AccountState state, int id) {
        try {
            yield switch_account (id.to_string ());
        } catch (Error e) {
            if (running) reply (state, "Error: " + e.message);
        }
    }

    private async void switch_account (string value) throws Error {
        if (account_busy) throw new IOError.PENDING ("An account operation is already in progress");
        if (switching) throw new IOError.PENDING ("An account switch is already in progress");
        switching = true;
        try {
            yield load_accounts ();
            int id = 0;
            if (value == "next" || value == "prev") {
                if (account_ids.length == 0) throw new IOError.NOT_FOUND ("No configured accounts");
                int index = -1;
                for (int i = 0; i < account_ids.length; i++) if (account_ids[i] == current.id) index = i;
                bool next = value == "next";
                if (index < 0) id = account_ids[next ? 0 : account_ids.length - 1];
                else id = account_ids[(index + (next ? 1 : account_ids.length - 1)) % account_ids.length];
            } else if (!int.try_parse (value, out id) || id <= 0)
                throw new IOError.INVALID_ARGUMENT ("Unknown account command. Use /account help.");
            if (!(id in account_ids)) throw new IOError.NOT_FOUND ("Account is not configured");
            yield activate_account (id);
        } finally { switching = false; }
    }

    private async void activate_account (int id) throws Error {
        if (id == current.id || !running) return;
        var target = state_for (id);
        if (id > 0) {
            target.address = (yield core.rpc.get_account_address (id)) ?? "";
            yield load_self_name (target);
            yield core.rpc.select_account (id);
        }
        if (!running) return;
        core.rpc.account_id = id;
        core.rpc.self_email = null;
        clear_password_prompt ();
        current = target;
        applying_options = true;
        options.apply (target.view);
        applying_options = false;
        input_history.reset ();
        completion.reset ();
        terminal.set_view (target.view);
        if (target.view.active_buffer.id == "home") target.view.active_buffer.set_unread (0);
        if (id > 0) activity (target, "Account", "Switched to " + target.address);
        update_status (target);
        schedule_refresh ();
        yield load_connection (target);
    }

    private static bool private_account_input (string text) {
        string[] words = text.strip ().down ().split (" ", 2);
        if (words.length != 2 || (words[0] != "/account" && words[0] != "/accounts")) return false;
        string arg = words[1].strip ();
        string[] parts = arg.split (" ", 2);
        if (parts.length != 2) return false;
        switch (parts[0]) {
        case "new": case "login": case "import": case "accept": return true;
        case "relay": return parts[1].strip ().has_prefix ("add ");
        default: return false;
        }
    }

    private static int profile_id (string value) throws Error {
        int id;
        if (!int.try_parse (value, out id) || id <= 0)
            throw new IOError.INVALID_ARGUMENT ("Enter a positive profile ID from /account list");
        return id;
    }

    private static string relay_link (string value, bool allow_login = false) throws Error {
        string lower = value.down ();
        if (lower.has_prefix ("dcaccount:") || (allow_login && lower.has_prefix ("dclogin:")))
            return value;
        if (Regex.match_simple ("\\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+\\z", lower))
            return build_chatmail_qr (lower);
        throw new IOError.INVALID_ARGUMENT ("Enter a relay domain or a Chatmail setup link");
    }

    private async void list_profiles (AccountState state) throws Error {
        var node = yield core.rpc.get_all_accounts ();
        if (node == null || node.get_node_type () != Json.NodeType.ARRAY)
            throw new IOError.INVALID_DATA ("Core did not return a list of profiles");
        var profiles = node.get_array ();
        if (profiles.get_length () == 0) {
            reply (state, "No profiles. Use /account new to create one.");
            return;
        }
        var list = new StringBuilder ("Profiles (* current):\n");
        for (uint i = 0; i < profiles.get_length (); i++) {
            int id = (int) json_int (profiles.get_object_element (i), "id");
            if (id <= 0) continue;
            bool configured = yield core.rpc.is_configured (id);
            string[] addresses = {};
            if (configured) addresses = yield core.rpc.get_account_addresses (id);
            list.append_printf ("%s%d  %s\n", id == state.id ? "* " : "  ", id,
                configured ? string.joinv (", ", addresses) : "Setup incomplete");
        }
        if (running) reply (state, list.str);
    }

    private async void remove_profile (string value) throws Error {
        string[] parts = value.split (" ", 2);
        int id = profile_id (parts[0]);
        if (parts.length != 2 || parts[1].strip () != "confirm")
            throw new IOError.INVALID_ARGUMENT ("This deletes the local profile, chats, and keys. Use /account remove %d confirm".printf (id));
        if (transfer_account != null && transfer_account.id == id)
            throw new IOError.PENDING ("Cancel the device transfer before removing its profile");
        var rpc = core.rpc;
        string[] addresses = {};
        if (core.settings.default_account_addr != "" && (yield rpc.is_configured (id)))
            addresses = yield rpc.get_account_addresses (id);
        yield rpc.remove_account (id);
        if (copied_messages != null && copied_messages.account_id == id) copied_messages = null;
        accounts.remove (id);
        foreach (var address in addresses) {
            if (address.down () == core.settings.default_account_addr.down ())
                core.settings.save_default_account_addr ("");
        }
        if (!running) return;
        if (current.id == id) yield activate_account (0);
        yield load_accounts ();
        if (current.id == 0 && account_ids.length > 0) yield activate_account (account_ids[0]);
        if (running) reply (current, "Removed profile %d.".printf (id));
    }

    private async string? qr_kind (int id, string link) throws Error {
        try {
            var qr = yield core.rpc.check_qr (id, link);
            return qr == null ? null : json_str (qr, "kind");
        } catch (Error e) {
            throw new IOError.INVALID_ARGUMENT ("Core could not read this QR link");
        }
    }

    private async void stop_account_process (int id) {
        try { yield core.rpc.stop_ongoing_process (id); }
        catch (Error e) { /* Cleanup can continue if the process has already ended. */ }
    }

    private async void cancel_account_process () throws Error {
        if (setting_up_profile) {
            setup_cancelled = true;
            if (setup_id > 0) yield stop_account_process (setup_id);
        }
        if (transfer_account != null && !transfer_cancelled) {
            transfer_cancelled = true;
            try { yield core.rpc.stop_ongoing_process (transfer_account.id); }
            catch (Error e) { transfer_cancelled = false; throw e; }
        }
    }

    private void check_setup_cancelled () throws Error {
        if (setup_cancelled || !running) throw new IOError.CANCELLED ("Account setup cancelled");
    }

    private async void create_profile (AccountState state, string action, string value,
                                       EnteredLoginParams? login = null) throws Error {
        if (transfer_account != null)
            throw new IOError.PENDING ("Finish or cancel the device transfer before setting up another profile");
        if (action != "new" && value == "" && login == null)
            throw new IOError.INVALID_ARGUMENT ("Usage: /account %s LINK".printf (action));
        string? link = null;
        if (value != "") {
            if (action == "new") link = relay_link (value);
            else link = value;
        }
        var rpc = core.rpc;
        int id = 0, chat = 0;
        setting_up_profile = true;
        setup_cancelled = false;
        reply (state, action == "import" ? "Receiving profile…" : "Setting up profile…");
        try {
            setup_id = id = yield rpc.add_account ();
            if (id <= 0) throw new IOError.FAILED ("Core did not create a profile");
            check_setup_cancelled ();
            if (action != "new" && login == null) {
                string? kind = yield qr_kind (id, link);
                check_setup_cancelled ();
                if (action == "login" && kind != "login")
                    throw new IOError.INVALID_ARGUMENT ("Enter the contents of a DCLOGIN QR code");
                if (action == "import" && kind != "backup2")
                    throw new IOError.INVALID_ARGUMENT ("Enter a second-device transfer link from a compatible Chatmail client");
                if (action == "accept" && !is_contact_or_chat_invite (kind))
                    throw new IOError.INVALID_ARGUMENT ("This link does not invite you to a contact, group, or broadcast");
            }
            try {
                if (login != null) yield rpc.add_or_update_transport (id, login);
                else if (action == "import") yield rpc.get_backup (id, link);
                else yield initialize_profile_transports (rpc, id, link);
                check_setup_cancelled ();
                if (action == "accept") chat = yield rpc.secure_join (id, link);
            } catch (Error e) {
                check_setup_cancelled ();
                if (login != null)
                    throw new IOError.FAILED ("Email setup failed. Check the email address, app password, and provider settings.");
                if (link != null && value.contains (":"))
                    throw new IOError.FAILED ("Core could not complete profile setup with this link");
                throw e;
            }
            check_setup_cancelled ();
            if (!(yield rpc.is_configured (id))) throw new IOError.FAILED ("Core left the new profile unconfigured");
            check_setup_cancelled ();
        } catch (Error e) {
            if (id > 0) {
                try { yield rpc.remove_account (id); }
                catch (Error cleanup) {
                    if (running) reply (state, "Could not remove unfinished profile %d. Use /account list to review it.".printf (id));
                }
                accounts.remove (id);
            }
            throw e;
        } finally {
            setup_id = 0;
            setting_up_profile = false;
        }

        yield load_accounts ();
        yield activate_account (id);
        if (!running) return;
        reply (current, "Profile %d is ready.".printf (id));
        if (core.is_offline) yield rpc.stop_io (id);
        else yield core.start_io ();
        if (running && chat > 0) open_chat (current, chat.to_string (), "Invitation");
    }

    private void prompt_for_password (Buffer buffer, string address, bool add_relay) throws Error {
        if (!Regex.match_simple ("\\A[^@\\s:]+@[^@\\s:]+\\z", address))
            throw new IOError.INVALID_ARGUMENT ("Enter an email address");
        clear_password_prompt ();
        password_prompt = new PasswordPrompt (buffer, address, add_relay);
        buffer.secret_input = true;
        buffer.input_hint = "Password for %s (Esc cancels)".printf (address);
    }

    private void clear_password_prompt () {
        if (password_prompt == null) return;
        var buffer = password_prompt.buffer;
        buffer.editor.clear ();
        buffer.input_hint = password_prompt.previous_hint;
        buffer.secret_input = false;
        password_prompt = null;
    }

    private async void email_login (AccountState state, PasswordPrompt prompt, string password) throws Error {
        if (account_busy || switching || core.changing_io)
            throw new IOError.PENDING ("An account operation is already in progress");
        if (password.contains ("\n")) throw new IOError.INVALID_ARGUMENT ("Enter a single-line password");
        var rpc = core.rpc;
        account_busy = true;
        try {
            var params = new EnteredLoginParams ();
            params.addr = prompt.address;
            if (prompt.add_relay) {
                if (transfer_account == state) throw new IOError.PENDING ("Cancel the device transfer before changing its relays");
                var transports = yield rpc.list_transports (state.id);
                if (transports != null && transports.get_node_type () == Json.NodeType.ARRAY) {
                    var entries = transports.get_array ();
                    for (uint i = 0; i < entries.get_length (); i++) {
                        var entry = entries.get_object_element (i);
                        if ((json_str (entry, "addr") ?? "").down () != prompt.address.down ()) continue;
                        params = EnteredLoginParams.from_json (entry);
                        break;
                    }
                }
            }
            params.password = password;
            if (prompt.add_relay) {
                try { yield rpc.add_or_update_transport (state.id, params); }
                catch (Error e) { throw new IOError.FAILED ("Email relay login failed. Check the app password and provider settings."); }
                if (core.is_offline) yield rpc.stop_io (state.id);
                state.address = (yield rpc.get_account_address (state.id)) ?? "";
                if (running) { update_status (state); reply (state, "Email relay saved."); }
            } else yield create_profile (state, "login", "", params);
        } finally {
            account_busy = false;
            finish_account_shutdown ();
        }
    }

    private async void accept_invite (AccountState state, string link) throws Error {
        if (link == "") throw new IOError.INVALID_ARGUMENT ("Usage: /account accept LINK");
        if (!is_contact_or_chat_invite (yield qr_kind (state.id, link)))
            throw new IOError.INVALID_ARGUMENT ("This link does not invite you to a contact, group, or broadcast");
        int chat;
        try { chat = yield core.rpc.secure_join (state.id, link); }
        catch (Error e) { throw new IOError.FAILED ("Core could not accept this invitation"); }
        if (running && chat > 0) open_chat (state, chat.to_string (), "Invitation");
    }

    private async void manage_relays (AccountState state, string value) throws Error {
        if (transfer_account == state && value != "" && value != "list")
            throw new IOError.PENDING ("Cancel the device transfer before changing its relays");
        var rpc = core.rpc;
        string[] parts = value.split (" ", 2);
        string arg = parts.length > 1 ? parts[1].strip () : "";
        string removed_address = "";
        switch (parts[0]) {
        case "": case "list":
            if (arg != "") break;
            var addresses = yield rpc.get_account_addresses (state.id);
            if (running) reply (state, addresses.length == 0 ? "No relays configured." :
                "Profile relays:\n" + string.joinv ("\n", addresses));
            return;
        case "add":
            string link = relay_link (arg, true);
            try { yield rpc.add_transport_from_qr (state.id, link); }
            catch (Error e) {
                if (arg.contains (":")) throw new IOError.FAILED ("Core could not add a relay with this link");
                throw e;
            }
            if (core.is_offline) yield rpc.stop_io (state.id);
            if (running) reply (state, "Relay added.");
            break;
        case "remove":
            string[] removal = arg.split (" ", 2);
            if (removal[0] == "" || removal.length != 2 || removal[1].strip () != "confirm")
                throw new IOError.INVALID_ARGUMENT ("This stops mail at that address. Use /account relay remove ADDRESS confirm");
            removed_address = removal[0];
            yield rpc.delete_transport (state.id, removed_address);
            if (core.is_offline) yield rpc.stop_io (state.id);
            if (running) reply (state, "Removed relay " + removal[0] + ".");
            break;
        default: throw new IOError.INVALID_ARGUMENT ("Use /account relay [list|add|login|remove]. See /account help.");
        }
        if (running) {
            state.address = (yield rpc.get_account_address (state.id)) ?? "";
            if (removed_address != "" && core.settings.default_account_addr.down () == removed_address.down ())
                core.settings.save_default_account_addr (state.address);
            update_status (state);
        }
    }

    private async void show_profile_info (AccountState state) throws Error {
        var addresses = yield core.rpc.get_account_addresses (state.id);
        string name = (yield core.rpc.get_config ("displayname", state.id)) ?? "";
        string about = (yield core.rpc.get_config ("selfstatus", state.id)) ?? "";
        bool is_default = false;
        foreach (var address in addresses) {
            if (address.down () == core.settings.default_account_addr.down ()) is_default = true;
        }
        if (running) reply (state, "Profile %d%s\nName: %s\nStatus: %s\nRelays: %s".printf (
            state.id, is_default ? " (startup default)" : "", name, about, string.joinv (", ", addresses)));
    }

    private async void set_default_profile (AccountState state, int id) throws Error {
        if (!(yield core.rpc.is_configured (id))) throw new IOError.NOT_FOUND ("Profile is not configured");
        var address = yield core.rpc.get_account_address (id);
        if (address == null) throw new IOError.NOT_FOUND ("Profile has no relay address");
        core.settings.save_default_account_addr (address);
        if (running) reply (state, "Profile %d will open on startup.".printf (id));
    }

    private async void set_profile_field (AccountState state, string field, string arg) throws Error {
        string key = field == "status" ? "selfstatus" : "selfavatar";
        if (arg == "") {
            string value = (yield core.rpc.get_config (key, state.id)) ?? "";
            if (running) reply (state, value == "" ? "Profile " + field + " is empty." : value);
            return;
        }
        string? value;
        if (field == "status") value = arg == "\"\"" ? "" : arg.replace ("\n", " ");
        else if (arg == "clear") value = null;
        else {
            value = File.new_for_commandline_arg (arg).get_path ();
            if (value == null || !FileUtils.test (value, FileTest.IS_REGULAR))
                throw new IOError.NOT_FOUND ("Enter the path to a local image file");
        }
        yield core.rpc.set_config (state.id, key, value);
        if (running) reply (state, "Updated profile " + field + ".");
    }

    private async void account_command (AccountState state, Buffer buffer, string value) throws Error {
        if (value == "help") { reply (state, ACCOUNT_HELP); return; }
        if (value == "cancel") {
            if (!setting_up_profile && transfer_account == null)
                throw new IOError.NOT_FOUND ("No account setup or transfer to cancel");
            yield cancel_account_process ();
            return;
        }
        if (!core.rpc.is_connected) throw new IOError.NOT_CONNECTED ("Chatmail Core is still connecting");
        if (account_busy || switching || core.changing_io)
            throw new IOError.PENDING ("An account operation is already in progress");
        if (value == "") { yield show_accounts (state, buffer); return; }
        string[] parts = value.split (" ", 2);
        string action = parts[0].down ();
        int id;
        if (int.try_parse (value, out id) || value == "next" || value == "prev") {
            yield switch_account (value);
            return;
        }
        string arg = parts.length > 1 ? parts[1].strip () : "";
        account_busy = true;
        try {
            switch (action) {
            case "list": yield list_profiles (state); return;
            case "login":
                if (!arg.down ().has_prefix ("dclogin:") && arg.contains ("@")) {
                    prompt_for_password (buffer, arg, false);
                    return;
                }
                yield create_profile (state, action, arg);
                return;
            case "new": case "import": yield create_profile (state, action, arg); return;
            case "remove": yield remove_profile (arg); return;
            case "accept":
                if (state.id > 0) yield accept_invite (state, arg);
                else yield create_profile (state, action, arg);
                return;
            }
            if (state.id <= 0 && !(action == "default" && arg != ""))
                throw new IOError.NOT_INITIALIZED ("Select an account first. Use /account new to create one.");
            switch (action) {
            case "info": yield show_profile_info (state); break;
            case "name": yield name_command (state, arg); break;
            case "status": case "avatar": yield set_profile_field (state, action, arg); break;
            case "default": yield set_default_profile (state, arg == "" ? state.id : profile_id (arg)); break;
            case "relay":
                if (arg.has_prefix ("login ")) prompt_for_password (buffer, arg.substring (6).strip (), true);
                else yield manage_relays (state, arg);
                break;
            case "invite": yield account_invite (state, arg); break;
            case "transfer":
                if (arg != "") throw new IOError.INVALID_ARGUMENT ("Usage: /account transfer");
                yield show_transfer (state);
                break;
            default: throw new IOError.INVALID_ARGUMENT ("Unknown account command. Use /account help.");
            }
        } finally {
            account_busy = false;
            finish_account_shutdown ();
        }
    }

    private async ChatEntry find_chat (AccountState state, string value) throws Error {
        if (state.id <= 0) throw new IOError.NOT_INITIALIZED ("Select an account first");
        if (value == "") throw new IOError.NOT_FOUND ("Unknown chat. Use /list");
        if (state.chats.length == 0) yield load_chats (state);
        ChatEntry? found = null;
        int best_rank = 0;
        bool ambiguous = false;
        string folded = value.casefold ();
        foreach (var chat in state.chats) {
            if (chat.id.to_string () == value) return chat;
            string label = chat_label (chat).casefold (), name = chat.name.casefold ();
            int rank;
            if (name == folded || label == folded) rank = 2;
            else if (name.has_prefix (folded) || label.has_prefix (folded)) rank = 1;
            else continue;
            if (rank < best_rank) continue;
            ambiguous = rank == best_rank;
            best_rank = rank;
            found = chat;
        }
        if (ambiguous) throw new IOError.INVALID_ARGUMENT ("Ambiguous chat name. Use its ID from /list");
        if (found == null) throw new IOError.NOT_FOUND ("Unknown chat. Use /list");
        return found;
    }

    private async void query (AccountState state, string value) throws Error {
        if (value == "") throw new IOError.INVALID_ARGUMENT ("Usage: /query NAME|ADDRESS|ID");
        string address = value.has_prefix ("@") ? value.substring (1) : value;
        if (address.contains ("@") && !address.contains (" ")) {
            yield query_contact (state, value);
            return;
        }
        try {
            var target = yield find_chat (state, value);
            open_chat (state, target.id.to_string (), target.name);
        } catch (IOError.NOT_FOUND e) {
            int chat_id;
            // Explicit group names and IDs refer only to existing conversations.
            if (value.has_prefix ("#") || int.try_parse (value, out chat_id)) throw e;
            yield query_contact (state, value);
        }
    }

    private async void query_contact (AccountState state, owned string value) throws Error {
        if (state.id <= 0) throw new IOError.NOT_INITIALIZED ("Select an account first");
        if (value.has_prefix ("@")) value = value.substring (1);
        if (value == "") throw new IOError.INVALID_ARGUMENT ("Usage: /query NAME|ADDRESS|ID");
        int contact_id = 0;
        if (value.contains ("@") && !value.contains (" ")) {
            contact_id = yield core.rpc.get_or_create_contact_for (state.id, value);
        } else {
            var ids = yield core.rpc.get_contact_ids_for (state.id, value);
            int exact = 0, partial = 0, matches = 0, exact_matches = 0;
            if (ids != null) for (uint i = 0; i < ids.get_length (); i++) {
                int id = (int) ids.get_int_element (i);
                var contact = yield core.rpc.get_contact_for (state.id, id);
                if (contact == null) continue;
                string name = json_str (contact, "displayName") ?? json_str (contact, "name") ?? "";
                if (name.casefold () == value.casefold ()) { exact = id; exact_matches++; }
                partial = id; matches++;
            }
            if (exact_matches > 1 || (exact_matches == 0 && matches > 1))
                throw new IOError.INVALID_ARGUMENT ("Ambiguous contact name; use an address");
            contact_id = exact_matches == 1 ? exact : matches == 1 ? partial : 0;
        }
        if (contact_id <= 0) throw new IOError.NOT_FOUND (core.rpc.supports_address_contacts
            ? "Contact not found; use an address to add one"
            : "Contact not found. Use /invite self to share your invite link.");
        var contact = yield core.rpc.get_contact_for (state.id, contact_id);
        int chat_id = yield core.rpc.get_or_create_chat_by_contact_for (state.id, contact_id);
        if (!running) return;
        if (chat_id <= 0) throw new IOError.FAILED ("Cannot open this contact's chat");
        string name = contact == null ? value : json_str (contact, "displayName") ?? json_str (contact, "name") ?? value;
        open_chat (state, chat_id.to_string (), name.has_prefix ("@") ? name : "@" + name);
    }

    private async void invite (AccountState state, Buffer buffer, string arg) throws Error {
        if (state.id <= 0) throw new IOError.NOT_INITIALIZED ("Select an account first");
        if (arg != "" && arg != "self") throw new IOError.INVALID_ARGUMENT ("Usage: /invite [self]");
        int chat_id = 0;
        if (arg != "self" && state.histories.contains (buffer.id)) {
            var chat = yield core.rpc.get_full_chat_by_id_for (state.id, int.parse (buffer.id));
            string kind = chat == null ? "" : json_str (chat, "chatType") ?? "";
            if (kind == "Group" || kind == "Broadcast" || kind == "OutBroadcast") chat_id = int.parse (buffer.id);
        }
        if (chat_id == 0) { yield account_invite (state, ""); return; }
        string link = yield core.rpc.get_chat_securejoin_qr_code (state.id, chat_id);
        if (!running) return;
        reply (state, "Chat invite:\n" + link);
        yield show_qr (state, link);
    }

    private async void show_qr (AccountState state, string link, Buffer? transfer = null) throws Error {
        string? svg = yield core.rpc.create_qr_svg (link, state.id, transfer != null);
        if (svg == null || !running || (transfer != null && transfer_buffer != transfer)) return;
        int columns, rows;
        string qr = CliQr.render (svg, out columns, out rows);
        string caption = "QR code (%d columns × %d rows; enlarge the terminal if needed):".printf (columns, rows);
        if (transfer == null) reply (state, caption); else transfer.append_text (caption);
        var destination = transfer ?? state.view.add_tab ("home", "Parla");
        destination.append_block (qr, columns, Style.QR);
        if (state.view.active_buffer == destination) state.view.scroll (-int.MAX);
    }

    private async void account_invite (AccountState state, string arg) throws Error {
        if (arg != "" && arg != "new" && arg != "revoke" && arg != "restore")
            throw new IOError.INVALID_ARGUMENT ("Usage: /account invite [new|revoke|restore]");
        var rpc = core.rpc;
        string? link = state.contact_invite;
        if (arg == "restore" && link == null)
            throw new IOError.NOT_FOUND ("No invite from this session to restore. Use /account invite to show a new one.");
        if (state.invite_pending) throw new IOError.PENDING ("An invite operation is already in progress");
        state.invite_pending = true;
        try {
            // Core issues a fresh authentication token on each request. Keep
            // the displayed link so revoke/restore works on the same token.
            if (link == null || arg == "new") state.contact_invite = link = yield rpc.get_chat_securejoin_qr_code (state.id);
            string? kind = yield qr_kind (state.id, link);
            if (arg == "" || arg == "new") {
                if (!running) return;
                if (kind == "reviveVerifyContact") { reply (state, "Contact invite revoked. Use /account invite restore."); return; }
                reply (state, "Your contact invite:\n" + link);
                yield show_qr (state, link);
                return;
            }
            string action = arg == "revoke" ? "withdrawVerifyContact" : "reviveVerifyContact";
            if (kind == action) yield rpc.set_config_from_qr (state.id, link);
            else if (kind != "withdrawVerifyContact" && kind != "reviveVerifyContact")
                throw new IOError.INVALID_DATA ("Core did not recognize this profile's invite");
            if (running) reply (state, arg == "revoke" ? "Contact invite revoked." : "Contact invite restored. Use /account invite to show it.");
        } finally {
            state.invite_pending = false;
        }
    }

    private async void show_transfer (AccountState state) throws Error {
        if (transfer_account != null) throw new IOError.PENDING ("A device transfer is already in progress");
        var rpc = core.rpc;
        transfer_account = state;
        transfer_cancelled = false;
        var tab = state.view.add_tab (TRANSFER_TAB, "Device transfer");
        transfer_buffer = tab;
        tab.closable = false;
        tab.append_text ("Preparing profile for transfer…\nUse /account cancel to close this code.");
        state.view.select_tab (TRANSFER_TAB);
        rpc.provide_backup.begin (state.id, (obj, result) => {
            string message;
            try {
                rpc.provide_backup.end (result);
                message = "Profile transfer complete.";
            } catch (Error e) { message = "Profile transfer failed: " + e.message; }
            if (transfer_cancelled) message = "Profile transfer cancelled.";
            transfer_account = null;
            transfer_buffer = null;
            tab.clear ();
            tab.editor.clear ();
            tab.closable = true;
            if (state.view.active_buffer == tab) state.view.select_tab ("home");
            state.view.close_tab (TRANSFER_TAB);
            if (running) reply (state, message);
            finish_account_shutdown ();
        });
        string link;
        try { link = yield rpc.get_backup_qr (state.id); }
        catch (Error e) {
            if (!running || transfer_buffer != tab || transfer_cancelled) return;
            yield cancel_account_process ();
            throw e;
        }
        if (!running || transfer_buffer != tab || transfer_cancelled) return;
        tab.clear ();
        tab.append_text ("Scan this code on the second device, or paste the link in /account import.\n" + link);
        yield show_qr (state, link, tab);
    }

    private async Message message_target (AccountState state, Buffer buffer, string arg,
                                         out string text) throws Error {
        text = arg;
        if (state.id <= 0 || !state.histories.contains (buffer.id))
            throw new IOError.NOT_INITIALIZED ("Open a conversation first");
        int chat_id = int.parse (buffer.id), id = 0;
        string sender = "";
        string[] parts = arg.split (" ", 2);
        if (arg.has_prefix ("#") && int.try_parse (parts[0].substring (1), out id) && id > 0) {
            text = parts.length > 1 ? parts[1].strip () : "";
        } else if (arg.has_prefix ("@")) {
            sender = parts[0].substring (1);
            text = parts.length > 1 ? parts[1].strip () : "";
            // A member's display name can contain spaces: choose the longest match.
            var history = state.histories[buffer.id];
            string rest = arg.substring (1);
            string folded_rest = rest.casefold ();
            string[] names = { state.self_name };
            foreach (var message in history.messages)
                if (message.sender_name != null) names += message.sender_name;
            foreach (var name in names) {
                if (!folded_rest.has_prefix (name.casefold () + " ")) continue;
                string[] words = rest.split (" ", name.split (" ").length + 1);
                string candidate = string.joinv (" ", words[0:words.length - 1]);
                if (candidate.length <= sender.length) continue;
                sender = candidate;
                text = words[words.length - 1].strip ();
            }
            if (sender == "") throw new IOError.INVALID_ARGUMENT ("Specify a sender after @");
            id = 0;
        } else {
            id = int.parse (buffer.selected_message_id);
        }
        if (id > 0) {
            var message = yield core.rpc.fetch_message_for (state.id, id);
            if (message == null || message.id != id || message.chat_id != chat_id)
                throw new IOError.NOT_FOUND ("Selected message is not available in this chat");
            return message;
        }
        string sender_key = sender.casefold ();
        string self_key = state.self_name.casefold ();
        var ids = yield core.rpc.get_message_ids_for (state.id, chat_id);
        // Search newest first in bounded batches, including older messages not in scrollback.
        for (int end = ids == null ? 0 : (int) ids.get_length (); end > 0;) {
            int begin = int.max (0, end - 100);
            int[] batch = {};
            for (int i = begin; i < end; i++) batch += (int) ids.get_int_element (i);
            var messages = yield core.rpc.get_parsed_messages_for (state.id, batch);
            for (int i = messages.length - 1; i >= 0; i--) {
                var message = messages[i];
                if (message.chat_id != chat_id || message.is_info) continue;
                if (sender_key == "") {
                    if (!message.is_outgoing) return message;
                } else if (sender_key == "me") {
                    if (message.is_outgoing) return message;
                } else if ((message.is_outgoing && sender_key == self_key) ||
                    (message.sender_name ?? "").casefold () == sender_key ||
                    (message.sender_address ?? "").casefold () == sender_key) return message;
            }
            end = begin;
        }
        throw new IOError.NOT_FOUND (
            sender == "" ? "No incoming message in this chat" : "No message from @" + sender);
    }

    private async void begin_edit (AccountState state, Buffer buffer) {
        var history = state.histories[buffer.id];
        int id = int.parse (buffer.selected_message_id);
        if (history == null || id <= 0) return;
        var edit = new MessageEdit ();
        history.edit = edit;
        update_composer (history);
        update_status (state);
        try {
            var message = yield core.rpc.fetch_message_for (state.id, id);
            if (!running || history.edit != edit) return;
            if (message == null || message.id != id || message.chat_id != int.parse (buffer.id))
                throw new IOError.NOT_FOUND ("Selected message is not available in this chat");
            if (!message.can_edit_text) throw new IOError.INVALID_ARGUMENT ("Selected message cannot be edited");
            if (buffer.editor.text != "") throw new IOError.PENDING ("Input changed while loading the message; run /edit again");
            edit.id = message.id;
            buffer.editor.insert (message.text);
        } catch (Error e) {
            if (history.edit != edit) return;
            history.edit = null;
            if (running) reply (state, "Error: " + e.message);
        } finally {
            update_composer (history);
            update_status (state);
        }
    }

    private async void save_edit (AccountState state, History history, string text) throws Error {
        var edit = history.edit;
        if (edit.id == 0 || edit.saving) throw new IOError.PENDING ("An edit is still in progress");
        edit.saving = true;
        update_status (state);
        try {
            yield core.rpc.send_edit_request_for (state.id, edit.id, outgoing_text (core, text));
            history.edit = null;
            if (!running) return;
            if (history.buffer.selected_message_count == 1 && history.buffer.selected_message_id == edit.id.to_string ())
                history.buffer.select_message ("");
            reply (state, "Updated #%d".printf (edit.id));
            if (state == current) schedule_refresh ();
        } finally {
            edit.saving = false;
            update_composer (history);
            update_status (state);
        }
    }

    private async void poll_command (AccountState state, History? history, string command, string arg) throws Error {
        if (state.id <= 0 || history == null) throw new IOError.NOT_INITIALIZED ("Open a conversation first");
        if (history.poll_busy) throw new IOError.PENDING ("A poll update is still in progress");
        int chat_id = int.parse (history.buffer.id);
        history.poll_busy = true;
        try {
            if (command == "/poll") {
                int id = yield PollSession.send_new (core.rpc, state.id, chat_id, CliPoll.draft (arg));
                if (running) reply (state, "Sent poll #%d".printf (id));
            } else {
                string[] parts = arg.split (" ", 2);
                int id;
                string choices = arg;
                if (arg.has_prefix ("#")) {
                    id = positive_id (parts[0].substring (1));
                    choices = parts.length > 1 ? parts[1].strip () : "";
                } else if (history.buffer.selected_message_count == 1) {
                    id = positive_id (history.buffer.selected_message_id);
                } else {
                    throw new IOError.INVALID_ARGUMENT ("Select a poll or specify its #ID");
                }
                string result = yield CliPoll.action (core.rpc, state.id, chat_id, command.substring (1),
                    id, choices, state.display_name);
                if (running) reply (state, result);
            }
            if (running && state == current) schedule_refresh ();
        } finally {
            history.poll_busy = false;
        }
    }

    private async void message_action (AccountState state, Buffer buffer, string command, string arg) throws Error {
        if (arg == "" && (command == "/reply" || command == "/react")) {
            if (!state.histories.contains (buffer.id) || !state.view.begin_message_selection (command))
                throw new IOError.NOT_FOUND ("No messages to select in this chat");
            return;
        }
        string text;
        var message = yield message_target (state, buffer, arg, out text);
        if (!running) return;
        if (command == "/reply") {
            if (text == "") throw new IOError.INVALID_ARGUMENT ("Usage: /reply [@USER|#ID] TEXT");
            yield core.rpc.send_msg_for (state.id, int.parse (buffer.id), outgoing_text (core, text),
                                         null, null, message.id);
            if (!running) return;
            if (buffer.selected_message_count == 1 && buffer.selected_message_id == message.id.to_string ())
                buffer.select_message ("");
            reply (state, "Replied to #%d".printf (message.id));
            update_status (state);
        } else {
            if (state.reacting.contains (message.id)) throw new IOError.PENDING ("A reaction update is still in progress");
            state.reacting[message.id] = true;
            try {
                var reactions = yield core.rpc.get_message_reactions_for (state.id, message.id);
                RpcParsers.parse_reactions (reactions, message);
                string[] wanted = text == "" ? new string[] {} : text.split (" ");
                if (command == "/react" && wanted.length == 0) throw new IOError.INVALID_ARGUMENT ("Usage: /react [#ID] EMOJI");
                string[] mine = {};
                if (message.my_reactions != null) foreach (var emoji in message.my_reactions.split (",")) {
                    bool remove = command == "/unreact" && (text == "" || emoji in wanted);
                    if (!remove && emoji != "") mine += emoji;
                }
                if (command == "/react") foreach (var emoji in wanted)
                    if (emoji != "" && !(emoji in mine)) mine += emoji;
                yield core.rpc.send_reaction_for (state.id, message.id, mine);
                if (running) reply (state, "Updated reactions on #%d".printf (message.id));
            } finally { state.reacting.remove (message.id); }
        }
        if (running && state == current) schedule_refresh ();
    }

    private MessageBatch selected_messages (AccountState state, Buffer buffer) throws Error {
        if (!state.histories.contains (buffer.id))
            throw new IOError.NOT_INITIALIZED ("Open a conversation first");
        int[] ids = {};
        foreach (var id in buffer.get_selected_message_ids ()) ids += int.parse (id);
        if (ids.length == 0)
            throw new IOError.INVALID_ARGUMENT ("Select messages first with the mouse or /select");
        return new MessageBatch (state.id, int.parse (buffer.id), (owned) ids);
    }

    private void copy_messages (AccountState state, Buffer buffer) {
        try {
            var batch = selected_messages (state, buffer);
            copied_messages = batch;
            reply (state, "Copied %d message%s. Open a destination chat and use /paste to forward.".printf (
                batch.ids.length, batch.ids.length == 1 ? "" : "s"));
        } catch (Error e) {
            reply (state, "Error: " + e.message);
        }
    }

    private async void begin_delete (AccountState state, Buffer buffer) {
        var history = state.histories[buffer.id];
        if (history == null) return;
        try {
            var deletion = new MessageDelete (selected_messages (state, buffer));
            history.deletion = deletion;
            update_composer (history);
            try {
                deletion.allow_everyone = yield core.rpc.can_delete_messages_for_everyone_for (
                    state.id, deletion.batch.ids);
            } catch (Error e) {
                if (running && history.deletion == deletion)
                    reply (state, "Could not check whether you can delete for everyone: " + e.message);
            }
            if (!running || history.deletion != deletion) return;
            deletion.checking = false;
            update_composer (history);
        } catch (Error e) {
            if (running) reply (state, "Error: " + e.message);
        }
    }

    private async void save_delete (AccountState state, History history, string scope) throws Error {
        var deletion = history.deletion;
        if (deletion.checking || deletion.saving) throw new IOError.PENDING ("A deletion request is in progress");
        if (scope != "me" && (scope != "everyone" || !deletion.allow_everyone))
            throw new IOError.INVALID_ARGUMENT (deletion.allow_everyone ? "Enter me or everyone" : "Enter me to delete locally");
        var buffer = history.buffer;
        var ids = deletion.batch.ids;
        var selected = buffer.get_selected_message_ids ();
        bool unchanged = ids.length == selected.length;
        for (int i = 0; unchanged && i < ids.length; i++) unchanged = ids[i].to_string () == selected[i];
        if (!unchanged) {
            history.deletion = null;
            update_composer (history);
            reply (state, "Selection changed. Run /delete again.");
            return;
        }
        deletion.saving = true;
        update_composer (history);
        try {
            if (scope == "everyone") yield core.rpc.delete_messages_for_all_for (state.id, ids);
            else yield core.rpc.delete_messages_for (state.id, ids);
            history.deletion = null;
            if (!running) return;
            reply (state, "Deleted %d message%s for %s".printf (ids.length, ids.length == 1 ? "" : "s",
                scope == "everyone" ? "everyone" : "you"));
            if (state == current) schedule_refresh ();
        } finally {
            deletion.saving = false;
            update_composer (history);
        }
    }

    private async void forward (AccountState state, MessageBatch batch, int chat_id,
                                owned string? destination = null) throws Error {
        if (forwarding) throw new IOError.PENDING ("Forwarding is already in progress");
        forwarding = true;
        var target = state;
        string chat_name = "#" + chat_id.to_string ();
        int sent = 0;
        try {
            if (destination != null) {
                int account_id = 0;
                int separator = destination.index_of_char (':');
                if (separator > 0 && int.try_parse (destination.substring (0, separator), out account_id)) {
                    if (!(account_id in account_ids)) yield load_accounts ();
                    if (!(account_id in account_ids)) throw new IOError.NOT_FOUND ("Destination account is not configured");
                    target = state_for (account_id);
                    destination = destination.substring (separator + 1).strip ();
                }
                var chat = yield find_chat (target, destination);
                chat_id = chat.id;
                chat_name = chat.name;
            } else {
                foreach (var chat in target.chats) if (chat.id == chat_id) chat_name = chat.name;
            }
            if (!running) return;
            var messages = yield core.rpc.get_parsed_messages_for (batch.account_id, batch.ids);
            if (!running) return;
            if (messages.length != batch.ids.length)
                throw new IOError.NOT_FOUND ("Some selected messages are no longer available");
            for (int i = 0; i < messages.length; i++) {
                var message = messages[i];
                if (message.id != batch.ids[i] || message.chat_id != batch.chat_id || message.is_info)
                    throw new IOError.NOT_FOUND ("Message #%d is no longer available to forward".printf (batch.ids[i]));
                if (target.id == batch.account_id) continue;
                if (message.has_file && !message.has_local_file)
                    throw new IOError.NOT_FOUND ("Download the attachment for #%d before forwarding to another account".printf (message.id));
                if (!message.has_text && !message.has_local_file)
                    throw new IOError.NOT_SUPPORTED ("Message #%d has no text or attachment to forward".printf (message.id));
            }

            if (target.id == batch.account_id) {
                yield core.rpc.forward_messages_for (target.id, batch.ids, chat_id);
                sent = batch.ids.length;
            } else {
                foreach (var message in messages) {
                    if (!running) return;
                    if ((yield core.rpc.send_message_copy_for (target.id, chat_id, message, message.has_file)) <= 0)
                        throw new IOError.FAILED ("Core did not return a sent message ID");
                    sent++;
                }
            }
            if (running) reply (state, "Forwarded %d message%s to %s (account %d)".printf (
                sent, sent == 1 ? "" : "s", chat_name, target.id));
        } catch (Error e) {
            if (sent == 0) throw e;
            if (running) reply (state, "Forwarded %d of %d messages to %s (account %d). Stopped at #%d: %s".printf (
                sent, batch.ids.length, chat_name, target.id, batch.ids[sent], e.message));
        } finally {
            forwarding = false;
            if (running && sent > 0 && target == current) schedule_refresh ();
        }
    }

    private string[] candidates (AccountState state, Editor editor) {
        string prefix = editor.text.substring (0, editor.cursor);
        bool assignment = (prefix.has_prefix ("/set ") || prefix.has_prefix ("/color ")) && prefix.contains ("=");
        if (assignment) prefix = prefix.replace ("=", " ");
        string[] words = prefix.split (" ");
        string[] result = {};
        if (words.length == 1) foreach (var command in COMMANDS) result += "/" + command;
        else if (words[0] == "/set") {
            if (words.length == 2) {
                foreach (var name in CliOptions.NAMES) result += "/set " + name;
                result += "/set " + LINK_SETTING;
            } else {
                string[] values = {};
                switch (words[1]) {
                case LINK_SETTING:
                case "chat_info": case "timestamps": case "markdown": case "nick_colors": case "contacts_grouped": values = { "on", "off" }; break;
                case "contacts_sort": values = { "recent", "alphabetical" }; break;
                case "time_format": values = { "%H:%M", "%H:%M:%S" }; break;
                case "message_layout": values = { "compact", "stacked" }; break;
                case "theme": values = Theme.PRESETS; break;
                }
                if (words[1].has_prefix ("color_")) values = { "inherit", "default", "red", "green", "blue", "cyan", "magenta", "yellow", "white", "black", "bright_blue" };
                foreach (var value in values) result += "/set " + words[1] + " " + value;
            }
        } else if (words[0] == "/theme") {
            foreach (var name in Theme.PRESETS) result += "/theme " + name;
            result += "/theme reset";
        } else if (words[0] == "/color") {
            if (words.length == 2) {
                result += "/color theme";
                foreach (var role in Theme.ROLES) result += "/color " + role;
            } else {
                string[] colors = { "inherit", "default", "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white", "bright_blue" };
                if (words[1] == "theme") colors = Theme.PRESETS;
                foreach (var value in colors) result += "/color " + words[1] + " " + value;
            }
        } else if (words[0] == "/account" || words[0] == "/accounts") {
            if (words.length == 2) {
                foreach (var action in ACCOUNT_COMMANDS) result += words[0] + " " + action;
                foreach (int id in account_ids) result += words[0] + " " + id.to_string ();
            } else if (words.length == 3 && words[1] == "relay") {
                foreach (var action in new string[] { "list", "add", "login", "remove" }) result += words[0] + " relay " + action;
            } else if (words.length == 3 && words[1] == "invite") {
                result = { words[0] + " invite new", words[0] + " invite revoke", words[0] + " invite restore" };
            } else if (words.length == 3 && (words[1] == "default" || words[1] == "remove")) {
                foreach (int id in account_ids) result += words[0] + " " + words[1] + " " + id.to_string ();
            }
        } else if (words[0] == "/help") {
            foreach (var command in COMMANDS) result += "/help " + command;
        } else if (words[0] == "/query" || words[0] == "/join" || words[0] == "/msg" || words[0] == "/window" || words[0] == "/forward") {
            if (words[0] == "/window") result = { "/window next", "/window prev", "/window close", "/window home", "/window contacts" };
            foreach (var chat in state.chats) {
                result += words[0] + " " + chat.id.to_string ();
                if (words[0] != "/msg") {
                    result += words[0] + " " + chat.name;
                    if (chat_label (chat) != chat.name) result += words[0] + " " + chat_label (chat);
                }
            }
        }
        if (assignment) for (int i = 0; i < result.length; i++) {
            int separator = result[i].index_of (" ", words[0].length + 1);
            if (separator > 0) result[i] = result[i].substring (0, separator) + "=" + result[i].substring (separator + 1);
        }
        return result;
    }

    private async void complete (AccountState state, Buffer buffer, bool backwards) {
        if (state.histories.contains (buffer.id) && state.histories[buffer.id].edit != null) return;
        var editor = buffer.editor;
        string text = editor.text;
        int cursor = editor.cursor;
        string prefix = text.substring (0, cursor);
        int at = Parla.Terminal.Completion.mention_start (prefix);
        string[] choices = {};
        if (!prefix.has_prefix ("/") && at >= 0) {
            var history = state.histories[buffer.id];
            if (history != null) {
                try { if (history.members == null) yield load_info (state, buffer); }
                catch (Error e) { reply (state, "Cannot complete members: " + e.message); return; }
                if (history.members != null) foreach (var name in history.members)
                    choices += prefix.substring (0, at) + "@" + name;
            }
        } else choices = candidates (state, editor);
        if (!running || state != current || state.view.active_buffer != buffer || editor.text != text || editor.cursor != cursor) return;
        completion.complete (editor, choices, backwards);
        state.view.set_completion_hint (completion.hint);
    }

    private void setting (AccountState state, Buffer buffer, string arg) throws Error {
        string[] parts = setting_parts (arg);
        if (arg == "") {
            var text = new StringBuilder ("Terminal settings:\n");
            foreach (var name in CliOptions.NAMES) text.append_printf ("%s = %s\n", name, options.value (name));
            text.append (link_setting (core.settings, parts));
            reply (state, text.str);
            return;
        }
        string name = parts[0].strip ().down ();
        if (name == LINK_SETTING) {
            reply (state, link_setting (core.settings, parts));
            return;
        }
        if (options.value (name) == "") throw new IOError.INVALID_ARGUMENT ("Unknown setting: " + name);
        if (parts.length == 1) { reply (state, name + " = " + options.value (name)); return; }
        options.change (name, parts[1].strip ());
        applying_options = true;
        foreach (var account in accounts.get_values ()) {
            if (name == "time_format") show_contacts (account);
            if (name.has_prefix ("contacts") || name == "chat_info") options.apply (account.view);
            else if (!CliOptions.is_color (name)) foreach (var history in account.histories.get_values ())
                render_history (account, history, history.messages, true);
        }
        applying_options = false;
        if (CliOptions.is_color (name)) terminal.use_theme (options.theme ());
        if (name == "chat_info") schedule_refresh ();
        reply (state, (name.has_prefix ("color_") ? name.substring (6) : name) + " = " + options.value (name));
    }

    private void theme (AccountState state, Buffer buffer, string arg) throws Error {
        if (arg == "") {
            reply (state, "theme = " + options.value ("theme") + "\nThemes: " + string.joinv (", ", Theme.PRESETS) +
                "\n/theme NAME selects a theme; /theme reset restores shipped colors and removes overrides.");
        } else if (arg == "reset") {
            options.reset_colors ();
            terminal.use_theme (options.theme ());
            reply (state, "Colors reset to the default theme; overrides removed.");
        } else setting (state, buffer, "theme=" + arg);
    }

    private void color (AccountState state, Buffer buffer, string arg) throws Error {
        if (arg == "") {
            var text = new StringBuilder ("Colors (foreground[:background], ANSI names or #RRGGBB):\n");
            var theme = options.theme ();
            text.append_printf ("theme = %s\n", options.value ("theme"));
            foreach (var role in Theme.ROLES) text.append_printf ("%s = %s\n", role, theme.get_color (role));
            reply (state, text.str);
            return;
        }
        string[] parts = setting_parts (arg);
        string role = parts[0].strip ().down ();
        string name = role == "theme" ? "theme" : "color_" + role;
        if (options.value (name) == "") throw new IOError.INVALID_ARGUMENT ("Unknown color role: " + role);
        if (parts.length == 1) {
            reply (state, role + " = " + (role == "theme" ? options.value ("theme") : options.theme ().get_color (role)));
            return;
        }
        setting (state, buffer, name + "=" + parts[1].strip ());
    }

    private static Attachment? local_attachment (string value) {
        string path = value;
        try {
            if (value.has_prefix ("file://")) {
                string? host;
                path = Filename.from_uri (value, out host);
                if (host != null && host != "" && host.down () != "localhost") return null;
            }
            if (!path.validate () || !Path.is_absolute (path) || path.has_prefix ("//")) return null;
            var info = File.new_for_path (path).query_info ("standard::type,standard::content-type", FileQueryInfoFlags.NONE);
            if (info.get_file_type () != FileType.REGULAR) return null;
            string? type = info.get_content_type ();
            bool is_image = type != null && (ContentType.get_mime_type (type) ?? "").has_prefix ("image/");
            return new Attachment (path, is_image);
        } catch (Error e) {
            // Text that does not resolve to a local file stays in the input.
        }
        return null;
    }

    private static Attachment[]? local_attachments (string[] paths) {
        Attachment[] attachments = {};
        foreach (var path in paths) {
            if (path == "") continue;
            var attachment = local_attachment (path);
            if (attachment == null) return null;
            attachments += attachment;
        }
        return attachments;
    }

    private bool paste (AccountState state, Buffer buffer, string text) {
        if (attach_files (state, buffer, text)) return true;
        if (!core.settings.clean_pasted_links || !text.contains ("http")) return false;
        // Show the cleaned URL in the draft. Leave non-message commands alone.
        string prefix = buffer.editor.text.substring (0, buffer.editor.cursor) + text;
        if (prefix.has_prefix ("/") && !prefix.has_prefix ("//") &&
            !prefix.has_prefix ("/me ") && !prefix.has_prefix ("/msg ") &&
            !prefix.has_prefix ("/reply ")) return false;
        string cleaned = Link.clean_text (text);
        if (cleaned == text) return false;
        buffer.editor.insert (cleaned);
        return true;
    }

    private bool attach_files (AccountState state, Buffer buffer, string text) {
        var history = state.histories[buffer.id];
        if (history == null || history.edit != null || history.deletion != null) return false;
        string candidate = text.strip ();
        if (candidate == "" || !(candidate[0] == '/' || candidate[0] == '\'' ||
                                 candidate[0] == '"' || candidate.has_prefix ("file://"))) return false;
        if (candidate.has_prefix ("//")) return false;
        var single = local_attachment (text);
        if (single == null && text != candidate) single = local_attachment (candidate);
        Attachment[]? attachments = null;
        if (single != null) attachments = { single };
        else if (text.contains ("\n")) attachments = local_attachments (text.split ("\n"));
        if (attachments == null) {
            string[] args;
            try { Shell.parse_argv (candidate, out args); }
            catch (ShellError e) { return false; }
            attachments = local_attachments (args);
        }
        if (attachments == null || attachments.length == 0) return false;
        foreach (var attachment in attachments) history.attachments += attachment;
        update_composer (history);
        return true;
    }

    private void update_composer (History history) {
        int count = history.attachments.length;
        var deletion = history.deletion;
        history.buffer.input_mode = deletion != null ? "delete" : history.edit != null ? "edit" : "";
        // Keep generated strings alive through the property setters on older valac releases.
        string hint = "";
        if (deletion != null) {
            if (deletion.checking) hint = "Checking deletion options… · Esc cancels";
            else if (deletion.saving) hint = "Deleting…";
            else {
                string choice = deletion.allow_everyone ? "Type me or everyone" : "Type me to delete locally";
                hint = choice + " · Enter confirms · Esc cancels";
            }
        }
        history.buffer.input_hint = hint;

        string attachment = "";
        if (history.buffer.input_mode == "" && count > 0) {
            string label = "[Image]";
            foreach (var file in history.attachments) {
                if (file.is_image) continue;
                label = "[File]";
                break;
            }
            attachment = count == 1 ? label : "%s ×%d".printf (label, count);
        }
        history.buffer.input_attachment = attachment;
    }

    private async void send_attachments (AccountState state, History history, string caption) throws Error {
        foreach (var attachment in history.attachments) {
            if (!FileUtils.test (attachment.path, FileTest.IS_REGULAR))
                throw new IOError.NOT_FOUND ("An attached file is unavailable. Restore the file or press Escape to remove it.");
        }
        history.sending_attachments = true;
        var attachments = history.attachments;
        history.attachments = {};
        update_composer (history);
        int chat_id = int.parse (history.buffer.id);
        int sent = 0;
        try {
            for (; sent < attachments.length; sent++) {
                if (!running) return;
                string path = attachments[sent].path;
                string name = Path.get_basename (path);
                string? text = sent == 0 && caption.strip () != "" ? caption : null;
                if ((yield core.rpc.send_msg_for (state.id, chat_id, text, path, name)) <= 0)
                    throw new IOError.FAILED ("Core did not return a sent message ID");
            }
        } catch (Error e) {
            var queued = history.attachments;
            history.attachments = attachments[sent:attachments.length];
            foreach (var attachment in queued) history.attachments += attachment;
            update_composer (history);
            if (sent == 0) throw e;
            if (running) reply (state, "Sent %d of %d files. %s".printf (sent, attachments.length, e.message));
        } finally {
            history.sending_attachments = false;
            if (running && sent > 0 && state == current) schedule_refresh ();
        }
    }

    private async void submit (AccountState state, Buffer buffer, owned string text) {
        completion.reset ();
        var prompt = password_prompt != null && password_prompt.buffer == buffer ? password_prompt : null;
        try {
            if (prompt != null) {
                clear_password_prompt ();
                yield email_login (state, prompt, text);
                return;
            }
            var history = state.histories[buffer.id];
            if (history != null && history.deletion != null) {
                yield save_delete (state, history, text.strip ());
                return;
            }
            if (history != null && history.edit != null) {
                yield save_edit (state, history, text);
                return;
            }
            if (text.has_prefix ("/") && !text.has_prefix ("//")
                && Message.parse_action_text (text) == null) {
                string[] parts = text.strip ().split (" ", 2);
                string command = parts[0].down ();
                string arg = parts.length > 1 ? parts[1].strip () : "";
                switch (command) {
                case "/me": throw new IOError.INVALID_ARGUMENT ("Usage: /me ACTION");
                case "/quit": terminal.close (); return;
                case "/version": reply (state, "Parla " + Parla.VERSION); return;
                case "/help": reply (state, arg == "account" || arg == "accounts" ? ACCOUNT_HELP : HELP_TEXT); return;
                case "/offline": case "/online":
                    if (arg != "") throw new IOError.INVALID_ARGUMENT ("Usage: " + command);
                    if (account_busy) throw new IOError.PENDING ("Wait for the account operation to finish");
                    bool offline = command == "/offline";
                    yield core.set_offline (offline);
                    if (!running) return;
                    reply (state, offline ? "Mail sync paused for all accounts." : "Mail sync enabled for all accounts.");
                    if (!offline) yield load_connection (current);
                    if (running) update_status (current);
                    return;
                case "/set": setting (state, buffer, arg); return;
                case "/color": color (state, buffer, arg); return;
                case "/theme": theme (state, buffer, arg); return;
                case "/info": reply (state, yield load_info (state, buffer)); return;
                case "/name": yield name_command (state, arg); return;
                case "/contacts":
                    if (arg != "") throw new IOError.INVALID_ARGUMENT ("Usage: /contacts");
                    state.view.focus_contacts ();
                    return;
                case "/select": case "/copy": case "/delete":
                    if (arg != "") throw new IOError.INVALID_ARGUMENT ("Usage: " + command);
                    if (!state.histories.contains (buffer.id) || !state.view.begin_message_selection (command, true))
                        throw new IOError.NOT_FOUND ("No messages to select in this chat");
                    return;
                case "/forward":
                    if (arg == "") {
                        if (!state.histories.contains (buffer.id) || !state.view.begin_message_selection (command, true))
                            throw new IOError.NOT_FOUND ("No messages to select in this chat");
                    } else {
                        yield forward (state, selected_messages (state, buffer), 0, arg);
                    }
                    return;
                case "/paste":
                    if (arg != "") throw new IOError.INVALID_ARGUMENT ("Usage: /paste");
                    if (!state.histories.contains (buffer.id))
                        throw new IOError.NOT_INITIALIZED ("Open the destination conversation first");
                    if (copied_messages == null) throw new IOError.NOT_FOUND ("Use /copy to copy messages first");
                    yield forward (state, copied_messages, int.parse (buffer.id));
                    return;
                case "/edit":
                    if (arg != "") throw new IOError.INVALID_ARGUMENT ("Usage: /edit");
                    if (!state.histories.contains (buffer.id))
                        throw new IOError.NOT_INITIALIZED ("Open a conversation first");
                    if (!state.view.begin_message_selection (command))
                        throw new IOError.NOT_FOUND ("No messages to select in this chat");
                    return;
                case "/invite": case "/qr": yield invite (state, buffer, arg); return;
                case "/poll": case "/vote": case "/unvote": case "/closepoll":
                    yield poll_command (state, history, command, arg);
                    return;
                case "/reply": case "/react": case "/unreact": yield message_action (state, buffer, command, arg); return;
                case "/account": case "/accounts":
                    yield account_command (state, buffer, arg);
                    return;
                case "/refresh":
                    yield load_self_name (state);
                    if (running && state == current) schedule_refresh ();
                    return;
                case "/bottom": state.view.scroll (-int.MAX); return;
                case "/clear": buffer.clear (); return;
                case "/close": case "/part": state.view.close_tab (buffer.id); return;
                case "/list":
                    if (state.id <= 0) throw new IOError.NOT_INITIALIZED ("Select an account first");
                    yield load_chats (state);
                    var list = new StringBuilder ("Conversations:\n");
                    foreach (var chat in state.chats) if (arg == "" || chat.name.casefold ().contains (arg.casefold ()))
                        list.append_printf ("%d  %s  (%d unread)\n", chat.id, chat_label (chat), chat.unread_count);
                    reply (state, list.str);
                    return;
                case "/window":
                    if (arg == "next" || arg == "prev") {
                        state.view.handle_key (arg == "next" ? Key.NEXT_TAB : Key.PREVIOUS_TAB); return;
                    }
                    if (arg == "close") { state.view.close_tab (buffer.id); return; }
                    if (arg == "home") { state.view.select_tab ("home"); return; }
                    if (arg == "contacts") {
                        state.view.handle_key (Key.FOCUS); return;
                    }
                    var target = yield find_chat (state, arg);
                    open_chat (state, target.id.to_string (), target.name);
                    return;
                case "/query":
                    if (arg == "") state.view.close_tab (buffer.id); else yield query (state, arg);
                    return;
                case "/join":
                    var target = yield find_chat (state, arg);
                    open_chat (state, target.id.to_string (), target.name);
                    return;
                case "/msg":
                    string[] args = arg.split (" ", 2);
                    if (args.length != 2 || args[1] == "") throw new IOError.INVALID_ARGUMENT ("Usage: /msg CHAT_ID TEXT");
                    var target = yield find_chat (state, args[0]);
                    int sent = yield core.rpc.send_msg_for (state.id, target.id, outgoing_text (core, args[1]));
                    reply (state, "Sent %d to %s".printf (sent, target.name));
                    schedule_refresh ();
                    return;
                default: throw new IOError.INVALID_ARGUMENT ("Unknown command: " + command + ". Use /help.");
                }
            }
            string message = text.has_prefix ("//") ? text.substring (1) : text;
            if (state.id <= 0 || history == null) throw new IOError.NOT_INITIALIZED ("Open a conversation with /query or select a contact");
            if (history.sending_attachments) throw new IOError.PENDING ("An attachment send is still in progress");
            message = outgoing_text (core, message);
            if (history.attachments.length > 0) {
                yield send_attachments (state, history, message);
                return;
            }
            yield core.rpc.send_msg_for (state.id, int.parse (buffer.id), message);
            if (running && state == current) schedule_refresh ();
        } catch (Error e) {
            if (!running) return;
            reply (state, "Error: " + e.message);
            if (buffer.editor.text == "" && prompt == null && !private_account_input (text)) buffer.editor.insert (text);
        }
    }
}
