using Dc;

/* A real executable for the CLI's subprocess tests, including Windows. */
private int fake_core (string mode) throws Error {
    if (mode == "locked") {
        stderr.printf ("accounts.lock: account store already running\n");
        return 1;
    }
    var log = FileStream.open (Environment.get_variable ("PARLA_TEST_LOG"), "w");
    log.printf ("%s\n", Environment.get_variable ("DC_ACCOUNTS_PATH"));
    log.flush ();
    var seen = new HashTable<int, bool> (direct_hash, direct_equal);
    var history_reads = new HashTable<int, int> (direct_hash, direct_equal);
    var pinned = new HashTable<int, bool> (direct_hash, direct_equal);
    var message_maps = new HashTable<int, Json.Object> (direct_hash, direct_equal);
    var poll_updates = new Json.Array ();
    var my_reactions = new HashTable<string, Json.Array> (str_hash, str_equal);
    var edited_text = new HashTable<string, string> (str_hash, str_equal);
    var deleted = new GenericSet<string> (str_hash, str_equal);
    string? event_file = Environment.get_variable ("PARLA_TEST_EVENT");
    int64 event_request = 0;
    int64 transfer_request = 0;
    int64 setup_request = 0;
    int next_profile = 3;
    int[] profiles = mode == "empty" ? new int[] {} : new int[] { 1, 2 };
    var configured = new GenericSet<int> (direct_hash, direct_equal);
    foreach (int id in profiles) configured.add (id);
    bool invite_revoked = false;
    var connectivity = new HashTable<int, int> (direct_hash, direct_equal);
    var unread = new HashTable<int, int> (direct_hash, direct_equal);
    string? line;
    while ((line = stdin.read_line ()) != null) {
        log.printf ("%s\n", line);
        log.flush ();
        var parser = new Json.Parser ();
        parser.load_from_data (line);
        var request = parser.get_root ().get_object ();
        string method = request.get_string_member ("method");
        var args = request.get_array_member ("params");
        // Tests release a pending event through the next ordinary RPC call.
        if (event_request != 0 && event_file != null && FileUtils.test (event_file, FileTest.EXISTS)) {
            var injected = new Json.Parser ();
            injected.load_from_file (event_file);
            var ev = injected.get_root ().get_object ();
            int account = (int) json_int (ev, "contextId");
            if (ev.has_member ("connectivity")) connectivity[account] = (int) json_int (ev, "connectivity");
            if (ev.has_member ("unread")) { unread[account] = (int) json_int (ev, "unread"); seen[account] = false; }
            FileUtils.unlink (event_file);
            stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%" + int64.FORMAT + ",\"result\":%s}\n", event_request, Json.to_string (injected.get_root (), false));
            stdout.flush ();
            event_request = 0;
        }
        string result = "null";
        switch (method) {
        case "get_next_event":
            if (event_file != null) { event_request = request.get_int_member ("id"); continue; }
            break;
        case "get_connectivity":
            int account = (int) args.get_int_element (0);
            result = (connectivity.contains (account) ? connectivity[account] : 4000).to_string ();
            break;
        case "get_system_info": result = "{}"; break;
        case "get_all_accounts":
            var list = new Json.Array ();
            foreach (int id in profiles) {
                var profile = new Json.Object ();
                profile.set_int_member ("id", id);
                list.add_object_element (profile);
            }
            var node = new Json.Node (Json.NodeType.ARRAY);
            node.set_array (list);
            result = Json.to_string (node, false);
            break;
        case "is_configured": result = configured.contains ((int) args.get_int_element (0)) ? "true" : "false"; break;
        case "add_account":
            profiles += next_profile;
            result = (next_profile++).to_string ();
            break;
        case "remove_account":
            int account = (int) args.get_int_element (0);
            int[] remaining = {};
            foreach (int id in profiles) if (id != account) remaining += id;
            profiles = (owned) remaining;
            configured.remove (account);
            break;
        case "init_transports":
            var input = args.get_element (1);
            if (input.get_node_type () == Json.NodeType.VALUE && "cancel.example" in input.get_string ()) {
                setup_request = request.get_int_member ("id");
                continue;
            }
            if (input.get_node_type () == Json.NodeType.VALUE && "reject.example" in input.get_string ()) {
                stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%" + int64.FORMAT + ",\"error\":{\"code\":-32000,\"message\":\"Relay unavailable\"}}\n", request.get_int_member ("id"));
                stdout.flush ();
                continue;
            }
            configured.add ((int) args.get_int_element (0));
            break;
        case "get_backup": configured.add ((int) args.get_int_element (0)); break;
        case "add_or_update_transport": configured.add ((int) args.get_int_element (0)); break;
        case "provide_backup": transfer_request = request.get_int_member ("id"); continue;
        case "get_backup_qr": result = "\"DCBACKUP:example-transfer\""; break;
        case "stop_ongoing_process":
            foreach (int64 pending in new int64[] { setup_request, transfer_request }) {
                if (pending == 0) continue;
                stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%" + int64.FORMAT + ",\"result\":null}\n", pending);
            }
            setup_request = transfer_request = 0;
            break;
        case "check_qr":
            string link = args.get_string_element (1);
            string kind = "text";
            if (link == "https://i.delta.chat/#example") kind = invite_revoked ? "reviveVerifyContact" : "withdrawVerifyContact";
            else if (link.has_prefix ("DCBACKUP:")) kind = "backup2";
            else if (link.has_prefix ("DCLOGIN:")) kind = "login";
            else if (link == "https://i.delta.chat/#group") kind = "askVerifyGroup";
            result = "{\"kind\":\"%s\"}".printf (kind);
            break;
        case "set_config_from_qr": invite_revoked = !invite_revoked; break;
        case "secure_join": result = "10"; break;
        case "list_transports":
            result = ("[{\"addr\":\"user%" + int64.FORMAT + "@example.org\"}]").printf (args.get_int_element (0)); break;
        case "get_config":
            if (mode == "terminal" && args.get_string_element (1) == "displayname") {
                string name = "";
                string? name_file = Environment.get_variable ("PARLA_TEST_NAME_FILE");
                if (args.get_int_element (0) == 1 && name_file != null) FileUtils.get_contents (name_file, out name);
                var name_node = new Json.Node (Json.NodeType.VALUE);
                name_node.set_string (name);
                result = Json.to_string (name_node, false);
            }
            break;
        case "batch_set_config":
            if (mode == "terminal" && args.get_int_element (0) == 1) {
                string? name = json_str (args.get_object_element (1), "displayname");
                string? name_file = Environment.get_variable ("PARLA_TEST_NAME_FILE");
                if (name != null && name_file != null) FileUtils.set_contents (name_file, name);
            }
            break;
        case "get_chatlist_entries": result = "[10]"; break;
        case "get_chatlist_items_by_entries":
            result = "{\"10\":{\"name\":\"%s\",\"chatType\":\"%s\",\"freshMessageCounter\":%d,\"isPinned\":%s,\"lastUpdated\":1700000000000,\"summaryText2\":\"Latest message preview\"}}".printf (
                mode == "terminal" ? ("Profile %" + int64.FORMAT + " chat").printf (args.get_int_element (0)) : "Shared chat",
                mode == "terminal" ? "Group" : "Single", seen[(int) args.get_int_element (0)] ? 0 :
                unread.contains ((int) args.get_int_element (0)) ? unread[(int) args.get_int_element (0)] : 2,
                pinned[(int) args.get_int_element (0)] ? "true" : "false"); break;
        case "set_chat_visibility": pinned[(int) args.get_int_element (0)] = args.get_string_element (2) == "Pinned"; break;
        case "get_message_ids":
            result = mode == "polls" ? "[43,44]" : "[42,45]";
            if (mode == "terminal") {
                var ids = new Json.Array ();
                if (args.get_int_element (1) == 10) foreach (int id in new int[] {41, 42, 44}) {
                    if (!deleted.contains (args.get_int_element (0).to_string () + ":" + id.to_string ()))
                        ids.add_int_element (id);
                }
                var node = new Json.Node (Json.NodeType.ARRAY);
                node.set_array (ids);
                result = Json.to_string (node, false);
            }
            break;
        case "get_messages":
            if (mode == "terminal") {
                int account = (int) args.get_int_element (0);
                history_reads[account] = history_reads[account] + 1;
                result = "{\"42\":{\"kind\":\"message\",\"id\":42,\"chatId\":10,\"timestamp\":1699917200,\"state\":%d,\"text\":\"Account %d history\\n  second line\",\"sender\":{\"id\":2,\"displayName\":\"Alice\"}},\"44\":{\"kind\":\"message\",\"id\":44,\"chatId\":10,\"timestamp\":1700000000,\"state\":%d,\"text\":\"My own text\",\"sender\":{\"id\":1,\"displayName\":\"Me\"}}}".printf (seen[account] ? 16 : 10, account, history_reads[account] == 1 ? 20 : 26);
            }
            else result = """{
                "42":{"kind":"message","id":42,"chatId":10,"text":"Shared history","sender":{"displayName":"Alice"}},
                "45":{"kind":"message","id":45,"chatId":10,"text":"/me waves hello","sender":{"displayName":"Alice"}}
            }""";
            var parsed_messages = new Json.Parser ();
            parsed_messages.load_from_data (result);
            var map = parsed_messages.get_root ().get_object ();
            if (mode == "polls") {
                foreach (string id in new string[] { "43", "44" }) {
                    var poll = new Json.Object ();
                    poll.set_string_member ("kind", "message");
                    poll.set_int_member ("id", int.parse (id));
                    poll.set_int_member ("chatId", 10);
                    poll.set_string_member ("file", Environment.get_variable ("PARLA_TEST_POLL"));
                    poll.set_string_member ("fileName", "renamed.xdc");
                    poll.set_string_member ("viewType", "Webxdc");
                    map.set_object_member (id, poll);
                }
            }
            if (mode == "terminal") {
                var older = new Json.Parser ();
                older.load_from_data ("""{"kind":"message","id":41,"chatId":10,"timestamp":1699913600,"state":26,
                    "text":"Earlier own text","sender":{"id":1,"displayName":"Me"},
                    "reactions":{"reactions":[{"emoji":"🫣","count":1}]}}""");
                map.set_member ("41", older.get_root ().copy ());
                var reactions = new Json.Parser ();
                reactions.load_from_data ("""{"reactions":[{"emoji":"🫣","count":2},{"emoji":"👍","count":1}]}""");
                map.get_object_member ("42").set_member ("reactions", reactions.get_root ().copy ());
                foreach (string id in map.get_members ()) {
                    string key = ("%" + int64.FORMAT + ":%s").printf (args.get_int_element (0), id);
                    if (edited_text.contains (key)) map.get_object_member (id).set_string_member ("text", edited_text[key]);
                }
            }
            string? attachment = Environment.get_variable ("PARLA_TEST_ATTACHMENT");
            if (mode == "terminal" && attachment != null) {
                var message = map.get_object_member ("44");
                message.set_string_member ("file", attachment);
                message.set_string_member ("fileName", "test image.png");
                message.set_string_member ("fileMime", "image/png");
            }
            if (mode == "terminal") foreach (string id in map.get_members ()) {
                string key = args.get_int_element (0).to_string () + ":" + id;
                if (deleted.contains (key)) map.remove_member (id);
                else {
                    var message = map.get_object_member (id);
                    message.set_boolean_member ("showPadlock", true);
                    message.set_boolean_member ("isInfo", false);
                }
            }
            message_maps[(int) args.get_int_element (0)] = map;
            result = Json.to_string (parsed_messages.get_root (), false);
            break;
        case "get_message":
            var map = message_maps[(int) args.get_int_element (0)];
            string id = args.get_int_element (1).to_string ();
            result = map != null && map.has_member (id) ? Json.to_string (map.get_member (id), false) : "null";
            break;
        case "get_message_reactions":
            string key = ("%" + int64.FORMAT + ":%" + int64.FORMAT).printf (args.get_int_element (0), args.get_int_element (1));
            var own = my_reactions[key];
            if (own == null) { own = new Json.Array (); own.add_string_element ("❤"); }
            var arr = new Json.Node (Json.NodeType.ARRAY); arr.set_array (own);
            result = "{\"reactionsByContact\":{\"1\":%s,\"2\":[\"👍\"]}}".printf (Json.to_string (arr, false));
            break;
        case "send_reaction":
            string key = ("%" + int64.FORMAT + ":%" + int64.FORMAT).printf (args.get_int_element (0), args.get_int_element (1));
            my_reactions[key] = args.get_array_element (2);
            break;
        case "markseen_msgs": case "marknoticed_chat": seen[(int) args.get_int_element (0)] = true; break;
        case "get_full_chat_by_id": result = "{\"name\":\"Test group\",\"chatType\":\"Group\",\"canSend\":true,\"isEncrypted\":true,\"isSelfTalk\":false,\"ephemeralTimer\":3600,\"contactIds\":[1,2]}"; break;
        case "get_contact": result = args.get_int_element (1) == 1 ? "{\"displayName\":\"Me\"}" : "{\"displayName\":\"Alice\"}"; break;
        case "get_contact_ids": result = "[2]"; break;
        case "lookup_contact_id_by_addr": result = args.get_string_element (1) == "alice@example.org" ? "2" : "null"; break;
        case "create_contact": result = "3"; break;
        case "get_chat_id_by_contact_id": result = args.get_int_element (1) == 2 ? "10" : "null"; break;
        case "create_chat_by_contact_id": result = "11"; break;
        case "get_chat_securejoin_qr_code":
            invite_revoked = false;
            result = "\"https://i.delta.chat/#example\"";
            break;
        case "create_qr_svg":
            string svg;
            FileUtils.get_contents (Environment.get_variable ("PARLA_TEST_QR_SVG"), out svg);
            var qr_node = new Json.Node (Json.NodeType.VALUE); qr_node.set_string (svg);
            result = Json.to_string (qr_node, false); break;
        case "get_webxdc_info":
            result = args.get_int_element (1) == 43
                ? """{"name":"Poll","sourceCodeUrl":"https://digues.me/apps/poll","selfAddr":"self-id","isAppSender":true}"""
                : """{"name":"Poll","sourceCodeUrl":"https://example.org/other"}""";
            break;
        case "send_webxdc_status_update":
            assert (args.get_int_element (1) == 43);
            var update = new Json.Parser ();
            update.load_from_data (args.get_string_element (2));
            update.get_root ().get_object ().set_int_member ("serial", poll_updates.get_length () + 1);
            poll_updates.add_element (update.get_root ().copy ());
            break;
        case "get_webxdc_status_updates":
            assert (args.get_int_element (1) == 43);
            var updates = new Json.Array ();
            for (uint i = (uint) args.get_int_element (2); i < poll_updates.get_length (); i++)
                updates.add_element (poll_updates.get_element (i).copy ());
            var data = new Json.Node (Json.NodeType.ARRAY);
            data.set_array (updates);
            var wire = new Json.Node (Json.NodeType.VALUE);
            wire.set_string (Json.to_string (data, false));
            result = Json.to_string (wire, false);
            break;
        case "forward_messages_to_account":
            if (FileUtils.test (Environment.get_variable ("PARLA_TEST_LOG") + ".fail-forward", FileTest.EXISTS)) {
                stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%" + int64.FORMAT + ",\"error\":{\"code\":-32000,\"message\":\"Copy interrupted\"}}\n", request.get_int_member ("id"));
                stdout.flush ();
                continue;
            }
            break;
        case "send_msg":
            if (mode == "polls") {
                // A fresh instance, reusing the fixture's single poll id.
                poll_updates = new Json.Array ();
                var message = args.get_object_element (2);
                assert (json_str (message, "viewtype") == "Webxdc");
                uint8[] source, sent;
                FileUtils.get_data (Environment.get_variable ("PARLA_TEST_POLL"), out source);
                FileUtils.get_data (json_str (message, "file"), out sent);
                assert (source.length == sent.length && Memory.cmp (source, sent, source.length) == 0);
            }
            result = "43";
            break;
        case "delete_messages": case "delete_messages_for_all":
            var ids = args.get_array_element (1);
            var messages = message_maps[(int) args.get_int_element (0)];
            for (uint i = 0; i < ids.get_length (); i++) {
                string id = ids.get_int_element (i).to_string ();
                deleted.add (args.get_int_element (0).to_string () + ":" + id);
                if (messages != null) messages.remove_member (id);
            }
            break;
        case "send_edit_request":
            if (args.get_string_element (2) == "Rejected edit") {
                stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%" + int64.FORMAT + ",\"error\":{\"code\":-32000,\"message\":\"Edit rejected\"}}\n", request.get_int_member ("id"));
                stdout.flush ();
                continue;
            }
            string key = ("%" + int64.FORMAT + ":%" + int64.FORMAT).printf (args.get_int_element (0), args.get_int_element (1));
            edited_text[key] = args.get_string_element (2);
            break;
        case "test_echo":
            var node = new Json.Node (Json.NodeType.ARRAY);
            node.set_array (args);
            result = Json.to_string (node, false);
            break;
        case "test_disconnect": return 0;
        }
        stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%" + int64.FORMAT + ",\"result\":%s}\n",
            request.get_int_member ("id"), result);
        stdout.flush ();
    }
    log.puts ("EOF\n");
    return 0;
}

int main (string[] args) {
    try {
        string? mode = Environment.get_variable ("PARLA_TEST_SERVER");
        if (mode != null) return fake_core (mode);
        var chat = new Json.Object ();
        assert (RpcParsers.parse_chat_item (10, chat).timestamp == 0);
        chat.set_null_member ("lastUpdated");
        assert (RpcParsers.parse_chat_item (10, chat).timestamp == 0);
        chat.set_int_member ("lastUpdated", 1700000000123);
        assert (RpcParsers.parse_chat_item (10, chat).timestamp == 1700000000);
        var june = new DateTime.local (new DateTime.now_local ().get_year (), 6, 3, 12, 0, 0);
        var last_year = june.add_years (-1);
        assert (format_date_label (june.to_unix ()) == "3 June");
        assert (format_date_label (last_year.to_unix ()) == "3 June %d".printf (last_year.get_year ()));
        assert (format_date_label (0) == "");
        var core = new CoreSession ();
        assert (!core.rpc.is_connected);
        var settings = core.settings;
        assert (settings.default_account_addr == "user2@example.org");
        settings.save_shift_enter_sends (true);
        settings.save_auto_download_limit (262144);
        var restored = new CoreSession ();
        assert (restored.settings.shift_enter_sends);
        assert (restored.settings.auto_download_limit == 262144);
        assert (restored.settings.default_account_addr == settings.default_account_addr);
        assert (restored.settings.effective_accounts_path () == settings.effective_accounts_path ());
        var file = new KeyFile ();
        file.load_from_file (SettingsManager.get_config_path (), KeyFileFlags.NONE);
        assert (file.get_string ("General", "future_setting") == "preserved");
        assert (settings.rpc_check_updates_on_startup);
        assert (!settings.startup_update_checks_enabled ());
        assert (!settings.rpc_auto_update_enabled ());
        assert (RpcInstaller.is_newer_version ("v0.10.10", "0.10.9"));
        assert (!RpcInstaller.is_newer_version ("v0.9.9", "0.10.9"));
        return 0;
    } catch (Error e) {
        stderr.printf ("%s\n", e.message);
        return 1;
    }
}
