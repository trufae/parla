using Dc;

/* With an installed Core, never start network I/O. The caller owns folder. */
private async int check_saved_messages (string server, string folder) {
    var rpc = new RpcClient ();
    try {
        yield rpc.start ({ server }, null, Path.build_filename (folder, "accounts"));
        int acct = yield rpc.add_account ();
        rpc.account_id = acct;
        try {
            yield rpc.call ("add_pseudo_transport", Params.begin ()
                .add_int (acct).add_string ("qa@example.invalid").build ());
        } catch (IOError.NOT_SUPPORTED e) {
            stdout.printf ("This Core lacks the offline pseudo transport.\n");
            yield rpc.stop_gracefully ();
            return 77;
        }
        int chat = (int) (yield rpc.call ("create_group_chat", Params.begin ().add_int (acct)
            .add_string ("Source").add_bool (false).build ())).get_int ();
        int text = yield rpc.send_msg_for (acct, chat, "Original");
        string path = Path.build_filename (folder, "attachment.txt");
        FileUtils.set_contents (path, "content");
        int file = yield rpc.send_msg_for (acct, chat, "Caption", path);
        File.new_for_path (path).delete ();

        // Switch profiles during preflight. The old selection must not
        // save into either profile once its context is stale.
        bool done = false;
        rpc.save_messages_for.begin (acct, chat, { text }, (obj, res) => {
            try { assert (rpc.save_messages_for.end (res) == 0); }
            catch (Error e) { error ("%s", e.message); }
            done = true;
        });
        rpc.account_id = 0;
        while (!done) yield nap (5);
        rpc.account_id = acct;
        assert ((yield rpc.fetch_message_for (acct, text)).saved_message_id == 0);

        // A stale selection, duplicate IDs and repeated actions must never
        // create extra copies. Check the actual self-chat, not just the link.
        assert ((yield rpc.save_messages_for (acct, chat, { text })) == 1);
        assert ((yield rpc.save_messages_for (acct, chat, { text, file, file })) == 1);
        assert ((yield rpc.save_messages_for (acct, chat, { text, file })) == 0);
        var original = yield rpc.fetch_message_for (acct, text);
        assert (original.saved_message_id > 0 && !original.can_save);
        var copy = yield rpc.fetch_message_for (acct, original.saved_message_id);
        assert (copy.original_msg_id == text && copy.text == "Original" && !copy.can_save);
        var saved = yield rpc.get_full_chat_by_id_for (acct, copy.chat_id);
        assert (json_bool (saved, "isSelfTalk"));
        assert ((yield rpc.get_message_ids_for (acct, copy.chat_id)).get_length () == 2);
        var original_file = yield rpc.fetch_message_for (acct, file);
        var saved_file = yield rpc.fetch_message_for (acct, original_file.saved_message_id);
        string payload;
        FileUtils.get_contents (saved_file.file_path, out payload);
        assert (payload == "content" && saved_file.original_msg_id == file);

        yield rpc.delete_messages_for (acct, { text });
        var orphan = yield rpc.fetch_message_for (acct, copy.id);
        assert (orphan.original_msg_id == 0 && orphan.text == "Original");
        assert ((yield rpc.save_messages_for (acct, copy.chat_id, { copy.id })) == 0);
        yield rpc.stop_gracefully ();
        return 0;
    } catch (Error e) {
        error ("Saved messages: %s", e.message);
    } finally {
        rpc.stop ();
    }
}

public int run_saved_messages_test (string server, string folder) {
    int status = 1;
    var loop = new MainLoop ();
    check_saved_messages.begin (server, folder, (obj, res) => {
        status = check_saved_messages.end (res);
        loop.quit ();
    });
    loop.run ();
    return status;
}

private MessageRow? saved_row (Gtk.Widget widget, int id) {
    var row = widget as MessageRow;
    if (row != null && row.message_id == id && row.get_mapped ()) return row;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = saved_row (child, id);
        if (found != null) return found;
    }
    return null;
}

private async void check_saved_messages_ui (Dc.Application app, Dc.Window window) {
    try {
        for (int i = 0; i < 100 && app.rpc.account_id == 0; i++) yield nap (50);
        yield window.open_chat_from_notification (1, 10);
        yield nap (600);
        var view = window.current_view ();
        int id = 1995;
        view.scroll_to_message (id);
        yield nap (800);
        var row = saved_row (view, id);
        assert (row != null);
        row.action_requested ("menu", row);
        yield nap (100);
        var save = search_widget (view, typeof (PopoverButton), "Save to Saved Messages") as PopoverButton;
        assert (save != null);
        save.clicked ();
        for (int i = 0; i < 100; i++) {
            var refreshed = find_message (view.messages, id);
            if (refreshed != null && refreshed.saved_message_id > 0) break;
            yield nap (30);
        }
        var original = find_message (view.messages, id);
        assert (original != null && original.saved_message_id == id + 20000);
        yield nap (200);
        row = saved_row (view, id);
        assert (row != null);
        row.action_requested ("menu", row);
        yield nap (100);
        var open = search_widget (view, typeof (PopoverButton), "Show in Saved Messages") as PopoverButton;
        assert (open != null);
        open.clicked ();
        yield nap (800);
        assert (window.current_chat_id == 20);
        assert_search_message_visible (window.current_view (), id + 20000);
        var copy = find_message (window.current_view ().messages, id + 20000);
        assert (copy.original_msg_id == id);
        row = saved_row (window.current_view (), id + 20000);
        row.action_requested ("menu", row);
        yield nap (100);
        var back = search_widget (window.current_view (), typeof (PopoverButton), "Show in Original Chat") as PopoverButton;
        assert (back != null);
        back.clicked ();
        yield nap (800);
        assert (window.current_chat_id == 10);
        assert_search_message_visible (window.current_view (), id);
        // Save two new messages from the selection bar in one operation.
        view = window.current_view ();
        row = saved_row (view, id);
        row.action_requested ("menu", row);
        yield nap (100);
        var label = search_widget (view, typeof (Gtk.Label), "Select Messages");
        assert (label != null);
        var select = label.get_ancestor (typeof (PopoverButton)) as PopoverButton;
        assert (select != null);
        select.clicked ();
        yield nap (100);
        var first = (Message) view.messages.get_item (1);
        var second = (Message) view.messages.get_item (2);
        first.selected = true;
        second.selected = true;
        row.selection_toggled (second.id, true);
        var save_many = search_widget (view, typeof (Gtk.Button), "Save to Saved Messages") as Gtk.Button;
        assert (save_many.get_mapped () && save_many.sensitive);
        yield app.rpc.call ("test_hold", Params.begin ().add_string ("save_msgs").build ());
        save_many.clicked ();
        bool held = false;
        for (int i = 0; i < 100 && !held; i++) {
            yield nap (10);
            held = (yield app.rpc.call ("test_held", Params.begin ().build ())).get_boolean ();
        }
        assert (held);

        // Start a different selection before the save finishes. Both the
        // completion handler and the subsequent history reload must keep it.
        int next = id - 1;
        row = saved_row (view, next);
        assert (row != null);
        var check = search_widget (row, typeof (Gtk.CheckButton)) as Gtk.CheckButton;
        assert (check != null && check.get_mapped () && !check.active);
        check.active = true;
        assert (find_message (view.messages, next).selected);
        yield app.rpc.call ("test_release", Params.begin ().build ());
        for (int i = 0; i < 100 && find_message (view.messages, first.id).saved_message_id == 0; i++)
            yield nap (20);
        assert (find_message (view.messages, first.id).saved_message_id > 0);
        assert (find_message (view.messages, second.id).saved_message_id > 0);
        var selected = find_message (view.messages, next);
        assert (selected.selected && selected.can_save && save_many.get_mapped () && save_many.sensitive);

        // An unchanged selection should still close after a successful save.
        save_many.clicked ();
        for (int i = 0; i < 100 && save_many.get_mapped (); i++) yield nap (20);
        assert (!save_many.get_mapped ());
        assert ((yield app.rpc.fetch_message (next)).saved_message_id > 0);
        yield window.open_message_by_id (1, 0, id + 20000);
        yield app.rpc.call ("test_delete_original", Params.begin ().add_int (id).build ());
        yield window.open_message_by_id (1, 0, id);
        assert (window.current_chat_id == 20);
        app.rpc.stop ();
        window.destroy ();
        stdout.printf ("Save, open copy, return to archived context and handle a deleted original: PASS\n");
    } catch (Error e) { error ("Saved messages UI: %s", e.message); }
}
