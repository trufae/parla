using Dc;

private void collect_file_drags (Gtk.Widget widget,
                                 GenericArray<Gtk.DragSource> sources) {
    var controllers = widget.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var source = controllers.get_item (i) as Gtk.DragSource;
        if (source != null) sources.add (source);
    }
    for (var child = widget.get_first_child (); child != null;
            child = child.get_next_sibling ())
        collect_file_drags (child, sources);
}

private async void check_exported_file (Gtk.DragSource source, string path,
                                       int message_id)
                                       throws Error {
    assert (source.actions == Gdk.DragAction.COPY);
    var content = source.prepare (0, 0);
    assert (content != null);
    var message = MessageDrag.from_content (content);
    assert (message != null && message.account_id == 7);
    assert (message.message_id == message_id);
    var value = Value (typeof (Gdk.FileList));
    content.get_value (ref value);
    var files = ((Gdk.FileList) value.get_boxed ()).get_files ();
    assert (files.length () == 1);
    assert (files.data.get_path () == path);
    // File managers need escaped file URIs, rather than the rendered preview.
    var stream = new MemoryOutputStream.resizable ();
    yield content.write_mime_type_async ("text/uri-list", stream,
                                        Priority.DEFAULT, null);
    stream.close ();
    string expected = File.new_for_path (path).get_uri () + "\r\n";
    assert (stream.steal_as_bytes ().compare (new Bytes (expected.data)) == 0);
}

private async void check_attachment_drags (string folder) throws Error {
    string path = Path.build_filename (folder, "résumé with spaces.txt");
    FileUtils.set_contents (path, "attachment contents");
    string image_path = Path.build_filename (folder, "image.png");
    var pixels = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 16, 16);
    pixels.fill (0xff0000ffU);
    pixels.save (image_path, "png");
    foreach (var style in new MessageStyle[] {
            MessageStyle.BUBBLES, MessageStyle.IRC, MessageStyle.WORKSPACE }) {
        MessageRow.style = style;
        foreach (var file_path in new string[] { path, image_path }) {
            var msg = new Message ();
            msg.id = 42;
            msg.file_path = file_path;
            msg.file_name = Path.get_basename (file_path);
            var row = new MessageRow (msg, null, null, BubbleAvatarDisplay.NONE,
                false, true, null, null, 7);
            var sources = new GenericArray<Gtk.DragSource> ();
            collect_file_drags (row, sources);
            assert (sources.length == 1);
            yield check_exported_file (sources[0], file_path, 42);
            msg.selection_visible = true;
            assert (sources[0].prepare (0, 0) == null);
        }
    }
    var first = new Message ();
    first.id = 51;
    first.file_path = image_path;
    var second = new Message ();
    second.id = 52;
    second.view_type = "Image";
    second.file_path = path;
    // Mosaic tiles must each export their own attachment in every style.
    foreach (var style in new MessageStyle[] {
            MessageStyle.BUBBLES, MessageStyle.IRC, MessageStyle.WORKSPACE }) {
        MessageRow.style = style;
        var row = new MessageRow (first, null, { second }, BubbleAvatarDisplay.NONE,
            false, true, null, null, 7);
        var sources = new GenericArray<Gtk.DragSource> ();
        collect_file_drags (row, sources);
        assert (sources.length == 2);
        yield check_exported_file (sources[0], image_path, 51);
        yield check_exported_file (sources[1], path, 52);
        second.selection_visible = true;
        assert (sources[1].prepare (0, 0) == null);
        second.selection_visible = false;
        FileUtils.unlink (path);
        assert (sources[1].prepare (0, 0) == null);
        FileUtils.set_contents (path, "attachment contents");
    }
    var missing = new Message ();
    missing.file_name = "not-downloaded.txt";
    var missing_row = new MessageRow (missing);
    var sources = new GenericArray<Gtk.DragSource> ();
    collect_file_drags (missing_row, sources);
    assert (sources.length == 0);
    FileUtils.unlink (path);
    FileUtils.unlink (image_path);
}

public int run_attachment_drag_ui_test () {
    Adw.init ();
    var loop = new MainLoop ();
    string folder;
    try { folder = DirUtils.make_tmp ("parla-attachment-drag-XXXXXX"); }
    catch (Error e) { error ("Drag fixture: %s", e.message); }
    check_attachment_drags.begin (folder, (o, res) => {
        try { check_attachment_drags.end (res); }
        catch (Error e) { error ("Attachment drag: %s", e.message); }
        loop.quit ();
    });
    loop.run ();
    DirUtils.remove (folder);
    stdout.printf ("Attachment drag payloads, grouped images, and availability passed.\n");
    return 0;
}

private ChatRow? forward_chat_row (Gtk.Widget widget, int chat_id) {
    if (widget is ChatRow && ((ChatRow) widget).chat_id == chat_id)
        return (ChatRow) widget;
    for (var child = widget.get_first_child (); child != null;
            child = child.get_next_sibling ()) {
        var row = forward_chat_row (child, chat_id);
        if (row != null) return row;
    }
    return null;
}

private async void check_photo_mosaics (ConversationView view, string path,
                                        Dc.Window window, RpcClient rpc) throws Error {
    var list = (Gtk.ListView) search_widget (view, typeof (Gtk.ListView), "conversation-messages");
    var store = view.messages;
    store.remove_all ();

    var first = new Message () {
        id = 100, timestamp = 1700000000, is_outgoing = true,
        file_path = path, view_type = "Image", text = "Batch caption"
    };
    for (int i = 0; i < 7; i++) {
        var photo = first.dup ();
        photo.id += i;
        photo.timestamp += i;
        if (i > 0) photo.text = null;
        store.append (photo);
        assert (list.model.get_n_items () == (i < 6 ? 1 : 2));
    }

    // The total time from the first photo bounds the mosaic.
    var photo = first.dup ();
    photo.text = null;
    photo.id = 107;
    photo.timestamp += 15;
    store.append (photo);
    assert (list.model.get_n_items () == 2);
    photo = photo.dup ();
    photo.id++;
    photo.timestamp += 2;
    store.append (photo);
    assert (list.model.get_n_items () == 3);

    var sticker = new Message () {
        id = 109, timestamp = photo.timestamp, is_outgoing = true,
        file_path = path, view_type = "Sticker"
    };
    store.append (sticker);
    photo = photo.dup ();
    photo.id = 110;
    store.append (photo);
    assert (list.model.get_n_items () == 5);
    store.append (new Message () { id = 111, timestamp = photo.timestamp,
        is_outgoing = true, text = "Between photos" });
    photo = photo.dup ();
    photo.id = 112;
    store.append (photo);
    assert (list.model.get_n_items () == 7);
    store.append (new Message () { id = 113, timestamp = photo.timestamp,
        is_outgoing = true, file_name = "document.pdf", view_type = "File" });
    photo = photo.dup ();
    photo.id = 114;
    store.append (photo);
    assert (list.model.get_n_items () == 9);

    // A reply or search can jump directly to a photo in a second grid row.
    view.scroll_to_message (105);
    yield nap (300);
    var row = search_widget (list, typeof (MessageRow)) as MessageRow;
    assert (row != null && row.message_id == 100 && row.presented_message_ids.length == 6);
    var first_preview = row.message_preview (100);
    var right_preview = row.message_preview (101);
    var lower_preview = row.message_preview (105);
    Graphene.Rect first_tile, right_tile, lower_tile;
    assert (first_preview.compute_bounds (row, out first_tile));
    assert (right_preview.compute_bounds (row, out right_tile));
    assert (lower_preview.compute_bounds (row, out lower_tile));
    assert (first_tile.size.width > 0 && right_tile.origin.x > first_tile.origin.x);
    assert (lower_tile.origin.y > first_tile.origin.y);
    assert (row.message_id_at (lower_preview) == 105);
    assert (lower_preview.has_css_class ("message-new"));

    // Deleting an intervening text lets the photos on both sides regroup.
    store.remove (find_message_index (store, 111));
    assert (list.model.get_n_items () == 7);

    var controllers = list.observe_controllers ();
    Gtk.GestureClick? menu = null;
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var click = controllers.get_item (i) as Gtk.GestureClick;
        if (click != null && click.button == Gdk.BUTTON_SECONDARY) menu = click;
    }
    assert (menu != null);
    uint next = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ().get_length ();
    foreach (bool all in new bool[] { false, true }) {
        // After removing 105, photo 106 fills the sixth spot in the first mosaic.
        int target = all ? 104 : 105;
        view.scroll_to_message (target);
        yield nap (300);
        row = search_widget (list, typeof (MessageRow)) as MessageRow;
        Graphene.Rect tile;
        assert (row.message_preview (target).compute_bounds (list, out tile));
        menu.pressed (1, tile.origin.x + tile.size.width / 2,
                         tile.origin.y + tile.size.height / 2);
        yield nap (100);
        string label = all ? _("Delete All %d Photos…").printf (6) : _("Delete This Photo…");
        var action = search_widget (list, typeof (PopoverButton), label) as Gtk.Button;
        assert (action != null);
        action.clicked ();
        for (int i = 0; i < 100 && window.visible_dialog == null; i++) yield nap (20);
        var dialog = window.visible_dialog as Adw.AlertDialog;
        assert (dialog != null);
        var confirm = search_widget (dialog, typeof (Gtk.Button), _("Delete for Me")) as Gtk.Button;
        assert (confirm != null);
        confirm.clicked ();
        var call = yield wait_for_attachment_call (rpc, next++, "delete_messages");
        var ids = call.get_array_member ("params").get_array_element (1);
        int[] expected = all ? new int[] { 100, 101, 102, 103, 104, 106 } : new int[] { 105 };
        assert (ids.get_length () == expected.length);
        for (int i = 0; i < 100 && find_message (store, target) != null; i++) yield nap (20);
        for (int i = 0; i < expected.length; i++) {
            int id = expected[i];
            assert (ids.get_int_element (i) == id);
            assert (find_message (store, id) == null);
        }
        assert (find_message (store, 107) != null);
        if (!all) assert (find_message (store, 100) != null);
    }
}

private async Json.Object wait_for_attachment_call (RpcClient rpc, uint index,
                                                    string method) throws Error {
    for (int i = 0; i < 60; i++) {
        var calls = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ();
        if (calls.get_length () > index) {
            var request = calls.get_object_element (index);
            assert (request.get_string_member ("method") == method);
            return request;
        }
        yield nap (50);
    }
    error ("Timed out waiting for %s", method);
}

private async WebxdcManagerDialog open_test_app (Dc.Window window) {
    for (int i = 0; i < 100 && window.visible_dialog == null; i++) yield nap (20);
    var apps = window.visible_dialog as WebxdcManagerDialog;
    assert (apps != null);
    for (int i = 0; i < 100; i++) {
        var title = search_widget (apps, typeof (Gtk.Label), "Test app");
        if (title != null && title.get_mapped ()) {
            ((Adw.ActionRow) title.get_ancestor (typeof (Adw.ActionRow))).activated ();
            return apps;
        }
        yield nap (20);
    }
    error ("Test app missing from Apps");
}

private async void check_post_app (RpcClient rpc, Dc.Window window) throws Error {
    var view = window.current_view ();
    var composer = search_widget (view, typeof (ComposeBar));
    var editor = (Gtk.TextView) search_widget (composer, typeof (Gtk.TextView));
    editor.buffer.text = "Keep this draft";
    uint next = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ().get_length ();
    var clip = (Gtk.Button) search_widget (composer, typeof (Gtk.Button), _("Attach file"));
    clip.clicked ();
    var attach = (Gtk.Button) search_widget (clip, typeof (PopoverButton), _("Attach App…"));
    assert (attach != null && attach.sensitive);
    attach.clicked ();
    var apps = yield open_test_app (window);
    var post = (Gtk.Button) search_widget (apps, typeof (Gtk.Button), _("Post to Current Chat"));
    assert (post != null && post.sensitive);
    post.clicked ();

    // Send a fresh copy from chat 11 to chat 10, without consuming the draft.
    var sent = yield wait_for_attachment_call (rpc, next++, "send_msg");
    var args = sent.get_array_member ("params");
    assert (args.get_int_element (0) == 1 && args.get_int_element (1) == 10);
    var data = args.get_object_element (2);
    assert (data.get_string_member ("file") == Environment.get_variable ("PARLA_TEST_APP"));
    assert (data.get_string_member ("filename") == "test.xdc");
    assert (data.get_string_member ("viewtype") == "Webxdc" && data.get_null_member ("text"));
    yield wait_for_attachment_call (rpc, next++, "get_message");
    for (int i = 0; i < 100 && (window.visible_dialog != null ||
            find_message (view.messages, 200) == null); i++) yield nap (20);
    assert (window.visible_dialog == null && window.current_view () == view);
    assert (find_message (view.messages, 200).is_webxdc ());
    assert (editor.buffer.text == "Keep this draft");

    // Opening Apps from the main menu must also respect the original target.
    window.activate_action_variant ("win.webxdc-apps", null);
    apps = yield open_test_app (window);
    post = (Gtk.Button) search_widget (apps, typeof (Gtk.Button), _("Post to Current Chat"));
    assert (post != null);
    window.clear_chat_view ();
    post.clicked ();
    assert (window.visible_dialog is Adw.AlertDialog);
    var calls = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ();
    assert (calls.get_length () == next);
}

private async void check_send_permission (RpcClient rpc, Dc.Window window,
                                          ConversationView view, Gtk.Widget composer,
                                          Gtk.TextView editor) throws Error {
    uint before = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ().get_length ();
    // Core can revoke permission in an ordinary chat without changing its type.
    var send = (Gtk.Button) search_widget (composer, typeof (Gtk.Button), _("Send message"));
    assert (send != null && composer.visible && view.can_accept_dropped_file ());
    yield rpc.call ("test_send_permission", Params.begin ().add_int (1).add_int (10).add_bool (false).build ());
    for (int i = 0; i < 100 && composer.visible; i++) yield nap (10);
    assert (!composer.visible && !view.can_accept_dropped_file ());
    assert (!forward_chat_row (window, 10).accept_message_drop (new MessageDrag (1, 42)));
    view.type_into_entry ("unexpected");
    send.clicked ();
    view.attach_dropped_file_path (Environment.get_variable ("PARLA_TEST_IMAGE"));
    var app = new Message ();
    app.file_path = Environment.get_variable ("PARLA_TEST_APP");
    view.post_webxdc (app);
    assert (editor.buffer.text == "Unfinished draft");
    assert (!((ComposeBar) composer).has_active_mode ());

    // Check an unopened destination as well: chat list entries have no canSend.
    yield rpc.call ("test_send_permission", Params.begin ().add_int (1).add_int (11).add_bool (false).build ());
    yield MessageActions.forward_to_chat (window, rpc, { 42 }, 1, 1, 11);
    var calls = (yield rpc.call ("test_calls", Params.begin ().build ())).get_array ();
    assert (calls.get_length () == before);
    yield rpc.call ("test_send_permission", Params.begin ().add_int (1).add_int (11).add_bool (true).build ());
    yield nap (50);
    yield rpc.call ("test_send_permission", Params.begin ().add_int (1).add_int (10).add_bool (true).build ());
    for (int i = 0; i < 100 && !composer.visible; i++) yield nap (10);
    assert (composer.visible && view.can_accept_dropped_file ());
    assert (editor.buffer.text == "Unfinished draft");
}

private async void check_forward_drop (Dc.Application app, Dc.Window window) {
    try {
        for (int i = 0; i < 200 && window.chat_store.get_n_items () != 3; i++)
            yield nap (25);
        assert (window.chat_store.get_n_items () == 3);
        yield window.open_chat_from_notification (1, 10);
        yield nap (500);
        var view = window.current_view ();
        var composer = search_widget (view, typeof (ComposeBar));
        var editor = (Gtk.TextView) search_widget (composer, typeof (Gtk.TextView));
        editor.buffer.text = "Unfinished draft";
        var sources = new GenericArray<Gtk.DragSource> ();
        collect_file_drags (view, sources);
        assert (sources.length == 1);
        var content = sources[0].prepare (0, 0);
        var message = MessageDrag.from_content (content);
        assert (message != null && message.account_id == 1 && message.message_id == 42);
        var target = forward_chat_row (window, 11);
        assert (target != null && target.accept_message_drop (message));
        var request = forward_chat_row (window, 12);
        assert (request != null && !request.accept_message_drop (message));
        assert (!target.accept_message_drop (new MessageDrag (0, 42)));

        target.message_dropped (message);
        yield nap (300);
        var calls = (yield app.rpc.call ("test_calls", Params.begin ().build ())).get_array ();
        assert (calls.get_length () == 1);
        var forwarded = calls.get_object_element (0);
        assert (forwarded.get_string_member ("method") == "forward_messages");
        var args = forwarded.get_array_member ("params");
        assert (args.get_int_element (0) == 1);
        assert (args.get_array_element (1).get_length () == 1);
        assert (args.get_array_element (1).get_int_element (0) == 42);
        assert (args.get_int_element (2) == 11);
        assert (window.current_view () == view && window.current_chat_id == 10);
        assert (editor.buffer.text == "Unfinished draft");

        // A failed send must leave the source and draft intact too.
        yield app.rpc.call ("test_fail", Params.begin ().build ());
        forward_chat_row (window, 11).message_dropped (message);
        for (int i = 0; i < 100 && search_widget (window, typeof (Gtk.Label),
                "Forward failed: RPC forward_messages: offline") == null; i++)
            yield nap (50);
        assert (search_widget (window, typeof (Gtk.Label),
            "Forward failed: RPC forward_messages: offline") != null);
        assert (editor.buffer.text == "Unfinished draft");

        yield check_send_permission (app.rpc, window, view, composer, editor);

        // An explicit source account survives a destination account change.
        forward_chat_row (window, 11).message_dropped (new MessageDrag (2, 77));
        yield nap (300);
        calls = (yield app.rpc.call ("test_calls", Params.begin ().build ())).get_array ();
        assert (calls.get_length () == 4);
        var fetch = calls.get_object_element (2);
        assert (fetch.get_string_member ("method") == "get_message");
        assert (fetch.get_array_member ("params").get_int_element (0) == 2);
        var sent = calls.get_object_element (3);
        assert (sent.get_string_member ("method") == "send_msg");
        args = sent.get_array_member ("params");
        assert (args.get_int_element (0) == 1 && args.get_int_element (1) == 11);
        var data = args.get_object_element (2);
        assert (data.get_string_member ("text") == "Picture caption");
        assert (data.get_string_member ("file") == Environment.get_variable ("PARLA_TEST_IMAGE"));
        assert (window.current_chat_id == 10 && editor.buffer.text == "Unfinished draft");

        var source = File.new_for_uri (
            "resource:///io/github/trufae/Parla/icons/scalable/apps/parla-welcome.svg");
        var local = yield LocalFile.from_file (source);
        string path = local.path;
        assert (local.temporary && view.can_accept_dropped_file ());
        view.attach_dropped_file (local);
        assert (!local.temporary);
        local = null;
        assert (FileUtils.test (path, FileTest.EXISTS));
        view.cancel_active_compose_mode ();
        assert (!FileUtils.test (path, FileTest.EXISTS));

        view.set_contact_request (true);
        assert (!view.can_accept_dropped_file ());
        local = yield LocalFile.from_file (source);
        path = local.path;
        view.attach_dropped_file (local);
        assert (local.temporary);
        local = null;
        assert (!FileUtils.test (path, FileTest.EXISTS));
        view.set_contact_request (false);

        // Let autosave reach the RPC server before sending a captionless photo.
        string image = Environment.get_variable ("PARLA_TEST_IMAGE");
        uint next = calls.get_length ();
        editor.buffer.text = "";
        view.attach_dropped_file_path (image);
        // A failed autosave must be retried before backup discards this view.
        yield app.rpc.call ("test_fail", Params.begin ().build ());
        yield wait_for_attachment_call (app.rpc, next++, "misc_set_draft");
        yield view.prepare_for_backup ();
        var draft = yield wait_for_attachment_call (app.rpc, next++, "misc_set_draft");
        args = draft.get_array_member ("params");
        assert (args.get_element (2).is_null () && args.get_string_element (3) == image);
        assert (args.get_string_element (4) == Path.get_basename (image));
        assert (args.get_string_element (6) == "Image");
        var send = (Gtk.Button) search_widget (composer, typeof (Gtk.Button), "Send message");
        // The composer emits one send per attachment but consumes one draft.
        view.attach_dropped_file_path (image);
        send.clicked ();
        sent = yield wait_for_attachment_call (app.rpc, next++, "send_msg");
        yield wait_for_attachment_call (app.rpc, next++, "get_message");
        yield wait_for_attachment_call (app.rpc, next++, "send_msg");
        yield wait_for_attachment_call (app.rpc, next++, "remove_draft");
        yield wait_for_attachment_call (app.rpc, next++, "get_message");
        data = sent.get_array_member ("params").get_object_element (2);
        assert (data.get_string_member ("file") == image && data.get_string_member ("viewtype") == "Image");
        for (int i = 0; i < 60 && find_message (view.messages, 100) == null; i++) yield nap (50);
        assert (find_message (view.messages, 100) != null);
        // Both fake sends return ID 100. Only one copy may enter the model.
        yield nap (700);
        assert (view.messages.get_n_items () == 2);
        calls = (yield app.rpc.call ("test_calls", Params.begin ().build ())).get_array ();
        assert (calls.get_length () == next);
        // A rejected recording stays owned by the queue until retry or discard.
        foreach (string action in new string[] { _("Retry"), _("Discard") }) {
            local = yield LocalFile.from_file (source);
            path = local.take_path ();
            yield app.rpc.call ("test_fail", Params.begin ().build ());
            ((ComposeBar) composer).send_voice_message (path, "Transcript", 42, true);
            yield wait_for_attachment_call (app.rpc, next++, "send_msg");
            for (int i = 0; i < 100 && window.visible_dialog == null; i++) yield nap (20);
            var dialog = window.visible_dialog as Adw.AlertDialog;
            assert (dialog != null && FileUtils.test (path, FileTest.EXISTS));
            var button = (Gtk.Button) search_widget (dialog, typeof (Gtk.Button), action);
            assert (button != null);
            if (action == _("Retry")) editor.buffer.text = "Newer draft";
            button.clicked ();
            if (action == _("Retry")) {
                sent = yield wait_for_attachment_call (app.rpc, next++, "send_msg");
                data = sent.get_array_member ("params").get_object_element (2);
                assert (data.get_string_member ("file") == path);
                assert (data.get_string_member ("text") == "Transcript");
                assert (data.get_int_member ("quotedMessageId") == 42);
                yield wait_for_attachment_call (app.rpc, next++, "get_message");
                assert (editor.buffer.text == "Newer draft");
                editor.buffer.text = "";
            } else {
                yield wait_for_attachment_call (app.rpc, next++, "remove_draft");
            }
            for (int i = 0; i < 100 && window.visible_dialog != null; i++) yield nap (20);
            assert (window.visible_dialog == null);
            assert (!FileUtils.test (path, FileTest.EXISTS));
        }
        yield check_photo_mosaics (view, image, window, app.rpc);
        yield check_post_app (app.rpc, window);
    } catch (Error e) {
        error ("Forward drop: %s", e.message);
    }
    app.rpc.stop ();
    window.destroy ();
}

public int run_forward_drop_ui_test () {
    Adw.init ();
    var app = new Dc.Application ();
    app.flags |= ApplicationFlags.NON_UNIQUE;
    try { app.register (null); }
    catch (Error e) { error ("Register forward test: %s", e.message); }
    var window = new Dc.Window (app);
    window.present ();
    var loop = new MainLoop ();
    check_forward_drop.begin (app, window, () => { loop.quit (); });
    loop.run ();
    stdout.printf ("Forward drops, photo drafts, mosaic layout and posting apps passed.\n");
    return 0;
}
