using Dc;

private string test_executable;

private void test_batch_message () {
    var map = object_from_json ("""{"1":{"id":1},"2":{"kind":"message","id":2},
        "3":{"kind":"loadingError"},"4":null,"5":false}""");
    assert (RpcParsers.batch_message (map, 1).id == 1);
    assert (RpcParsers.batch_message (map, 2).id == 2);
    for (int id = 3; id <= 6; id++) assert (RpcParsers.batch_message (map, id) == null);
}

private void test_bulk_removal () {
    var store = new GLib.ListStore (typeof (Message));
    for (int i = 1; i <= 5; i++) store.append (new Message () { id = i });
    var middle = store.get_item (2);
    int changes = 0;
    store.items_changed.connect ((pos, removed, added) => {
        assert (pos == 1 && removed == 3 && added == 1);
        changes++;
    });
    ConversationView.remove_message_ids (store, { 4, 2, 7, 2 });
    ConversationView.remove_message_ids (store, { 4 });
    assert (changes == 1 && store.get_n_items () == 3);
    assert (store.get_item (1) == middle);
}

private void test_message_key_comparison () {
    string alice = "2E6F A2CB 23B5 32D7 2863\n4B58 64B0 8F61 A9ED 9443";
    string bob = "CCCB 5AA9 F6E1 141C 9431\n65F1 DB18 B18C BCF7 0487";
    string v6 = "0123 4567 89AB CDEF 0123\n4567 89AB CDEF 0123 4567\n"
        + "89AB CDEF 0123 4567 89AB\nCDEF";
    string first = "\n\nAlice (alice@example.org):\n" + alice;
    string second = "\n\nBob (bob@example.org):\n" + bob;
    string peer_v6 = "\n\nBob (bob@example.org):\n" + v6.down ();
    var fingerprints = MessageKeyComparison.read_fingerprints ("Informations" + first + second);
    assert (fingerprints.length == 2 && fingerprints[0] == alice && fingerprints[1] == bob);
    string code = MessageKeyComparison.emoji_code (fingerprints[0], fingerprints[1]);
    assert (code == "🐵 ⚽ 🎸 🚁 🐧\n🐼 🐙 🌵 🐻 🐭");
    assert (MessageKeyComparison.emoji_code (bob, alice) == code);

    // Recent Core versions omit the parenthesized addresses. Both ends
    // should get the same code, regardless of labels and relay metadata.
    string modern = "Messages are end-to-end encrypted.\nFingerprints:\n\nMe:\n" + alice
        + "\n\nbob@example.org:\n" + bob + "\n\nRelays:\nbob@example.org";
    fingerprints = MessageKeyComparison.read_fingerprints (modern);
    assert (fingerprints.length == 2 && fingerprints[0] == alice && fingerprints[1] == bob);
    assert (MessageKeyComparison.emoji_code (fingerprints[0], fingerprints[1]) == code);
    string reverse = "Empremtes:\n\nJo:\n" + bob + "\n\nÀlice:\n" + alice;
    fingerprints = MessageKeyComparison.read_fingerprints (reverse);
    assert (fingerprints.length == 2);
    assert (MessageKeyComparison.emoji_code (fingerprints[0], fingerprints[1]) == code);
    assert (MessageKeyComparison.read_fingerprints (reverse + "\n\nExtra:\n" + v6).length == 0);
    assert (MessageKeyComparison.read_fingerprints (reverse + "0").length == 0);

    fingerprints = MessageKeyComparison.read_fingerprints ("Information" + peer_v6 + first
        + "\n\nRelays:\nbob@example.org");
    assert (fingerprints.length == 2 && fingerprints[0] == v6 && fingerprints[1] == alice);
    assert (MessageKeyComparison.emoji_code (alice, v6) != code);
    assert (MessageKeyComparison.read_fingerprints ("No encryption." + first).length == 0);
    assert (MessageKeyComparison.read_fingerprints (first + second + peer_v6).length == 0);
    assert (MessageKeyComparison.read_fingerprints (first + first).length == 0);
}

private void test_update_versions () {
    assert (RpcInstaller.is_newer_version ("v0.10.0", "0.9.9"));
    assert (RpcInstaller.is_newer_version ("v0.10.3", "0.10.2"));
    assert (RpcInstaller.is_newer_version ("v1.0.0", "0.99.99"));
    assert (!RpcInstaller.is_newer_version ("v0.10.2", "0.10.2"));
    assert (!RpcInstaller.is_newer_version ("v0.10", "0.10.0"));
    assert (!RpcInstaller.is_newer_version ("v0.9.9", "0.10.2"));
    assert (!RpcInstaller.is_newer_version ("v0.10.1", "0.10.2-dev"));
    assert (!RpcInstaller.is_newer_version ("nightly", "0.10.2"));
    assert (!RpcInstaller.is_newer_version ("v0.10.3", "unknown"));
    assert (!RpcInstaller.is_newer_version ("v0..11", "0.10.2"));
}

private async void nap (uint milliseconds) {
    Timeout.add (milliseconds, nap.callback);
    yield;
}

#if WEBXDC
private async void check_webxdc_cards () {
    var rpc = new RpcClient ();
    try {
        yield rpc.start ({ test_executable, "--fake-core" });
        var settings = new SettingsManager ();
        Webxdc.setup (rpc, settings);
        rpc.account_id = 1;
        assert ((yield Webxdc.card_info (1, 9)).name == null);
        assert ((yield Webxdc.card_info (1, 9)).name == "Profile 1");
        var card = yield Webxdc.card_info (1, 7);
        assert (card.name == "Profile 1");
        rpc.account_id = 2;
        card = yield Webxdc.card_info (2, 7);
        assert (card.name == "Profile 2");

        // A pending card response must not recreate cache state after removal.
        rpc.account_id = 1;
        bool card_finished = false;
        Webxdc.card_info.begin (1, 8, (obj, res) => {
            var removed = Webxdc.card_info.end (res);
            assert (removed.name == null);
            card_finished = true;
        });
        Webxdc.forget_account (rpc, 1);
        yield rpc.call ("release_card", Params.begin ().build ());
        rpc.account_id = 2;
        card = yield Webxdc.card_info (2, 8);
        assert (card.name == "Profile 2" && card_finished);
    } catch (Error e) {
        error ("%s", e.message);
    }
    rpc.stop ();
}

private void test_webxdc_cards () {
    var loop = new MainLoop ();
    check_webxdc_cards.begin ((obj, res) => {
        check_webxdc_cards.end (res);
        loop.quit ();
    });
    loop.run ();
}
#endif

private async int network_hint_count (RpcClient rpc) throws Error {
    var calls = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ();
    int count = 0;
    for (uint i = 0; i < calls.get_length (); i++) {
        var call = calls.get_object_element (i);
        if (call.get_string_member ("method") == "maybe_network") {
            assert (call.get_array_member ("params").get_length () == 0);
            count++;
        }
    }
    return count;
}

private async void check_network_hints (string server, string address) {
    var core = new CoreSession ();
    var hints = new NetworkHints (core);
    var monitor = NetworkMonitor.get_default ();
    try {
        var bus = yield new DBusConnection.for_address (address,
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        bool acquired = false;
        uint owner = Bus.own_name_on_connection (bus, "org.freedesktop.login1",
            BusNameOwnerFlags.NONE, () => { acquired = true; });
        for (int i = 0; !acquired && i < 100; i++) yield nap (10);
        assert (acquired);
        yield hints.start ();
        monitor.network_changed (true); // No engine yet.
        yield nap (400);
        yield core.rpc.start ({ server, "--fake-core", "network" });
        // The first reply is held. A second burst gets one trailing call.
        for (int i = 0; i < 1000; i++) monitor.network_changed (true);
        for (int i = 0; i < 100 && (yield network_hint_count (core.rpc)) == 0; i++) yield nap (10);
        assert ((yield network_hint_count (core.rpc)) == 1);
        for (int i = 0; i < 1000; i++) monitor.network_changed (true);
        yield nap (400);
        assert ((yield network_hint_count (core.rpc)) == 1);
        yield core.rpc.call ("release_held", Params.begin ().build ());
        for (int i = 0; i < 100 && (yield network_hint_count (core.rpc)) < 2; i++) yield nap (10);
        assert ((yield network_hint_count (core.rpc)) == 2);

        // A replaced engine gets subsequent hints, but the explicit offline
        // setting must never be overridden.
        core.reset_rpc ();
        yield core.rpc.start ({ server, "--fake-core" });
        bus.emit_signal (null, "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
            "PrepareForSleep", new Variant ("(b)", true));
        yield nap (400);
        assert ((yield network_hint_count (core.rpc)) == 0);
        bus.emit_signal (null, "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
            "PrepareForSleep", new Variant ("(b)", false));
        for (int i = 0; i < 100 && (yield network_hint_count (core.rpc)) == 0; i++) yield nap (10);
        assert ((yield network_hint_count (core.rpc)) == 1);
        monitor.network_changed (true);
        monitor.network_changed (false);
        yield nap (400);
        assert ((yield network_hint_count (core.rpc)) == 1);
        yield core.set_offline (true);
        monitor.network_changed (true);
        yield nap (400);
        assert (core.is_offline && (yield network_hint_count (core.rpc)) == 1);
        Bus.unown_name (owner);
        hints.close ();
        core.rpc.stop ();
    } catch (Error e) { error ("Network hints: %s", e.message); }
}

private int run_network_hints_test (string server) {
    // Use a private bus. Never request the login manager's name on the host.
    var bus = new TestDBus (TestDBusFlags.NONE);
    bus.up ();
    string? address = bus.get_bus_address ();
    if (address == null || !Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", address, true))
        error ("Failed to isolate the test bus");
    var loop = new MainLoop ();
    check_network_hints.begin (server, address, () => { loop.quit (); });
    loop.run ();
    bus.down ();
    return 0;
}

private int run_fake_server (string mode) {
    int event_number = 0;
    int64 pending_seen = 0;
    int64 pending_card = 0;
    bool fail_card = true;
    int64 held_id = 0;
    string? held_result = null;
    int first_unread = 0;
    var requests = new Json.Array ();
    string? line;
    while ((line = stdin.read_line ()) != null) {
        var request = object_from_json (line);
        string method = request.get_string_member ("method");
        var args = request.get_array_member ("params");
        if (method != "test_calls") requests.add_object_element (request);
        if (method == "init_transports" && mode != "latest") {
            stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%s,\"error\":{\"code\":%d,\"message\":\"%s\"}}\n",
                request.get_int_member ("id").to_string (), mode == "legacy" ? -32601 : -32000,
                mode == "legacy" ? "Method not found" : "Relay unavailable");
            stdout.flush ();
            continue;
        }
        string result;
        switch (method) {
        case "get_system_info":
            result = mode.has_prefix ("v2.")
                ? """{"deltachat_core_version":"%s"}""".printf (mode) : "{}";
            break;
        case "place_outgoing_call":
            if (args.get_string_element (2) == "rejected") {
                stdout.printf ("""{"jsonrpc":"2.0","id":%s,"error":{"code":-32602,"message":"Invalid offer"}}""" + "\n",
                    request.get_int_member ("id").to_string ());
                stdout.flush ();
                continue;
            }
            result = "123";
            break;
        case "lookup_contact_id_by_addr":
        case "create_contact":
            assert (mode == "v2.69.0" || mode == "unknown");
            result = method == "create_contact" ? "47" : "null";
            break;
        case "get_contact_ids":
            assert (args.get_int_element (0) == 7 && args.get_int_element (1) == 0);
            string query = args.get_string_element (2);
            result = query == "alice@example.org" ? "[40,41]"
                : query == "shared@example.org" ? "[42,43]" : "[40]";
            break;
        case "get_contact":
            assert (args.get_int_element (0) == 7);
            int id = (int) args.get_int_element (1);
            result = id == 40 ? """{"address":"malice@example.org"}"""
                : id == 41 ? """{"address":"Alice@example.org"}"""
                : """{"address":"shared@example.org"}""";
            break;
        case "get_chat_securejoin_qr_code":
            result = "\"https://i.delta.chat/#original\"";
            break;
        case "get_backup_qr_svg":
            assert (args.get_length () == 1 && args.get_int_element (0) == 7);
            result = "\"<backup/>\"";
            break;
        case "create_qr_svg":
            if (mode == "v2.44.0") {
                stdout.printf ("""{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"Method not found"}}""" + "\n",
                    request.get_int_member ("id").to_string ());
                stdout.flush ();
                continue;
            }
            if (args.get_length () == 2 && mode != "latest") {
                stdout.printf ("""{"jsonrpc":"2.0","id":%s,"error":{"code":%d,"message":"%s"}}""" + "\n",
                    request.get_int_member ("id").to_string (), mode == "legacy" ? -32602 : -1,
                    mode == "legacy" ? "This method takes an array of 1 arguments" : "Account not found");
                stdout.flush ();
                continue;
            }
            result = "\"<svg/>\"";
            break;
        case "get_webxdc_info":
            if (args.get_int_element (1) == 9 && fail_card) {
                fail_card = false;
                stdout.printf ("""{"jsonrpc":"2.0","id":%s,"error":{"code":-32000,"message":"offline"}}""" + "\n",
                    request.get_int_member ("id").to_string ());
                stdout.flush ();
                continue;
            }
            int account_id = (int) args.get_int_element (0);
            if (account_id == 1 && args.get_int_element (1) == 8) {
                pending_card = request.get_int_member ("id");
                continue;
            }
            result = """{"name":"Profile %d"}""".printf (account_id);
            break;
        case "release_card":
            assert (pending_card != 0);
            stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%s,\"result\":{\"name\":\"Old profile\"}}\n",
                pending_card.to_string ());
            pending_card = 0;
            result = "null";
            break;
        case "get_message":
            result = """{"id":42,"chatId":10,"text":"Hello","viewType":"Text"}""";
            break;
        case "get_full_chat_by_id":
        case "get_config":
            result = method == "get_config" ? "\"Work\"" : """{"name":"Team","isMuted":false}""";
            // Hold the first lookup so the test can withdraw an item meanwhile.
            if (mode == "delayed-notification" && held_result == null) {
                held_id = request.get_int_member ("id");
                held_result = result;
                continue;
            }
            break;
        case "maybe_network":
            assert (args.get_length () == 0);
            if (mode == "network" && held_result == null) {
                held_id = request.get_int_member ("id");
                held_result = "null";
                continue;
            }
            result = "null";
            break;
        case "stop_io_for_all_accounts": result = "null"; break;
        case "release_held":
            assert (held_id != 0);
            stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%s,\"result\":%s}\n",
                held_id.to_string (), held_result);
            held_id = 0;
            result = "null";
            break;
        case "get_all_accounts":
            result = "[{\"id\":2},{\"id\":1}]";
            break;
        case "is_configured": result = "true"; break;
        case "select_account": result = "null"; break;
        case "markseen_msgs":
            if (mode == "read-race") {
                pending_seen = request.get_int_member ("id");
                continue;
            }
            first_unread = 0;
            result = "null";
            break;
        case "release_read":
            assert (pending_seen != 0);
            stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%s,\"result\":null}\n", pending_seen.to_string ());
            pending_seen = 0;
            first_unread = 0;
            result = "null";
            break;
        case "markfresh_chat":
            assert (pending_seen == 0);
            first_unread = 42;
            result = "null";
            break;
        case "marknoticed_chat": result = "null"; break;
        case "get_first_unread_message_of_chat":
            result = first_unread > 0 ? first_unread.to_string () : "null";
            break;
        case "init_transports": result = "null"; break;
        case "add_transport_from_qr":
            assert (mode == "legacy");
            result = "null";
            break;
        case "check_qr":
            string qr = args.get_string_element (1);
            result = qr.has_prefix ("DCACCOUNT:") ? "{\"kind\":\"account\"}"
                : qr.has_prefix ("DCLOGIN:") ? "{\"kind\":\"login\"}"
                : "{\"kind\":\"askVerifyContact\"}";
            break;
        case "test_calls":
            var node = new Json.Node (Json.NodeType.ARRAY);
            node.set_array (requests);
            var generator = new Json.Generator ();
            generator.set_root (node);
            result = generator.to_data (null);
            break;
        case "delete_transport":
        case "set_transport_unpublished":
            if (args.get_string_element (1) == "last@relay.example") {
                stdout.printf ("""{"jsonrpc":"2.0","id":%s,"error":{"code":-1,"message":"Last relay"}}""" + "\n",
                    request.get_int_member ("id").to_string ());
                stdout.flush ();
                continue;
            }
            result = "null";
            break;
        case "list_transports":
            result = args.get_int_element (0) == 1
                ? "[{\"addr\":\"one@relay.example\"},{\"addr\":\"two@relay.example\"}]"
                : "[]";
            break;
        case "get_next_event":
            if (mode == "delete-notification") {
                if (event_number++ > 0) continue;
                result = """{"contextId":2,"event":{"kind":"MsgDeleted","chatId":10,"msgId":7}}""";
                break;
            }
            if (mode == "read-events") {
                string[] kinds = { "MsgsNoticed", "ChatlistItemChanged", "ChatlistChanged" };
                if (event_number >= kinds.length) continue;
                string kind = kinds[event_number++];
                result = "{\"contextId\":1,\"event\":{\"kind\":\"%s\"%s}}"
                    .printf (kind, kind == "ChatlistChanged" ? "" : ",\"chatId\":10");
                break;
            }
            if (event_number >= 4) continue;
            string kind = event_number < 2 ? "TransportsModified" : "PinnedMessagesChanged";
            result = "{\"contextId\":%d,\"event\":{\"kind\":\"%s\",\"chatId\":10}}"
                .printf (event_number++ % 2 == 0 ? 2 : 1, kind);
            break;
        default:
            stderr.printf ("Unexpected RPC method: %s\n", method);
            return 1;
        }
        stdout.printf ("{\"jsonrpc\":\"2.0\",\"id\":%s,\"result\":%s}\n",
            request.get_int_member ("id").to_string (), result);
        stdout.flush ();
    }
    return 0;
}

private Json.Object object_from_json (string text) {
    var parser = new Json.Parser ();
    try { parser.load_from_data (text); }
    catch (Error e) { error ("Invalid fixture: %s", e.message); }
    return parser.get_root ().get_object ();
}

private void test_presence () {
    foreach (string freshness in new string[] {
        "RecentlySeen", "Normal", "Old", "FutureValue"
    }) {
        var obj = object_from_json (
            "{\"freshness\":\"%s\",\"wasSeenRecently\":true}".printf (freshness));
        bool recent = freshness == "RecentlySeen";
        assert (RpcParsers.parse_contact (42, obj).was_seen_recently == recent);
        assert (RpcParsers.parse_chat_item (10, obj).was_seen_recently == recent);
        var message = new Json.Object ();
        message.set_object_member ("sender", obj);
        assert (RpcParsers.parse_message (message).sender_was_seen_recently == recent);
    }

    var legacy = object_from_json ("{\"wasSeenRecently\":true}");
    assert (RpcParsers.parse_contact (42, legacy).was_seen_recently);
    assert (RpcParsers.parse_chat_item (10, legacy).was_seen_recently);
    var absent = new Json.Object ();
    assert (!RpcParsers.parse_contact (42, absent).was_seen_recently);
}

private void test_chat_actions () {
    // The list and the full chat use different names for Device Messages.
    var device = object_from_json ("""{"chatType":"Single","isDeviceTalk":true}""");
    assert (RpcParsers.parse_chat_item (10, device).kind != ChatKind.DIRECT);
    assert (RpcParsers.parse_chat_kind (object_from_json (
        """{"chatType":"Single","isDeviceChat":true}""")) != ChatKind.DIRECT);
    var direct = object_from_json ("""{"chatType":"Single","isDeviceTalk":false}""");
    var entry = RpcParsers.parse_chat_item (10, direct);
    assert (entry.kind == ChatKind.DIRECT && entry.is_encrypted);
    direct.set_boolean_member ("isEncrypted", false);
    assert (!RpcParsers.parse_chat_item (10, direct).is_encrypted);

    // A cleared value from Core 2.70+ takes precedence over a legacy alias.
    entry = RpcParsers.parse_chat_item (10, object_from_json (
        """{"avatarPath":"old","isPinned":true,"isArchived":true}"""));
    assert (entry.avatar_path == "old" && entry.is_pinned && entry.is_archived);
    entry = RpcParsers.parse_chat_item (10, object_from_json (
        """{"profileImage":"new","pinned":true,"archived":true}"""));
    assert (entry.avatar_path == "new" && entry.is_pinned && entry.is_archived);
    entry = RpcParsers.parse_chat_item (10, object_from_json ("""
        {"avatarPath":"old","isPinned":true,"isArchived":true,
         "profileImage":null,"pinned":false,"archived":false}
        """));
    assert (entry.avatar_path == null && !entry.is_pinned && !entry.is_archived);

    // Leaving must be available both in the list and after reloading the chat.
    var item = object_from_json ("""{"chatType":"Group","isSelfInGroup":true}""");
    var chat = object_from_json ("""{"chatType":"Group","contactIds":[1,2],"selfInGroup":true}""");
    assert (RpcParsers.parse_chat_item (10, item).can_leave_chat);
    assert (can_leave_chat (chat));
    item.set_boolean_member ("isContactRequest", true);
    chat.set_boolean_member ("isContactRequest", true);
    assert (!RpcParsers.parse_chat_item (10, item).can_leave_chat);
    assert (!can_leave_chat (chat));
    item.set_boolean_member ("isContactRequest", false);
    chat.set_boolean_member ("isContactRequest", false);
    foreach (bool encrypted in new bool[] { true, false }) {
        item.set_boolean_member ("isEncrypted", encrypted);
        chat.set_boolean_member ("isEncrypted", encrypted);
        assert (RpcParsers.parse_chat_item (10, item).can_leave_chat == encrypted);
        assert (can_leave_chat (chat) == encrypted);
    }
    assert (!RpcParsers.parse_chat_item (10, object_from_json (
        """{"chatType":"Group","isSelfInGroup":false}""")).can_leave_chat);
    assert (!can_leave_chat (object_from_json (
        """{"chatType":"Group","contactIds":[2],"selfInGroup":false}""")));
}

private void test_message_identity () {
    // An account need not expose any address to identify its own messages.
    var self = object_from_json ("{\"fromId\":1}");
    assert (RpcParsers.parse_message (self).is_outgoing);
    var sender = object_from_json (
        "{\"sender\":{\"id\":1,\"address\":\"another@relay.example\"}}");
    assert (RpcParsers.parse_message (sender).is_outgoing);
    var other = object_from_json (
        "{\"fromId\":42,\"sender\":{\"id\":42,\"address\":\"self@relay.example\"}}");
    assert (!RpcParsers.parse_message (other).is_outgoing);
    assert (!RpcParsers.parse_message (new Json.Object ()).is_outgoing);
}

private void test_tgs_attachments () {
    var msg = RpcParsers.parse_message (object_from_json ("""
        {"file":"/tmp/blob","fileName":"sticker.tgs","viewType":"File"}
        """));
    foreach (string view_type in new string[] { "File", "Sticker" }) {
        msg.view_type = view_type;
        assert (msg.has_file && msg.is_tgs_sticker_file ());
#if GLOTTIE
        assert (msg.is_image_file () && msg.is_sticker_file ());
#else
        assert (!msg.is_image_file () && !msg.is_sticker_file ());
#endif
    }
}

private void test_video_attachments () {
    // Partial messages may only identify the video by its original filename.
    var msg = RpcParsers.parse_message (object_from_json ("""
        {"file":null,"fileName":"clip.MP4","fileMime":null,
         "viewType":"File","downloadState":"Available",
         "dimensionsWidth":1080,"dimensionsHeight":1920}
        """));
    assert (msg.has_file && !msg.has_local_file);
    assert (msg.is_video_file () && msg.can_download_full_message);
    assert (msg.dimensions_width == 1080 && msg.dimensions_height == 1920);
    var copy = msg.dup ();
    assert (copy.dimensions_width == 1080 && copy.dimensions_height == 1920);
    // A blob path need not carry the original extension either.
    msg.file_path = "/nonexistent/blob";
    assert (msg.is_video_file ());
    msg.file_name = "document.txt";
    assert (!msg.is_video_file ());
    msg.view_type = "Video";
    assert (msg.is_video_file ());
}

private void test_webxdc_info_messages () {
    var info = RpcParsers.parse_message (object_from_json ("""
        {"isInfo":true,"systemMessageType":"WebxdcInfoMessage",
         "parentId":42,"webxdcHref":"board.html#latest"}
        """));
    assert (info.webxdc_parent_id == 42 && info.webxdc_href == "board.html#latest");
    var copy = info.dup ();
    assert (copy.webxdc_parent_id == 42 && copy.webxdc_href == info.webxdc_href);
    var no_href = RpcParsers.parse_message (object_from_json ("""
        {"isInfo":true,"systemMessageType":"WebxdcInfoMessage","parentId":42,"webxdcHref":null}
        """));
    assert (no_href.webxdc_parent_id == 42 && no_href.webxdc_href == null);
    var no_parent = RpcParsers.parse_message (object_from_json ("""
        {"isInfo":true,"systemMessageType":"WebxdcInfoMessage","parentId":null}
        """));
    assert (no_parent.webxdc_parent_id == 0);
    var other = RpcParsers.parse_message (object_from_json ("""
        {"isInfo":true,"systemMessageType":"GroupNameChanged","parentId":42}
        """));
    assert (other.webxdc_parent_id == 0);
}

private void test_channel_reactions () {
    foreach (string type in new string[] { "InBroadcast", "OutBroadcast" }) {
        assert (ChatActions.is_channel (type));
        assert (string.joinv (",", ChatActions.reaction_choices (type)) == "👍,👎,❤️,😂,🙁");
    }
    assert (!ChatActions.is_channel ("Group"));
    assert (!ChatActions.is_channel ("Single"));
    var obj = object_from_json ("""
        {"reactions": {
            "reactions": [
                {"emoji":"👍","count":12,"isFromSelf":true},
                {"emoji":"❤️","count":8,"isFromSelf":false}],
            "reactionsByContact":{"1":["👍"]}
        }}
        """);
    var msg = RpcParsers.parse_message (obj);
    assert (msg.reactions == "👍:12,❤️:8");
    assert (msg.my_reactions == "👍");
    assert (msg.reaction_details.length == 2);
    assert (msg.reaction_details[0].count == 12);
    assert (msg.reaction_details[0].users.length == 1);
    assert (msg.reaction_details[1].users.length == 0);

    // Even a missing contact map must not hide aggregate counts or our vote.
    obj.get_object_member ("reactions").remove_member ("reactionsByContact");
    msg = RpcParsers.parse_message (obj);
    assert (msg.reactions == "👍:12,❤️:8");
    assert (msg.my_reactions == "👍");
    assert (msg.reaction_details[0].users.length == 0);

    // An empty aggregate list is authoritative over a stale identity map.
    obj = object_from_json ("""
        {"reactions":{"reactions":[],"reactionsByContact":{"1":["👍"]}}}
        """);
    assert (RpcParsers.parse_message (obj).reactions == null);

    // Older responses without aggregates still expose all identities.
    obj = object_from_json ("""
        {"reactions":{"reactionsByContact":{"1":["👍"],"42":["👍"]}}}
        """);
    msg = RpcParsers.parse_message (obj);
    assert (msg.reactions == "👍:2");
    assert (msg.my_reactions == "👍");
    assert (msg.reaction_details[0].users.length == 2);

    // Refresh only reactions on a copy, retaining message content and UI state.
    msg.text = "Original message";
    msg.selected = true;
    var updated = msg.dup ();
    RpcParsers.parse_reactions (object_from_json ("""
        {"reactions":[{"emoji":"👍","count":1,"isFromSelf":false}],
         "reactionsByContact":{"42":["👍"]}}
        """), updated);
    assert (updated.reactions == "👍:1" && updated.my_reactions == null);
    assert (updated.reaction_details[0].users[0].contact_id == 42);
    assert (updated.text == "Original message" && updated.selected);
    assert (msg.my_reactions == "👍" && msg.reactions == "👍:2");
    RpcParsers.parse_reactions (null, updated);
    assert (updated.reactions == null && updated.my_reactions == null);
    assert (updated.reaction_details == null);
}

private async void check_account_addresses () {
    var rpc = new RpcClient ();
    try {
        yield rpc.start ({ test_executable, "--fake-core" });
        var addresses = yield rpc.get_account_addresses (1);
        assert (addresses.length == 2);
        assert (addresses[1] == "two@relay.example");
        assert ((yield rpc.get_account_address (1)) == "one@relay.example");
        assert ((yield rpc.get_account_address (2)) == null);
        string? description;
        string? toast;
        int selected = yield AccountFinder.ensure_configured (rpc,
            " TWO@RELAY.EXAMPLE ", out description, out toast);
        assert (selected == 1);
        assert (rpc.account_id == 1);
        assert (toast == null);
    } catch (Error e) { error ("Account addresses: %s", e.message); }
    rpc.stop ();
}

private void test_account_addresses () {
    var loop = new MainLoop ();
    check_account_addresses.begin (() => { loop.quit (); });
    loop.run ();
}

private async void check_relay_removal () {
    var rpc = new RpcClient ();
    foreach (string mode in new string[] { "v2.53.0", "v2.54.0", "v2.59.0", "v2.60.0", "unknown" }) {
        try {
            yield rpc.start ({ test_executable, "--fake-core", mode });
            yield rpc.delete_transport (7, "old@relay.example");
            try {
                yield rpc.delete_transport (7, "last@relay.example");
                assert_not_reached ();
            } catch (IOError.FAILED e) { assert ("Last relay" in e.message); }
            var calls = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ();
            assert (calls.get_length () == 3); // Handshake and one request per removal
            bool unpublish = mode == "v2.54.0" || mode == "v2.59.0";
            for (uint i = 1; i < 3; i++) {
                var call = calls.get_object_element (i);
                assert (call.get_string_member ("method") == (unpublish ? "set_transport_unpublished" : "delete_transport"));
                var args = call.get_array_member ("params");
                assert (args.get_length () == (unpublish ? 3 : 2) && args.get_int_element (0) == 7);
                assert (args.get_string_element (1) == (i == 1 ? "old@relay.example" : "last@relay.example"));
                if (unpublish) assert (args.get_boolean_element (2));
            }
        } catch (Error e) { error ("Relay removal: %s", e.message); }
        rpc.stop ();
    }
}

private void test_relay_removal () {
    var loop = new MainLoop ();
    check_relay_removal.begin (() => loop.quit ());
    loop.run ();
}

private async void check_channel_members () {
    var rpc = new RpcClient ();
    foreach (string mode in new string[] { "v2.23.0", "v2.24.0", "v2.71.0", "unknown" }) {
        try {
            yield rpc.start ({ test_executable, "--fake-core", mode });
            assert (rpc.can_add_members_directly (false));
            assert (rpc.can_add_members_directly (true) == (mode == "v2.23.0"));
        } catch (Error e) { error ("Channel members: %s", e.message); }
        rpc.stop ();
    }
}

private void test_channel_members () {
    var loop = new MainLoop ();
    check_channel_members.begin (() => loop.quit ());
    loop.run ();
}

private async void check_contact_addresses () {
    var rpc = new RpcClient ();
    // Reconnecting to another server must replace the previous capability.
    foreach (string mode in new string[] { "v2.69.0", "v2.70.0", "v2.71.0", "unknown" }) {
        try {
            yield rpc.start ({ test_executable, "--fake-core", mode });
            rpc.account_id = 1;
            if (mode == "v2.69.0" || mode == "unknown") {
                assert (rpc.supports_address_contacts);
                assert ((yield rpc.get_or_create_contact_for (7, "new@example.org")) == 47);
            } else {
                assert (!rpc.supports_address_contacts);
                assert ((yield rpc.get_or_create_contact_for (1, "one@relay.example")) == 1);
                assert ((yield rpc.get_or_create_contact_for (1, " TWO@RELAY.EXAMPLE ")) == 1);
                assert ((yield rpc.lookup_contact_for (7, "two@relay.example")) == 0);
                assert ((yield rpc.get_or_create_contact_for (7, "ALICE@example.org")) == 41);
                assert ((yield rpc.lookup_contact_for (7, "new@example.org")) == 0);
                try {
                    yield rpc.get_or_create_contact_for (7, "new@example.org");
                    assert_not_reached ();
                } catch (IOError.NOT_FOUND e) {}
                try {
                    yield rpc.get_or_create_contact_for (7, "shared@example.org");
                    assert_not_reached ();
                } catch (IOError.INVALID_ARGUMENT e) {}
            }
        } catch (Error e) { error ("Contact addresses: %s", e.message); }
        rpc.stop ();
    }
}

private void test_contact_addresses () {
    var loop = new MainLoop ();
    check_contact_addresses.begin (() => loop.quit ());
    loop.run ();
}

private async void check_pin_events () {
    var rpc = new RpcClient ();
    try { yield rpc.start ({ test_executable, "--fake-core" }); }
    catch (Error e) { error ("Start core: %s", e.message); }
    rpc.account_id = 1;
    var events = new EventHandler (rpc);
    events.active_chat_id = 10;
    int changes = 0;
    int reloads = 0;
    int[] transport_accounts = {};
    events.transports_changed.connect ((acct) => { transport_accounts += acct; });
    events.chat_messages_changed.connect ((acct, chat) => {
        assert (acct == 1 && chat == 10);
        changes++;
    });
    events.messages_reload_fired.connect (() => { reloads++; });
    events.start.begin ();
    for (int i = 0; i < 100 && reloads == 0; i++) yield nap (10);
    assert (changes == 1);
    assert (reloads == 1);
    assert (transport_accounts.length == 2);
    assert (transport_accounts[0] == 2);
    assert (transport_accounts[1] == 1);
    rpc.stop ();
    while (events.is_listening) yield nap (10);
}

private void test_pin_events () {
    var loop = new MainLoop ();
    check_pin_events.begin (() => { loop.quit (); });
    loop.run ();
}

private async void check_background_notification_deletion () {
    var rpc = new RpcClient ();
    try { yield rpc.start ({ test_executable, "--fake-core", "delete-notification" }); }
    catch (Error e) { error ("Start core: %s", e.message); }
    rpc.account_id = 1;
    var events = new EventHandler (rpc);
    bool signaled = false;
    events.notification_message_deleted.connect ((account_id, msg_id) => {
        assert (account_id == 2 && msg_id == 7);
        signaled = true;
        rpc.stop ();
    });
    yield events.start ();
    assert (signaled);
}

private void test_background_notification_deletion () {
    var loop = new MainLoop ();
    check_background_notification_deletion.begin (() => loop.quit ());
    loop.run ();
}

/* A message withdrawn while its banner waits on core must not suppress the
   banner for the messages that remain. */
private async void check_notification_rebuild (bool group) {
    var rpc = new RpcClient ();
    try { yield rpc.start ({ test_executable, "--fake-core", "delayed-notification" }); }
    catch (Error e) { error ("Start core: %s", e.message); }
    rpc.account_id = 1;
    var settings = new SettingsManager ();
    settings.notifications_enabled = true;
    // The group path waits on the profile name, the chat path on chat info.
    settings.show_notification_contents = group;
    var composer = new NotificationComposer (settings);
    int banners = 0;
    string title = "";
    string body = "";
    int[] ids = {};
    composer.banner.connect ((acct_id, chat_id, t, b, msg_ids) => {
        assert (acct_id == 2 && chat_id == (group ? 0 : 10));
        banners++;
        title = t;
        body = b;
        ids = msg_ids;
    });
    var items = new GenericArray<PendingNotification> ();
    for (int i = 0; i < (group ? 5 : 2); i++) {
        var item = new PendingNotification ();
        item.acct_id = 2;
        item.chat_id = group ? 10 * (i + 1) : 10;
        item.msg_id = 7 + i;
        items.add (item);
    }
    bool done = false;
    composer.compose.begin (rpc, 2, items, (obj, res) => {
        composer.compose.end (res);
        done = true;
    });
    items.get (0).withdrawn = true;
    try { yield rpc.call ("release_held", Params.begin ().build ()); }
    catch (Error e) { error ("Release: %s", e.message); }
    for (int i = 0; i < 100 && !done; i++) yield nap (10);
    assert (done && banners == 1 && !(7 in ids));
    if (group) {
        assert (ids.length == 4);
        assert (title == "[Work] 4 new messages" && body == "In 4 chats");
    } else {
        assert (ids.length == 1 && ids[0] == 8);
        assert (title == "New message" && body == "New message");
    }
    rpc.stop ();
}

private async void check_shared_incoming_message () {
    var rpc = new RpcClient ();
    try {
        yield rpc.start ({ test_executable, "--fake-core" });
        rpc.account_id = 1;
        var incoming = new IncomingMessage (rpc, 1, 42);
        Message? first = null;
        incoming.read.begin ((obj, res) => { first = incoming.read.end (res); });
        var second = yield incoming.read ();
        for (int i = 0; i < 50 && first == null; i++) yield nap (10);
        assert (first == second && second.text == "Hello");

        var settings = new SettingsManager ();
        settings.show_notification_contents = true;
        var composer = new NotificationComposer (settings);
        bool shown = false;
        composer.banner.connect ((account, chat, title, body) => { shown = body == "Hello"; });
        var items = new GenericArray<PendingNotification> ();
        var item = new PendingNotification ();
        item.acct_id = 1;
        item.chat_id = 10;
        item.msg_id = 42;
        item.incoming = incoming;
        items.add (item);
        yield composer.compose (rpc, 1, items);
        var calls = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ();
        int reads = 0;
        for (uint i = 0; i < calls.get_length (); i++)
            if (json_str (calls.get_object_element (i), "method") == "get_message") reads++;
        assert (shown && reads == 1);
    } catch (Error e) { error ("%s", e.message); }
    rpc.stop ();
}

private void test_shared_incoming_message () {
    var loop = new MainLoop ();
    check_shared_incoming_message.begin (() => loop.quit ());
    loop.run ();
}

private void test_notification_rebuild_chat () {
    var loop = new MainLoop ();
    check_notification_rebuild.begin (false, () => loop.quit ());
    loop.run ();
}

private void test_notification_rebuild_group () {
    var loop = new MainLoop ();
    check_notification_rebuild.begin (true, () => loop.quit ());
    loop.run ();
}

private async void check_read_events () {
    var rpc = new RpcClient ();
    try { yield rpc.start ({ test_executable, "--fake-core", "read-events" }); }
    catch (Error e) { error ("Start core: %s", e.message); }
    rpc.account_id = 1;
    var events = new EventHandler (rpc);
    events.active_chat_id = 10;
    int changes = 0;
    int reloads = 0;
    int sidebar_reloads = 0;
    int unread_updates = 0;
    events.chat_messages_changed.connect (() => {
        changes++;
        // Window invalidates the cached view and reloads the open chat.
        events.schedule_messages_reload ();
    });
    events.messages_reload_fired.connect (() => reloads++);
    events.chats_reload_fired.connect (() => sidebar_reloads++);
    events.account_unread_changed.connect (() => unread_updates++);
    events.start.begin ();
    for (int i = 0; i < 100 && unread_updates < 3; i++) yield nap (10);
    yield nap (300); // Allow the 150 ms reload timers to fire.
    Test.message ("Read events: %d invalidations, %d message reloads", changes, reloads);
    assert (unread_updates == 3);
    assert (sidebar_reloads > 0);
    assert (changes == 0);
    assert (reloads == 0);
    rpc.stop ();
    while (events.is_listening) yield nap (10);
}

private void test_read_events () {
    var loop = new MainLoop ();
    check_read_events.begin (() => loop.quit ());
    loop.run ();
}

private async void check_onboarding (string mode, string? qr,
                                     string? expected_relay = null) {
    var rpc = new RpcClient ();
    try {
        yield rpc.start ({ test_executable, "--fake-core", mode });
        bool failed = false;
        try { yield initialize_profile_transports (rpc, 7, qr); }
        catch (Error e) {
            assert (mode == "failure");
            failed = true;
        }
        assert (failed == (mode == "failure"));
        var result = yield rpc.call ("test_calls", Params.begin ().build ());
        var calls = result.get_array ();
        var init = calls.get_object_element (1);
        assert (init.get_string_member ("method") == "init_transports");
        var args = init.get_array_member ("params");
        assert (args.get_int_element (0) == 7);
        if (qr == null) assert (args.get_element (1).is_null ());
        else assert (args.get_string_element (1) == qr);
        if (expected_relay == null) {
            assert (calls.get_length () == 2);
        } else {
            assert (calls.get_length () == (qr == null ? 3 : 4));
            var add = calls.get_object_element (calls.get_length () - 1);
            assert (add.get_string_member ("method") == "add_transport_from_qr");
            assert (add.get_array_member ("params").get_int_element (0) == 7);
            assert (add.get_array_member ("params").get_string_element (1) == expected_relay);
        }
    } catch (Error e) { error ("Onboarding: %s", e.message); }
    rpc.stop ();
}

private async void check_onboarding_cases () {
    string explicit_relay = "DCACCOUNT:https://custom.example/new";
    string login = "DCLOGIN:custom.example";
    string invite = "OPENPGP4FPR:inviter";
    string fallback = build_chatmail_qr (CHATMAIL_RELAYS[0].domain);
    yield check_onboarding ("latest", null);
    yield check_onboarding ("latest", explicit_relay);
    yield check_onboarding ("latest", invite);
    yield check_onboarding ("legacy", null, fallback);
    yield check_onboarding ("legacy", explicit_relay, explicit_relay);
    yield check_onboarding ("legacy", login, login);
    yield check_onboarding ("legacy", invite, fallback);
    yield check_onboarding ("failure", null);
}

private void test_onboarding () {
    var loop = new MainLoop ();
    check_onboarding_cases.begin (() => { loop.quit (); });
    loop.run ();
}

private async void check_outgoing_calls () {
    var rpc = new RpcClient ();
    foreach (string mode in new string[] { "v2.39.0", "unknown", "v2.40.0", "v2.71.0" }) {
        try {
            yield rpc.start ({ test_executable, "--fake-core", mode });
            assert ((yield rpc.place_outgoing_call (7, 42, "offer", true)) == 123);
            try {
                yield rpc.place_outgoing_call (7, 42, "rejected");
                assert_not_reached ();
            } catch (IOError.INVALID_ARGUMENT e) {}
            var result = yield rpc.call ("test_calls", Params.begin ().build ());
            var calls = result.get_array ();
            // Only the handshake and two attempts, even on invalid params.
            assert (calls.get_length () == 3);
            for (uint i = 1; i < 3; i++) {
                var call = calls.get_object_element (i);
                assert (call.get_string_member ("method") == "place_outgoing_call");
                var args = call.get_array_member ("params");
                assert (args.get_length () == (mode == "v2.39.0" ? 3 : 4));
                assert (args.get_int_element (0) == 7 && args.get_int_element (1) == 42);
                assert (args.get_string_element (2) == (i == 1 ? "offer" : "rejected"));
                if (args.get_length () == 4) assert (args.get_boolean_element (3) == (i == 1));
            }
        } catch (Error e) { error ("Outgoing call: %s", e.message); }
        rpc.stop ();
    }
}

private void test_outgoing_calls () {
    var loop = new MainLoop ();
    check_outgoing_calls.begin (() => loop.quit ());
    loop.run ();
}

private async void check_qr_svg () {
    var rpc = new RpcClient ();
    string text = "https://i.delta.chat/#example";
    foreach (string mode in new string[] { "legacy", "latest", "failure" }) {
        try {
            yield rpc.start ({ test_executable, "--fake-core", mode });
            rpc.account_id = 1; // The invite belongs to a different profile.
            try {
                string? svg = yield rpc.create_qr_svg (text, 7);
                assert (mode != "failure" && svg == "<svg/>");
            } catch (IOError.FAILED e) {
                assert (mode == "failure" && "Account not found" in e.message);
            }
            var result = yield rpc.call ("test_calls", Params.begin ().build ());
            var calls = result.get_array ();
            assert (calls.get_length () == (mode == "legacy" ? 3 : 2));
            var args = calls.get_object_element (1).get_array_member ("params");
            assert (args.get_length () == 2 && args.get_int_element (0) == 7);
            assert (args.get_string_element (1) == text);
            if (mode == "legacy") {
                args = calls.get_object_element (2).get_array_member ("params");
                assert (args.get_length () == 1 && args.get_string_element (0) == text);
            }
        } catch (Error e) { error ("QR SVG: %s", e.message); }
        rpc.stop ();
    }

    try {
        yield rpc.start ({ test_executable, "--fake-core", "v2.44.0" });
        string invite = yield rpc.get_chat_securejoin_qr_code (7);
        assert ((yield rpc.create_qr_svg (invite, 7)) == null);
        assert ((yield rpc.create_qr_svg ("DCBACKUP:example", 7, true)) == "<backup/>");
        var result = yield rpc.call ("test_calls", Params.begin ().build ());
        var calls = result.get_array ();
        // Never generate a second invitation or start a second backup.
        assert (calls.get_length () == 5);
        assert (calls.get_object_element (2).get_array_member ("params").get_string_element (1)
            == "https://i.delta.chat/#original");
        assert (calls.get_object_element (4).get_string_member ("method") == "get_backup_qr_svg");
    } catch (Error e) { error ("Legacy QR SVG: %s", e.message); }
    rpc.stop ();
}

private void test_qr_svg () {
    var loop = new MainLoop ();
    check_qr_svg.begin (() => loop.quit ());
    loop.run ();
}

private async void check_unread_calls () {
    var rpc = new RpcClient ();
    try {
        foreach (string mode in new string[] { "v2.48.0", "v2.47.0" }) {
            yield rpc.start ({ test_executable, "--fake-core", mode });
            assert (rpc.supports_mark_unread == (mode == "v2.48.0"));
            rpc.stop ();
        }
        yield rpc.start ({ test_executable, "--fake-core", "read-race" });
        assert (rpc.supports_mark_unread); // No version reported.
        rpc.account_id = 1;
        assert ((yield rpc.get_first_unread_message_of_chat (10)) == 0);
        bool seen_done = false;
        bool unread_done = false;
        rpc.mark_seen_msgs.begin ({ 42 }, (o, res) => {
            try { rpc.mark_seen_msgs.end (res); }
            catch (Error e) { error ("Seen: %s", e.message); }
            seen_done = true;
        });
        rpc.markfresh_chat.begin (10, (o, res) => {
            try { rpc.markfresh_chat.end (res); }
            catch (Error e) { error ("Unread: %s", e.message); }
            assert (seen_done);
            unread_done = true;
        });
        // A queued operation must keep the account that initiated it.
        rpc.account_id = 2;
        yield rpc.call ("release_read", Params.begin ().build ());
        assert ((yield rpc.get_first_unread_message_of_chat (10)) == 42);
        assert (unread_done);
        var result = yield rpc.call ("test_calls", Params.begin ().build ());
        var calls = result.get_array ();
        assert (calls.get_object_element (3).get_string_member ("method") == "release_read");
        var unread = calls.get_object_element (4);
        assert (unread.get_string_member ("method") == "markfresh_chat");
        assert (unread.get_array_member ("params").get_int_element (0) == 1);
        assert (calls.get_object_element (5).get_array_member ("params").get_int_element (0) == 2);
    } catch (Error e) { error ("Read state: %s", e.message); }
    rpc.stop ();
}

private void test_unread_calls () {
    var loop = new MainLoop ();
    check_unread_calls.begin (() => { loop.quit (); });
    loop.run ();
}

private void test_mention_notification_privacy () {
    string title, body;
    Window.format_mention_notification (false, "Sender", "Private text", out title, out body);
    assert (title == "New mention" && body == "Mentioned you");
    Window.format_mention_notification (true, "Sender", "Private text", out title, out body);
    assert (title == "@ Sender" && body == "Private text");
}

public int main (string[] args) {
    if (args.length == 3 && args[1] == "--fake-export-core")
        return run_fake_export_core (args[2]);
    if (args.length == 1 && Environment.get_variable ("PARLA_TEST_WEBXDC_CORE") == "1")
        return run_fake_realtime_server ();
    if (args.length == 6 && args[1] == "--startup-updates") {
        var settings = new SettingsManager ();
        settings.load ();
        assert (settings.rpc_check_updates_on_startup == bool.parse (args[2]));
        assert (settings.startup_update_checks_enabled () == bool.parse (args[3]));
        assert (settings.rpc_auto_update_enabled () == bool.parse (args[4]));
        assert (SettingsManager.startup_update_checks_configurable () == bool.parse (args[5]));
        // Saving an unrelated setting must not persist the environment override.
        settings.save_shift_enter_sends (true);
        var restored = new SettingsManager ();
        restored.load ();
        assert (restored.rpc_check_updates_on_startup == bool.parse (args[2]));
        return 0;
    }
    if (args.length == 4 && (args[1] == "--vcard-core" || args[1] == "--vcard-ui"))
        return run_vcard_core_test (args[2], args[3], args[1] == "--vcard-ui");
    if (args.length > 1 && args[1] == "--fake-storage")
        return run_fake_storage_server ();
    if (args.length > 1 && args[1] == "--storage-ui") {
        test_executable = File.new_for_path (args[0]).get_path ();
        return run_storage_cleanup_ui_test ();
    }
    if (args.length > 1 && args[1] == "--disk-space-ui")
        return run_disk_space_ui_test ();
    if (args.length > 1 && args[1] == "--touch-scroll-ui")
        return run_touch_scroll_ui_test ();
    if (args.length > 1 && args[1] == "--conversation-scroll-ui")
        return run_conversation_scroll_ui_test ();
    if (args.length > 1 && args[1] == "--sidebar-scroll-ui")
        return run_sidebar_scroll_ui_test ();
    if (args.length > 1 && args[1] == "--ephemeral-ui")
        return run_ephemeral_ui_test ();
    if (args.length > 1 && args[1] == "--pinned-ui")
        return run_pinned_messages_ui_test (args[0]);
    if (args.length > 1 && args[1] == "--chat-navigation-ui")
        return run_chat_navigation_ui_test ();
    if (args.length > 1 && args[1] == "--chat-navigation-window-ui")
        return run_chat_navigation_window_test ();
    if (args.length > 1 && args[1] == "--forward-drop-ui")
        return run_forward_drop_ui_test ();
    if (args.length > 1 && args[1] == "--link-cursor-ui")
        return run_link_cursor_ui_test ();
    if (args.length == 4 && args[1] == "--poll-ui")
        return run_poll_ui_test (args[2], args[3]);
    if (args.length > 1 && args[1] == "--message-action-ui")
        return run_message_action_ui_test ();
    if (args.length > 1 && args[1] == "--attachment-drag-ui")
        return run_attachment_drag_ui_test ();
    if (args.length > 1 && args[1] == "--touch-text-menu-ui")
        return run_touch_text_menu_ui_test ();
#if MACOS
    if (args.length == 5 && args[1] == "--video-player-ui")
        return run_video_player_ui_test (args[2], int.parse (args[3]), int.parse (args[4]));
    if (args.length == 3 && args[1] == "--video-thumbnail-ui")
        return run_video_thumbnail_ui_test (args[2]);
#endif
    if (args.length == 4 && args[1] == "--backup-ui")
        return run_backup_ui_test (args[2], args[3]);
    if (args.length > 2 && args[1] == "--accounts-settings") {
        var settings = new SettingsManager ();
        settings.accounts_path = "/configured/accounts/";
        assert (settings.effective_accounts_path () == args[2]);
        return 0;
    }
    if (args.length > 1 && args[1] == "--image-preview-ui")
        return run_image_preview_ui_test (args.length > 2 ? args[2] : null);
#if GLOTTIE
    if (args.length == 3 && args[1] == "--tgs-fixtures")
        return run_tgs_fixture_test (args[2]);
#endif
    if (args.length > 1 && args[1] == "--compose-scroll-ui")
        return run_compose_scroll_ui_test ();
    if (args.length > 1 && args[1] == "--compose-line-keys-ui")
        return run_compose_line_keys_ui_test ();
    if (args.length > 1 && args[1] == "--language-settings")
        return run_language_settings_test ();
    if (args.length > 1 && args[1] == "--audio-player-ui")
        return run_audio_player_ui_test ();
    if (args.length > 1 && args[1] == "--long-press-ui")
        return run_long_press_ui_test ();
    if (args.length > 1 && args[1] == "--chat-lifetime-ui")
        return run_chat_lifetime_test (args.length > 2 ? int.parse (args[2]) : 10);
    if (args.length > 1 && args[1] == "--chat-switch-lifetime-ui")
        return run_chat_lifetime_test (args.length > 2 ? int.parse (args[2]) : 24, true);
    if (args.length > 1 && args[1] == "--realtime-settings")
        return run_realtime_settings_test ();
#if WEBXDC
    if (args.length > 1 && args[1] == "--realtime-ui") {
        test_executable = File.new_for_path (args[0]).get_path ();
        return run_realtime_ui_test ();
    }
    if (args.length > 1 && args[1] == "--webxdc-info-ui") {
        test_executable = File.new_for_path (args[0]).get_path ();
        return run_webxdc_info_ui_test ();
    }
#endif
    if (args.length > 1 && args[1] == "--fake-realtime")
        return run_fake_realtime_server ();
    if (args.length > 1 && args[1] == "--fake-retry")
        return run_fake_retry_server ();
    if (args.length > 1 && args[1] == "--search-ui")
        return run_search_ui_test ();
    if (args.length > 1 && args[1] == "--restore-account-chats-ui")
        return run_search_ui_test (true);
    if (args.length > 1 && args[1] == "--retry-ui")
        return run_retry_ui_test ();
    if (args.length > 1 && args[1] == "--reactions-ui")
        return run_reactions_ui_test ();
    if (args.length > 1 && args[1] == "--unread-ui")
        return run_unread_ui_test ();
    if (args.length > 1 && args[1] == "--mention-completion-ui")
        return run_mention_completion_ui_test ();
    if (args.length > 1 && args[1] == "--sync-ui")
        return run_sync_ui_test ();
    if (args.length == 2 && args[1] == "--network-hints")
        return run_network_hints_test (File.new_for_path (args[0]).get_path ());
    if (args.length > 1 && args[1] == "--fake-core")
        return run_fake_server (args.length > 2 ? args[2] : "latest");
    if (args.length > 2 && args[1] == "--long-press-settings") {
        var settings = new SettingsManager ();
        settings.load ();
        assert (settings.long_press_context_menu == (args[2] == "true"));
        settings.save_shift_enter_sends (true);
        settings.load ();
        assert (settings.long_press_context_menu == (args[2] == "true"));
        settings.save_long_press_context_menu (false);
        var restored = new SettingsManager ();
        restored.load ();
        assert (!restored.long_press_context_menu);
        restored.save_long_press_context_menu (true);
        settings.load ();
        assert (settings.long_press_context_menu);
        return 0;
    }
    test_executable = File.new_for_path (args[0]).get_path ();
    Test.init (ref args);
    Test.add_func ("/core-compat/vcard", test_vcard_metadata);
    Test.add_func ("/core-compat/message-key-comparison", test_message_key_comparison);
    Test.add_func ("/core-compat/call-verification", test_call_verification);
    Test.add_func ("/storage/cleanup", test_storage_cleanup);
    Test.add_func ("/updates/versions", test_update_versions);
    register_account_backup_tests ();
    register_poll_tests ();
    Test.add_func ("/core-compat/presence", test_presence);
    Test.add_func ("/core-compat/chat-actions", test_chat_actions);
    Test.add_func ("/core-compat/call-compatibility", test_call_compatibility);
    Test.add_func ("/core-compat/outgoing-calls", test_outgoing_calls);
    Test.add_func ("/core-compat/message-identity", test_message_identity);
    Test.add_func ("/core-compat/webxdc-info-messages", test_webxdc_info_messages);
    Test.add_func ("/core-compat/tgs-attachments", test_tgs_attachments);
    Test.add_func ("/core-compat/video-attachments", test_video_attachments);
    Test.add_func ("/core-compat/channel-reactions", test_channel_reactions);
    Test.add_func ("/core-compat/channel-members", test_channel_members);
    Test.add_func ("/core-compat/relay-removal", test_relay_removal);
    Test.add_func ("/core-compat/account-addresses", test_account_addresses);
    Test.add_func ("/core-compat/contact-addresses", test_contact_addresses);
    Test.add_func ("/core-compat/pin-events", test_pin_events);
    Test.add_func ("/core-compat/read-events", test_read_events);
    Test.add_func ("/core-compat/mention-notification-privacy", test_mention_notification_privacy);
    Test.add_func ("/core-compat/background-notification-deletion", test_background_notification_deletion);
    Test.add_func ("/core-compat/shared-incoming-message", test_shared_incoming_message);
    Test.add_func ("/core-compat/notification-rebuild-chat", test_notification_rebuild_chat);
    Test.add_func ("/core-compat/notification-rebuild-group", test_notification_rebuild_group);
    Test.add_func ("/core-compat/onboarding", test_onboarding);
    Test.add_func ("/core-compat/qr-svg", test_qr_svg);
    Test.add_func ("/core-compat/unread-calls", test_unread_calls);
    Test.add_func ("/core-compat/bulk-removal", test_bulk_removal);
    Test.add_func ("/core-compat/batch-message", test_batch_message);
    Test.add_func ("/core-compat/message-retry", test_message_retry);
    Test.add_func ("/core-compat/message-search", test_message_search);
    Test.add_func ("/core-compat/conversation-export", () => test_conversation_export (test_executable));
#if WEBXDC
    Test.add_func ("/core-compat/webxdc-cards", test_webxdc_cards);
#endif
    Test.add_func ("/core-compat/webxdc-realtime", test_webxdc_realtime);
    Test.add_func ("/core-compat/webxdc-realtime-bytes", test_webxdc_realtime_bytes);
    return Test.run ();
}
