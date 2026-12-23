/* Display test using the offline retry fixture:
 * python3 tests/message_retry_ui_test.py builddir/core-compat-test --mention-completion-ui
 */
using Dc;

private Gtk.Widget highlight_target (Message msg, MentionRoster roster) {
    var row = new MessageRow (msg, null, null, BubbleAvatarDisplay.NONE,
                              false, true, roster);
    if (MessageRow.style != MessageStyle.BUBBLES) return row;
    for (var child = row.get_first_child (); child != null; child = child.get_next_sibling ()) {
        if (child.has_css_class ("message-bubble")) return child;
    }
    assert_not_reached ();
}

private async void check_reply_highlights (ConversationView view, RpcClient rpc) throws Error {
    var roster = new MentionRoster ();
    roster.add_member (new MentionMember (1, "Morgan", "morgan@example.org", true));
    var mine = yield retry_fixture (rpc, 200, 26);
    var reply = RpcParsers.parse_message (object_from_json ("""
        {"id":201,"fromId":42,"text":"First reply",
         "quote":{"messageId":200,"authorDisplayName":"Me","text":"Original"}}
        """));
    var other = RpcParsers.parse_message (object_from_json ("""
        {"id":202,"fromId":42,"text":"Second reply",
         "quote":{"messageId":201,"authorDisplayName":"Me","text":"First reply"}}
        """));
    // Same quoted display name, different authors.
    view.messages.splice (0, view.messages.get_n_items (), {mine, reply, other});
    assert (reply.is_reply_to_self && !other.is_reply_to_self);
    var mention = new Message ();
    mention.text = "Hi @Morgan";
    mine.text = mention.text;
    var previous = MessageRow.style;
    foreach (var style in new MessageStyle[] {
            MessageStyle.BUBBLES, MessageStyle.IRC, MessageStyle.WORKSPACE }) {
        MessageRow.style = style;
        assert (highlight_target (reply, roster).has_css_class ("mentions-me"));
        assert (!highlight_target (other, roster).has_css_class ("mentions-me"));
        assert (highlight_target (mention, roster).has_css_class ("mentions-me"));
        assert (!highlight_target (mine, roster).has_css_class ("mentions-me"));
    }
    // An original outside the loaded history updates the bound bubble.
    MessageRow.style = MessageStyle.BUBBLES;
    yield retry_fixture (rpc, 199, 26);
    var older = other.dup ();
    older.id = 203;
    older.quote_msg_id = 199;
    view.messages.append (older);
    var bubble = highlight_target (older, roster);
    for (int i = 0; i < 100 && !older.is_reply_to_self; i++) yield nap (10);
    assert (bubble.has_css_class ("mentions-me"));
    MessageRow.style = previous;
}

private async void check_mention_completion_ui (Dc.Application app, Dc.Window window) {
    try {
        for (int i = 0; i < 100 && app.rpc.account_id == 0; i++) yield nap (50);
        var rpc = app.rpc;
        assert (rpc.account_id == 1);
        yield nap (100);
        yield rpc.call ("test_chats", Params.begin ().build ());
        yield rpc.add_contact_to_chat (10, 42);
        yield window.open_chat_from_notification (1, 10);
        var view = window.current_view ();
        assert (view != null);
        var compose = search_widget (view, typeof (ComposeBar));
        var entry = search_widget (compose, typeof (Gtk.TextView));
        var popup = search_widget (entry, typeof (Gtk.Popover));
        assert (popup != null && popup.has_css_class ("mention-popover"));

        view.focus_entry ();
        view.type_into_entry ("@");
        for (int i = 0; i < 100 && !popup.get_mapped (); i++) yield nap (10);
        assert (popup.get_mapped ());
        assert (search_widget (popup, typeof (Gtk.Label), "Alice") != null);
        assert (search_widget (popup, typeof (Gtk.Label), "Bob") == null);

        // Core sends only ChatModified. Keep the existing @ query open.
        yield rpc.add_contact_to_chat (10, 43);
        for (int i = 0; i < 100 && search_widget (popup, typeof (Gtk.Label), "Bob") == null; i++)
            yield nap (10);
        assert (popup.get_mapped ());
        assert (search_widget (popup, typeof (Gtk.Label), "Bob") != null);

        yield rpc.remove_contact_from_chat (10, 43);
        for (int i = 0; i < 100 && search_widget (popup, typeof (Gtk.Label), "Bob") != null; i++)
            yield nap (10);
        assert (popup.get_mapped ());
        assert (search_widget (popup, typeof (Gtk.Label), "Bob") == null);
        assert (search_widget (popup, typeof (Gtk.Label), "Alice") != null);
        yield check_reply_highlights (view, rpc);
        window.destroy ();
        rpc.stop ();
        stdout.printf ("Mention completion follows group membership events: PASS\n");
    } catch (Error e) { error ("Mention completion UI: %s", e.message); }
}

public int run_mention_completion_ui_test () {
    Adw.init ();
    var app = new Dc.Application ();
    app.flags |= ApplicationFlags.NON_UNIQUE;
    try { app.register (null); }
    catch (Error e) { error ("Register mention completion test: %s", e.message); }
    var window = new Dc.Window (app);
    window.present ();
    var loop = new MainLoop ();
    check_mention_completion_ui.begin (app, window, () => { loop.quit (); });
    loop.run ();
    return 0;
}
