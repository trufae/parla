using Dc;

private Json.Object retry_contact (int id) {
    var contact = new Json.Object ();
    contact.set_string_member ("displayName", id == 42 ? "Alice" :
        id < 200 ? "Bob" : "Reader %d".printf (id));
    contact.set_string_member ("address", id == 42 ? "alice@example.org" : "bob@example.org");
    return contact;
}

/* Offline core shared by the RPC regression and optional display test. */
public int run_fake_retry_server () {
    var messages = new HashTable<int, Json.Object> (direct_hash, direct_equal);
    var calls = new Json.Array ();
    var pins = new Json.Array ();
    var receipts = new Json.Array ();
    var members = new Json.Array ();
    string hold = "";
    string fail = "";
    string? held_reply = null;
    int64 event_request = 0;
    int64 chat_timer = 90;
    bool show_chats = false;
    var expiry_info = object_from_json ("""{"ephemeralTimer":{"kind":"disabled"},"ephemeralTimestamp":null}""");
    string? line;
    while ((line = stdin.read_line ()) != null) {
        var request = object_from_json (line);
        string method = request.get_string_member ("method");
        var args = request.get_array_member ("params");
        var result = new Json.Node (Json.NodeType.NULL);
        string? failure = null;
        if (method == "get_message" || method == "resend_messages" || method == "send_reaction"
                || method == "get_contacts_by_ids"
                || method == "get_message_read_receipts" || method == "get_message_reactions"
                || method == "search_messages" || method == "message_ids_to_search_results"
                || method == "set_chat_ephemeral_timer" || method == "get_message_info_object"
                || method == "get_blob_dir" || method == "set_pinned_message_state")
            calls.add_object_element (request);
        if (method == fail) {
            fail = "";
            failure = "Relay unavailable <offline> & retry later";
        } else {
            switch (method) {
            case "get_system_info":
                result.init_object (new Json.Object ());
                break;
            case "get_chatlist_items_by_entries":
                result.init_object (show_chats ? object_from_json ("""{"10":{"id":10,"name":"Timer chat","chatType":"Group"},"11":{"id":11,"name":"Other chat","chatType":"Group"}}""") : new Json.Object ());
                break;
            case "get_all_accounts":
                var accounts = new Json.Array ();
                var account = new Json.Object ();
                account.set_int_member ("id", 1);
                accounts.add_object_element (account);
                result.init_array (accounts);
                break;
            case "is_configured": result.init_boolean (true); break;
            case "get_connectivity": result.init_int (1000); break;
            case "get_chatlist_entries":
                var entries = new Json.Array ();
                if (show_chats && args.get_int_element (1) != 1) {
                    entries.add_int_element (10);
                    entries.add_int_element (11);
                }
                result.init_array (entries);
                break;
            case "get_fresh_msgs":
            case "list_transports":
            case "get_message_ids":
                result.init_array (new Json.Array ());
                break;
            case "get_pinned_messages": result.init_array (pins); break;
            case "test_pins": pins = args.get_array_element (0); break;
            case "get_next_event":
                event_request = request.get_int_member ("id");
                continue;
            case "get_full_chat_by_id":
                var chat = object_from_json ("""{"name":"Timer chat","chatType":"Group","canSend":true}""");
                bool main_chat = args.get_int_element (1) == 10;
                // Core 2.71 omits this field. Keep a legacy unencrypted group too.
                if (!main_chat) chat.set_boolean_member ("isEncrypted", false);
                chat.set_int_member ("ephemeralTimer", main_chat ? chat_timer : 0);
                chat.set_array_member ("contactIds", main_chat ? members : new Json.Array ());
                result.init_object (chat);
                break;
            case "test_receipts":
                receipts = new Json.Array ();
                for (uint i = 0; i < args.get_length (); i++) {
                    var receipt = new Json.Object ();
                    receipt.set_int_member ("contactId", args.get_int_element (i));
                    receipt.set_int_member ("timestamp", 1700000000 + i);
                    receipts.add_object_element (receipt);
                }
                break;
            case "get_message_read_receipts":
                assert (args.get_int_element (0) == 1 && args.get_int_element (1) == 102);
                result.init_array (receipts);
                break;
            case "get_contacts_by_ids":
                assert (args.get_int_element (0) == 1);
                var readers = new Json.Object ();
                var requested = args.get_array_element (1);
                for (uint i = 0; i < requested.get_length (); i++) {
                    int id = (int) requested.get_int_element (i);
                    if (id == 99) {
                        // Core rejects the entire batch for a deleted contact.
                        failure = "Deleted contact";
                        break;
                    }
                    readers.set_object_member (id.to_string (), retry_contact (id));
                }
                result.init_object (readers);
                break;
            case "get_contact":
                if (args.get_int_element (1) == 99) {
                    failure = "Deleted contact";
                    break;
                }
                result.init_object (retry_contact ((int) args.get_int_element (1)));
                break;
            case "add_contact_to_chat":
            case "remove_contact_from_chat":
                assert (event_request != 0 && args.get_int_element (0) == 1 && args.get_int_element (1) == 10);
                int64 member = args.get_int_element (2);
                if (method == "add_contact_to_chat") {
                    members.add_int_element (member);
                } else {
                    for (uint i = 0; i < members.get_length (); i++) {
                        if (members.get_int_element (i) == member) {
                            members.remove_element (i);
                            break;
                        }
                    }
                }
                stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%s,\"result\":{\"contextId\":1,\"event\":{\"kind\":\"ChatModified\",\"chatId\":10}}}\n",
                    event_request.to_string ());
                event_request = 0;
                break;
            case "get_messages":
                var batch = new Json.Object ();
                var ids = args.get_array_element (1);
                for (uint i = 0; i < ids.get_length (); i++) {
                    int id = (int) ids.get_int_element (i);
                    var msg = messages.lookup (id);
                    if (msg == null) continue;
                    msg.set_string_member ("kind", "message");
                    batch.set_object_member (id.to_string (), msg);
                }
                result.init_object (batch);
                break;
            case "set_chat_ephemeral_timer":
                chat_timer = args.get_int_element (2);
                break;
            case "get_message_info_object": result.init_object (expiry_info); break;
            case "test_info": expiry_info = args.get_object_element (0); break;
            case "test_chats": show_chats = true; break;
            case "test_timer":
                assert (event_request != 0);
                int acct_id = (int) args.get_int_element (0);
                int chat_id = (int) args.get_int_element (1);
                int64 timer = args.get_int_element (2);
                if (acct_id == 1 && chat_id == 10) chat_timer = timer;
                stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%s,\"result\":{\"contextId\":%d,\"event\":{\"kind\":\"ChatEphemeralTimerModified\",\"chatId\":%d,\"timer\":%s}}}\n",
                    event_request.to_string (), acct_id, chat_id, timer.to_string ());
                event_request = 0;
                break;
            case "get_config":
            case "select_account":
            case "start_io_for_all_accounts":
            case "batch_set_config":
            case "get_draft":
            case "misc_set_draft":
            case "get_first_unread_message_of_chat":
            case "marknoticed_chat":
            case "markseen_msgs":
                break;
            case "test_message":
                var msg = args.get_object_element (0);
                messages.insert ((int) msg.get_int_member ("id"), msg);
                break;
            case "test_hold": hold = args.get_string_element (0); break;
            case "test_fail": fail = args.get_string_element (0); break;
            case "test_release":
                assert (held_reply != null);
                stdout.printf ("%s\n", held_reply);
                held_reply = null;
                hold = "";
                break;
            case "test_calls":
                result.init_array (calls);
                break;
            case "search_messages":
                var matches = new Json.Array ();
                if (args.get_string_element (1) != "empty") {
                    matches.add_int_element (args.get_int_element (0) * 100);
                    matches.add_int_element (args.get_int_element (0) * 100 + 1);
                }
                result.init_array (matches);
                break;
            case "message_ids_to_search_results":
                var search_results = new Json.Object ();
                search_results.set_object_member ("100", object_from_json (
                    "{\"id\":100,\"chatId\":10,\"chatName\":\"Archive\",\"message\":\"<literal>\",\"timestamp\":1}"));
                result.init_object (search_results);
                break;
            case "get_message":
                var msg = messages.lookup ((int) args.get_int_element (1));
                if (msg != null) result.init_object (msg);
                break;
            case "send_reaction":
                var msg = messages.lookup ((int) args.get_int_element (1));
                assert (msg != null);
                var emojis = args.get_array_element (2);
                if (emojis.get_length () == 0) {
                    msg.set_null_member ("reactions");
                } else {
                    assert (emojis.get_length () == 1);
                    var entry = new Json.Object ();
                    entry.set_string_member ("emoji", emojis.get_string_element (0));
                    entry.set_int_member ("count", 1);
                    entry.set_boolean_member ("isFromSelf", true);
                    var totals = new Json.Array ();
                    totals.add_object_element (entry);
                    var contacts = new Json.Object ();
                    contacts.set_array_member ("1", emojis);
                    var reactions = new Json.Object ();
                    reactions.set_array_member ("reactions", totals);
                    reactions.set_object_member ("reactionsByContact", contacts);
                    msg.set_object_member ("reactions", reactions);
                }
                result.init_int (200);
                break;
            case "get_message_reactions":
                var msg = messages.lookup ((int) args.get_int_element (1));
                assert (msg != null);
                if (msg.has_member ("reactions")) result = msg.get_member ("reactions").copy ();
                break;
            case "resend_messages":
                var ids = args.get_array_element (1);
                assert (ids.get_length () == 1);
                var msg = messages.lookup ((int) ids.get_int_element (0));
                assert (msg != null && msg.get_int_member ("state") == 24);
                assert (msg.get_int_member ("fromId") == 1);
                assert (!msg.get_boolean_member ("isInfo"));
                msg.set_int_member ("state", 20);
                msg.set_null_member ("error");
                break;
            case "get_blob_dir":
                string? path = Environment.get_variable ("PARLA_TEST_DISK_PATH");
                if (path != null) result.init_string (path);
                break;
            case "get_account_file_size": result.init_int (0); break;
            case "get_connectivity_html": result.init_string (""); break;
            default:
                error ("Unexpected retry fixture RPC: %s", method);
            }
        }
        var response = new Json.Object ();
        response.set_string_member ("jsonrpc", "2.0");
        response.set_int_member ("id", request.get_int_member ("id"));
        if (failure != null) {
            var err = new Json.Object ();
            err.set_int_member ("code", -32000);
            err.set_string_member ("message", failure);
            response.set_object_member ("error", err);
        } else {
            response.set_member ("result", result);
        }
        var node = new Json.Node (Json.NodeType.OBJECT);
        node.set_object (response);
        string reply = Json.to_string (node, false);
        if (method == hold) {
            assert (held_reply == null);
            held_reply = reply;
        } else {
            stdout.printf ("%s\n", reply);
        }
        stdout.flush ();
    }
    return 0;
}

private async Message retry_fixture (RpcClient rpc, int id = 100,
                                    int state = 24, int sender = 1,
                                    bool info = false) throws Error {
    var obj = new Json.Object ();
    obj.set_int_member ("id", id);
    obj.set_int_member ("chatId", 10);
    obj.set_int_member ("fromId", sender);
    obj.set_int_member ("state", state);
    obj.set_boolean_member ("isInfo", info);
    obj.set_string_member ("text", "Keep the original message");
    obj.set_string_member ("error", "Relay unavailable <offline> & retry later");
    obj.set_string_member ("viewType", id == 101 ? "File" : "Text");
    if (id == 101) {
        obj.set_string_member ("file", "/missing/attachment.pdf");
        obj.set_string_member ("fileName", "attachment.pdf");
    }
    var params = new Json.Array ();
    params.add_object_element (obj);
    var node = new Json.Node (Json.NodeType.ARRAY);
    node.set_array (params);
    yield rpc.call ("test_message", node);
    return RpcParsers.parse_message (obj);
}

private async uint retry_call_count (RpcClient rpc, string method) throws Error {
    var result = yield rpc.call ("test_calls", Params.begin ().build ());
    var calls = result.get_array ();
    uint count = 0;
    for (uint i = 0; i < calls.get_length (); i++) {
        if (calls.get_object_element (i).get_string_member ("method") == method)
            count++;
    }
    return count;
}

private async void check_message_retry () {
    var rpc = new RpcClient ();
    try {
        yield rpc.start ({ test_executable, "--fake-retry" });
        rpc.account_id = 1;
        // Error text is nullable and survives the copies used to rebind rows.
        var msg = yield retry_fixture (rpc);
        assert (msg.error == "Relay unavailable <offline> & retry later");
        assert (msg.dup ().error == msg.error);
        assert (RpcParsers.parse_message (object_from_json ("{}")).error == null);
        assert (RpcParsers.parse_message (object_from_json ("{\"error\":null}")).error == null);
        assert (RpcParsers.parse_message (object_from_json ("{\"error\":\"\"}")).error == "");

        // Incoming, info, draft, preparing, pending, delivered and read messages
        // must never reach resend_messages, even from a stale menu/dialog.
        foreach (int state in new int[] { 0, 10, 13, 16, 18, 19, 20, 26, 28 }) {
            msg = yield retry_fixture (rpc, 100, state);
            assert (!msg.can_retry);
            assert (!(yield rpc.retry_failed_message_for (1, 100)));
        }
        msg = yield retry_fixture (rpc, 100, 24, 42);
        assert (!msg.can_retry && !(yield rpc.retry_failed_message_for (1, 100)));
        msg = yield retry_fixture (rpc, 100, 24, 1, true);
        assert (!msg.can_retry && !(yield rpc.retry_failed_message_for (1, 100)));
        assert (!(yield rpc.retry_failed_message_for (1, 999)));
        assert (!(yield rpc.retry_failed_message_for (0, 100)));
        assert (!(yield rpc.retry_failed_message_for (1, 0)));
        assert ((yield retry_call_count (rpc, "resend_messages")) == 0);

        foreach (int id in new int[] { 100, 101 }) {
            msg = yield retry_fixture (rpc, id);
            assert (msg.can_retry);
            assert (yield rpc.retry_failed_message_for (1, id));
            var updated = yield rpc.fetch_message_for (1, id);
            assert (updated.id == id && updated.is_pending && !updated.can_retry);
            assert (updated.text == msg.text && updated.file_path == msg.file_path);
            assert (updated.error == null);
            assert (!(yield rpc.retry_failed_message_for (1, id)));
        }
        assert ((yield retry_call_count (rpc, "resend_messages")) == 2);

        // Lock spans both the eligibility fetch and native resend. Changing the
        // active profile mid-flight must not change either request's account.
        foreach (string hold in new string[] { "get_message", "resend_messages" }) {
            yield retry_fixture (rpc);
            yield rpc.call ("test_hold", Params.begin ().add_string (hold).build ());
            uint before = yield retry_call_count (rpc, hold);
            bool finished = false;
            rpc.retry_failed_message_for.begin (1, 100, (o, res) => {
                try { assert (rpc.retry_failed_message_for.end (res)); }
                catch (Error e) { error ("Retry race: %s", e.message); }
                finished = true;
            });
            for (int i = 0; i < 100 && (yield retry_call_count (rpc, hold)) == before; i++)
                yield nap (10);
            assert (!finished && rpc.is_retrying_message_for (1, 100));
            assert (!(yield rpc.retry_failed_message_for (1, 100)));
            rpc.account_id = 2;
            yield rpc.call ("test_release", Params.begin ().build ());
            for (int i = 0; i < 100 && !finished; i++) yield nap (10);
            assert (finished && !rpc.is_retrying_message_for (1, 100));
        }
        assert ((yield retry_call_count (rpc, "resend_messages")) == 4);
        var result = yield rpc.call ("test_calls", Params.begin ().build ());
        var calls = result.get_array ();
        for (uint i = 0; i < calls.get_length (); i++)
            assert (calls.get_object_element (i).get_array_member ("params").get_int_element (0) == 1);

        // Both preflight and resend errors release the lock and retain useful
        // error text. A subsequent attempt can succeed.
        foreach (string method in new string[] { "get_message", "resend_messages" }) {
            yield retry_fixture (rpc);
            yield rpc.call ("test_fail", Params.begin ().add_string (method).build ());
            bool failed = false;
            try { yield rpc.retry_failed_message_for (1, 100); }
            catch (Error e) {
                failed = true;
                assert (e.message.contains ("Relay unavailable <offline> & retry later"));
            }
            assert (failed && !rpc.is_retrying_message_for (1, 100));
            assert (yield rpc.retry_failed_message_for (1, 100));
        }
    } catch (Error e) { error ("Message retry: %s", e.message); }
    rpc.stop ();
}

public void test_message_retry () {
    var loop = new MainLoop ();
    check_message_retry.begin (() => { loop.quit (); });
    loop.run ();
}

private Gtk.Widget? retry_widget (Gtk.Widget root, string label) {
    var button = root as Gtk.Button;
    var row = root as Adw.ActionRow;
    var text = root as Gtk.Label;
    if ((button != null && button.label == label) || (row != null && row.title == label)
            || (text != null && text.get_text () == label))
        return root;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = retry_widget (child, label);
        if (found != null) return found;
    }
    return null;
}

private async void check_receipts (Dc.Window window, RpcClient rpc, MessageActions actions) throws Error {
    var msg = yield retry_fixture (rpc, 102, 28);
    actions.chat_type = "Group";
    var dialog = new MessageDetailsDialog (window, rpc, actions, msg, null);
    dialog.present (window);
    for (int i = 0; i < 100 && (yield retry_call_count (rpc, "get_message_read_receipts")) == 0; i++)
        yield nap (10);
    assert ((yield retry_call_count (rpc, "get_message_read_receipts")) == 1);
    assert (retry_widget (dialog.child, "Alice") == null);

    // Updating a different profile must not disclose names from that account.
    yield rpc.call ("test_receipts", Params.begin ().add_int (42).add_int (99).build ());
    window.message_info_changed (2, 10);
    assert ((yield retry_call_count (rpc, "get_message_read_receipts")) == 1);
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && retry_widget (dialog.child, "Alice") == null; i++) yield nap (10);
    var reader = retry_widget (dialog.child, "Alice") as Adw.ActionRow;
    assert (reader != null && reader.activatable && !reader.use_markup);
    assert (reader.subtitle.contains (new DateTime.from_unix_local (1700000000).format ("%H:%M:%S")));
    assert (retry_widget (dialog.child, "Contact 99") != null);

    assert (reader.grab_focus ());
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && (yield retry_call_count (rpc, "get_message_read_receipts")) < 3; i++)
        yield nap (10);
    yield nap (50);
    assert (reader == retry_widget (dialog.child, "Alice") && reader.has_focus);

    // A held reply must not outlive the active profile, even if it switches back.
    yield rpc.call ("test_receipts", Params.begin ().add_int (43).build ());
    yield rpc.call ("test_hold", Params.begin ().add_string ("get_message_read_receipts").build ());
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && (yield retry_call_count (rpc, "get_message_read_receipts")) < 4; i++)
        yield nap (10);
    rpc.account_id = 2;
    rpc.account_id = 1;
    yield rpc.call ("test_release", Params.begin ().build ());
    yield nap (100);
    assert (retry_widget (dialog.child, "Bob") == null);
    dialog.close ();

    // A channel owner may see counts, never individual readers.
    actions.chat_type = "OutBroadcast";
    var channel = new MessageDetailsDialog (window, rpc, actions, msg, null);
    channel.present (window);
    window.message_info_changed (1, 10);
    yield nap (100);
    assert ((yield retry_call_count (rpc, "get_message_read_receipts")) == 4);
    channel.close ();

    actions.chat_type = "Single";
    var direct = new MessageDetailsDialog (window, rpc, actions, msg, null);
    direct.present (window);
    for (int i = 0; i < 100 && retry_widget (direct.child, "Bob") == null; i++) yield nap (10);
    assert (retry_widget (direct.child, "Bob") != null);
    yield rpc.call ("test_receipts", Params.begin ().build ());
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && retry_widget (direct.child, "Bob") != null; i++) yield nap (10);
    assert (retry_widget (direct.child, "Bob") == null);
    direct.close ();
    yield check_receipt_burst (window, rpc, actions, msg);
}

private async void check_receipt_burst (Dc.Window window, RpcClient rpc,
                                        MessageActions actions, Message msg) throws Error {
    // A burst during a held request must produce only one trailing refresh.
    // The local member is not looked up remotely and changes keep row focus.
    var roster = new MentionRoster ();
    roster.add_member (new MentionMember (42, "Roster Alice", "alice@example.invalid"));
    actions.chat_type = "Group";
    var ids = Params.begin ().add_int (42);
    for (int id = 200; id < 400; id++) ids.add_int (id);
    yield rpc.call ("test_receipts", ids.build ());
    uint batches = yield retry_call_count (rpc, "get_contacts_by_ids");
    var group = new MessageDetailsDialog (window, rpc, actions, msg, roster);
    group.present (window);
    for (int i = 0; i < 200 && retry_widget (group.child, "Reader 399") == null; i++) yield nap (10);
    assert (retry_widget (group.child, "Reader 399") != null);
    assert ((yield retry_call_count (rpc, "get_contacts_by_ids")) == batches + 1);
    var calls = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ();
    for (uint i = calls.get_length (); i > 0; i--) {
        var request = calls.get_object_element (i - 1);
        if (request.get_string_member ("method") != "get_contacts_by_ids") continue;
        var missing = request.get_array_member ("params").get_array_element (1);
        assert (missing.get_length () == 200);
        for (uint j = 0; j < 200; j++) assert (missing.get_int_element (j) == 200 + j);
        break;
    }
    var alice = retry_widget (group.child, "Roster Alice") as Adw.ActionRow;
    assert (alice != null && alice.grab_focus ());
    uint before = yield retry_call_count (rpc, "get_message_read_receipts");
    yield rpc.call ("test_hold", Params.begin ().add_string ("get_message_read_receipts").build ());
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && (yield retry_call_count (rpc, "get_message_read_receipts")) == before; i++)
        yield nap (10);
    assert ((yield retry_call_count (rpc, "get_message_read_receipts")) == before + 1);
    yield rpc.call ("test_receipts", Params.begin ().add_int (42).add_int (43).build ());
    for (int i = 0; i < 1000; i++) window.message_info_changed (1, 10);
    yield rpc.call ("test_release", Params.begin ().build ());
    for (int i = 0; i < 200 && retry_widget (group.child, "Bob") == null; i++) yield nap (10);
    assert (retry_widget (group.child, "Bob") != null);
    assert (retry_widget (group.child, "Reader 399") == null);
    assert (alice.has_focus && retry_widget (group.child, "Roster Alice") == alice);
    assert ((yield retry_call_count (rpc, "get_message_read_receipts")) == before + 2);

    // Keep confirmed readers on an RPC error. An unchanged receipt must
    // be resolved again after a temporary contact lookup failure.
    yield rpc.call ("test_receipts", Params.begin ().add_int (42).add_int (400).build ());
    yield rpc.call ("test_fail", Params.begin ().add_string ("get_message_read_receipts").build ());
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && (yield retry_call_count (rpc, "get_message_read_receipts")) < before + 3; i++)
        yield nap (10);
    assert (retry_widget (group.child, "Bob") != null);
    yield rpc.call ("test_fail", Params.begin ().add_string ("get_contacts_by_ids").build ());
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && retry_widget (group.child, "Contact 400") == null; i++) yield nap (10);
    assert (retry_widget (group.child, "Contact 400") != null);
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && retry_widget (group.child, "Reader 400") == null; i++) yield nap (10);
    assert (retry_widget (group.child, "Reader 400") != null);
    assert (retry_widget (group.child, "Contact 400") == null);

    // Close with a contact lookup in flight. Late replies and row activation
    // handlers must not keep the entire dialog alive.
    batches = yield retry_call_count (rpc, "get_contacts_by_ids");
    yield rpc.call ("test_receipts", Params.begin ().add_int (401).build ());
    yield rpc.call ("test_hold", Params.begin ().add_string ("get_contacts_by_ids").build ());
    window.message_info_changed (1, 10);
    for (int i = 0; i < 100 && (yield retry_call_count (rpc, "get_contacts_by_ids")) == batches; i++)
        yield nap (10);
    assert ((yield retry_call_count (rpc, "get_contacts_by_ids")) == batches + 1);
    var released = WeakRef (group);
    group.force_close ();
    group = null;
    yield rpc.call ("test_release", Params.begin ().build ());
    for (int i = 0; i < 100 && released.get () != null; i++) yield nap (10);
    assert (released.get () == null);
}

private async void check_retry_ui (Dc.Application app, Dc.Window window) {
    try {
        for (int i = 0; i < 100 && app.rpc.account_id == 0; i++) yield nap (50);
        assert (app.rpc.account_id == 1);
        var rpc = app.rpc;
        var settings = new SettingsManager ();
        var store = new GLib.ListStore (typeof (Message));
        var pinned = new PinnedMessagesManager (store, settings);
        var compose = new ComposeBar ();
        var actions = new MessageActions (window, rpc, store, pinned, compose, settings);
        var msg = yield retry_fixture (rpc, 101);
        store.append (msg);
        var dialog = new MessageDetailsDialog (window, rpc, actions, msg, null);
        dialog.present (window);
        var button = retry_widget (dialog.child, "Retry") as Gtk.Button;
        var delivery = retry_widget (dialog.child, "Delivery") as Adw.ActionRow;
        var err = retry_widget (dialog.child, "Error") as Adw.ActionRow;
        assert (button != null && button.visible && button.sensitive);
        assert (err.visible && !err.use_markup && err.subtitle == msg.error);
        assert (delivery.subtitle == "Failed");

        // Failure keeps the explanation and makes the button available again.
        yield rpc.call ("test_fail", Params.begin ().add_string ("resend_messages").build ());
        button.clicked ();
        assert (!button.sensitive);
        for (int i = 0; i < 100 && !button.sensitive; i++) yield nap (10);
        assert (button.visible && button.sensitive && err.visible);
        assert (delivery.subtitle == "Failed" && err.subtitle == msg.error);
        string failure = "Could not retry message: RPC resend_messages: " + msg.error;
        for (int i = 0; i < 100 && retry_widget (dialog.child, failure) == null; i++)
            yield nap (10);
        assert (retry_widget (dialog.child, failure) != null);

        // Two activations while core is busy must only queue one native retry.
        yield rpc.call ("test_hold", Params.begin ().add_string ("resend_messages").build ());
        button.clicked ();
        button.clicked ();
        for (int i = 0; i < 100 && (yield retry_call_count (rpc, "resend_messages")) < 2; i++)
            yield nap (10);
        assert (!button.sensitive && button.label == "Retrying…");
        yield rpc.call ("test_release", Params.begin ().build ());
        for (int i = 0; i < 100 && button.visible; i++) yield nap (10);
        assert (!button.visible && !err.visible);
        assert (delivery.subtitle == "Pending");
        assert (find_message (store, 101).is_pending);
        assert ((yield retry_call_count (rpc, "resend_messages")) == 2);
        dialog.close ();

        yield check_receipts (window, rpc, actions);

        // A callback from the previous profile cannot overwrite its cached row.
        msg = yield retry_fixture (rpc, 101);
        store.splice (0, 1, new Object[] { msg });
        yield rpc.call ("test_hold", Params.begin ().add_string ("resend_messages").build ());
        bool finished = false;
        actions.retry_message.begin (101, (o, res) => {
            assert (actions.retry_message.end (res) == null);
            finished = true;
        });
        for (int i = 0; i < 100 && (yield retry_call_count (rpc, "resend_messages")) < 3; i++)
            yield nap (10);
        rpc.account_id = 2;
        yield rpc.call ("test_release", Params.begin ().build ());
        for (int i = 0; i < 100 && !finished; i++) yield nap (10);
        assert (finished && find_message (store, 101).is_failed);
        rpc.stop ();
        window.destroy ();
        stdout.printf ("Retry details, literal errors, duplicate activation, state refresh and profile switch: PASS\n");
    } catch (Error e) { error ("Retry UI: %s", e.message); }
}

public int run_retry_ui_test () {
    Adw.init ();
    var app = new Dc.Application ();
    app.flags |= ApplicationFlags.NON_UNIQUE;
    try { app.register (null); }
    catch (Error e) { error ("Register retry test: %s", e.message); }
    var window = new Dc.Window (app);
    window.present ();
    var loop = new MainLoop ();
    check_retry_ui.begin (app, window, () => { loop.quit (); });
    loop.run ();
    return 0;
}
