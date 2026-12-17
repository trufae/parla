using Dc;

/* Intentionally plain stdio. Only the blocking fgets-based read runs on a
 * worker; all backend calls stay on the GLib main context so RPC, updates and
 * network IO continue while the terminal waits for input.
 */
private async string? read_line () {
    string? line = null;
    new Thread<void*> ("stdin", () => {
        line = stdin.read_line ();
        Idle.add (() => { read_line.callback (); return Source.REMOVE; });
        return null;
    });
    yield;
    return line;
}

private const string HELP = """accounts                   List profiles
account ID                 Select a configured profile
/offline                   Pause mail sync for all profiles
/online                    Resume mail sync for all profiles
chats [QUERY]              List chats
messages CHAT_ID           Show the last 50 messages
send CHAT_ID TEXT          Send a text message
/set notracklinks[=on|off] Remove tracking parameters from outgoing links
poll CHAT_ID [--public] [--multi|--quiz=N] QUESTION | OPTION | OPTION
vote MSG_ID N[,N...]       Vote by option number
unvote MSG_ID              Retract a vote
closepoll MSG_ID confirm   Stop a poll you created
settings                   Show shared settings and data paths
updates                    Check for updates using the saved policy
rpc METHOD [JSON_ARRAY]    Call the core directly (explicit account parameters)
help                       Show commands
quit                       Stop the core and exit
""";

private const string LINK_SETTING = "notracklinks";

private string[] setting_parts (string arg) {
    return arg.contains ("=") ? arg.split ("=", 2) : arg.split (" ", 2);
}

/* Both CLI modes use the same switch as Settings → Links in the GUI. */
private string link_setting (SettingsManager settings, string[] parts) throws Error {
    if (parts.length > 1) {
        string value = parts[1].strip ();
        if (value != "on" && value != "off")
            throw new IOError.INVALID_ARGUMENT ("Expected notracklinks=on or notracklinks=off");
        settings.save_clean_pasted_links (value == "on");
    }
    return LINK_SETTING + " = " + (settings.clean_pasted_links ? "on" : "off");
}

private string outgoing_text (CoreSession core, string text) {
    return core.settings.clean_pasted_links ? Link.clean_text (text) : text;
}

private int positive_id (string value) throws Error {
    int id;
    if (!int.try_parse (value, out id) || id <= 0)
        throw new IOError.INVALID_ARGUMENT ("Expected a positive numeric ID");
    return id;
}

private void print_json (Json.Node? node) {
    stdout.printf ("%s\n", node != null ? Json.to_string (node, false) : "null");
}

private async void check_updates (CoreSession core) {
    string? version = yield core.check_parla_update ();
    if (version != null) stdout.printf ("Parla %s available\n", version);
    version = yield core.check_core_update ();
    if (version != null) stdout.printf ("Chatmail Core %s available\n", version);
}

private async void command (CoreSession core, string line) throws Error {
    var rpc = core.rpc;
    string[] words = line.split (" ", 2);
    string arg = words.length > 1 ? words[1].strip () : "";
    switch (words[0]) {
    case "help": stdout.puts (HELP); return;
    case "/set":
        string[] parts = setting_parts (arg);
        if (arg != "" && parts[0].strip ().down () != LINK_SETTING)
            throw new IOError.INVALID_ARGUMENT ("Unknown setting: " + parts[0]);
        stdout.printf ("%s\n", link_setting (core.settings, parts));
        return;
    case "settings":
        stdout.printf ("Settings: %s\nAccounts: %s\nCore: %s\nAccount: %d\nDownload limit: %d\nStartup updates: %s\n",
            SettingsManager.get_config_path (), core.settings.effective_accounts_path (),
            core.server_path ?? "", rpc.account_id, core.settings.auto_download_limit,
            core.settings.startup_update_checks_enabled ().to_string ());
        return;
    case "updates": yield check_updates (core); return;
    case "/offline": case "/online":
        if (arg != "") throw new IOError.INVALID_ARGUMENT ("Usage: " + words[0]);
        bool offline = words[0] == "/offline";
        yield core.set_offline (offline);
        stdout.puts (offline ? "Mail sync paused for all accounts.\n" : "Mail sync enabled for all accounts.\n");
        return;
    case "accounts": print_json (yield rpc.get_all_accounts ()); return;
    case "account":
        int id = positive_id (arg);
        if (!(yield rpc.is_configured (id)))
            throw new IOError.INVALID_ARGUMENT ("Profile is not configured");
        yield rpc.select_account (id);
        rpc.account_id = id;
        rpc.self_email = null;
        yield core.start_io ();
        stdout.printf ("Account %d\n", id);
        return;
    case "rpc":
        string[] parts = arg.split (" ", 2);
        if (parts[0] == "") throw new IOError.INVALID_ARGUMENT ("Usage: rpc METHOD [JSON_ARRAY]");
        var parser = new Json.Parser ();
        parser.load_from_data (parts.length > 1 ? parts[1] : "[]");
        if (parser.get_root ().get_node_type () != Json.NodeType.ARRAY)
            throw new IOError.INVALID_ARGUMENT ("RPC parameters must be a JSON array");
        print_json (yield rpc.call (parts[0], parser.get_root ()));
        return;
    }
    if (rpc.account_id <= 0)
        throw new IOError.NOT_INITIALIZED ("No configured profile; use the GUI to set one up, or rpc for core access");
    switch (words[0]) {
    case "chats":
        var entries = yield rpc.get_chatlist_entries_for (rpc.account_id,
            arg == "" ? null : arg, RpcClient.GCL_NO_SPECIALS);
        if (entries == null) return;
        var items = yield rpc.get_chatlist_items_by_entries_for (rpc.account_id, entries);
        if (items == null) return;
        for (uint i = 0; i < entries.get_length (); i++) {
            int id = (int) entries.get_int_element (i);
            var item = json_obj (items, id.to_string ());
            if (item == null) continue;
            var chat = RpcParsers.parse_chat_item (id, item);
            stdout.printf ("%d\t%s\t%d unread\n", chat.id, chat.name, chat.unread_count);
        }
        return;
    case "messages":
        var entries = yield rpc.get_message_ids_for (rpc.account_id, positive_id (arg));
        if (entries == null) return;
        int count = (int) entries.get_length ();
        int[] ids = {};
        for (int i = int.max (0, count - 50); i < count; i++)
            ids += (int) entries.get_int_element (i);
        foreach (var msg in yield rpc.get_parsed_messages (ids)) {
            string sender = msg.sender_name ?? msg.sender_address ?? "";
            string? action = msg.get_action_text ();
            string display_text = action != null
                ? "* " + (sender == "" ? "?" : sender) + " " + action
                : sender + ": " + (msg.text ?? msg.file_name ?? "");
            if (msg.is_webxdc ()) {
                try {
                    var poll = yield CliPoll.load (rpc, rpc.account_id, msg);
                    if (poll != null) display_text = sender + ": " + CliPoll.describe (poll, msg.id, false)
                        + (msg.has_text ? "\n" + msg.text : "");
                    else if (!msg.has_text) display_text = sender + ": " + msg.display_file_name ();
                } catch (Error e) {
                    display_text = sender + ": " + msg.display_file_name () + " " + (msg.text ?? "");
                }
            }
            stdout.printf ("%d\t%s\t%s\n", msg.id, format_date_time (msg.timestamp), display_text);
        }
        return;
    case "poll":
        string[] parts = arg.split (" ", 2);
        if (parts.length < 2) throw new IOError.INVALID_ARGUMENT ("Usage: poll CHAT_ID QUESTION | OPTION | OPTION");
        int id = yield PollSession.send_new (rpc, rpc.account_id, positive_id (parts[0]), CliPoll.draft (parts[1]));
        stdout.printf ("Sent poll %d\n", id);
        return;
    case "vote": case "unvote": case "closepoll":
        string[] parts = arg.split (" ", 2);
        if (arg == "") throw new IOError.INVALID_ARGUMENT ("Expected a poll message ID");
        int id = positive_id (parts[0].has_prefix ("#") ? parts[0].substring (1) : parts[0]);
        string poll = yield CliPoll.action (rpc, rpc.account_id, 0, words[0], id,
            parts.length > 1 ? parts[1].strip () : "");
        stdout.printf ("%s\n", poll);
        return;
    case "send":
        string[] parts = arg.split (" ", 2);
        if (parts.length < 2 || parts[1].strip () == "")
            throw new IOError.INVALID_ARGUMENT ("Usage: send CHAT_ID TEXT");
        int id = yield rpc.send_msg (positive_id (parts[0]), outgoing_text (core, parts[1]));
        stdout.printf ("Sent %d\n", id);
        return;
    default: throw new IOError.INVALID_ARGUMENT ("Unknown command; type help");
    }
}

private async int repl (CoreSession core, MainLoop loop) {
    try {
        yield core.start ();
        core.rpc.disconnected.connect ((reason) => {
            stderr.printf ("Disconnected: %s\n", reason);
            loop.quit ();
        });
        string? description, notice;
        yield core.prepare_accounts (out description, out notice);
        if (description != null) stdout.printf ("%s\n", description);
        if (notice != null) stderr.printf ("%s\n", notice);
        check_updates.begin (core);
        stdout.printf ("Parla %s — account %d. Type help for commands.\n", Parla.VERSION, core.rpc.account_id);
        while (core.rpc.is_connected) {
            if (Posix.isatty (stdin.fileno ())) stdout.printf ("parla> ");
            stdout.flush ();
            string? line = yield read_line ();
            if (line == null) break;
            line = line.strip ();
            if (line == "quit" || line == "exit") break;
            if (line == "") continue;
            try { yield command (core, line); }
            catch (Error e) { stderr.printf ("%s\n", e.message); }
        }
        bool connected = core.rpc.is_connected;
        yield core.rpc.stop_gracefully ();
        return connected ? 0 : 1;
    } catch (Error e) {
        stderr.printf ("%s\n", e.message);
        return 1;
    }
}

int main (string[] args) {
    bool force_repl = args.length == 2 && args[1] == "--repl";
    if (args.length > 1 && !force_repl) {
        if (args.length == 2 && args[1] == "--version") {
            stdout.printf ("Parla %s\n", Parla.VERSION);
            return 0;
        }
        stdout.puts ("Usage: parla-cli [--help|--version|--repl]\n\n");
#if TERMINAL_UI
        stdout.puts ("Interactive terminals open the TUI. Click to select, wheel to scroll,\nCtrl-G then j/k or arrows for contacts. Use --repl or pipe input for these commands:\n\n");
#endif
        stdout.puts (HELP);
        return args.length == 2 && args[1] == "--help" ? 0 : 1;
    }
    Localization.initialize (SettingsManager.load_language ());
#if TERMINAL_UI
    if (!force_repl && Posix.isatty (stdin.fileno ()) && Posix.isatty (stdout.fileno ()))
        return new CliTerminal ().run ();
#endif
    var core = new CoreSession ();
    var loop = new MainLoop ();
    int status = 1;
#if !WINDOWS
    Unix.signal_add (Posix.Signal.INT, () => { loop.quit (); return Source.CONTINUE; });
    Unix.signal_add (Posix.Signal.TERM, () => { loop.quit (); return Source.CONTINUE; });
#endif
    Idle.add (() => {
        repl.begin (core, loop, (obj, result) => { status = repl.end (result); loop.quit (); });
        return Source.REMOVE;
    });
    loop.run ();
    core.rpc.stop ();
    return status;
}
