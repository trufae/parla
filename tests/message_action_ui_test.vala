using Dc;

private void check_message_times () {
    var start = new DateTime.local (2026, 1, 5, 12, 34, 58);
    var first = new Message () { id = 1, text = "One", timestamp = start.to_unix () };
    var last = new Message () { id = 2, text = "Two", timestamp = first.timestamp + 1 };
    assert (MessageRow.shares_time (first, last));
    last.timestamp = first.timestamp + 60;
    assert (!MessageRow.shares_time (first, last));
    last.timestamp = first.timestamp + 3;
    last.is_outgoing = true;
    assert (!MessageRow.shares_time (first, last));
    last.is_outgoing = false;
    assert (MessageRow.shares_time (first, last));
    foreach (var style in new MessageStyle[] {
            MessageStyle.BUBBLES, MessageStyle.IRC, MessageStyle.WORKSPACE }) {
        MessageRow.style = style;
        var row = new MessageRow (first, null, null, BubbleAvatarDisplay.NONE,
                                  false, true, null, null, 0, false);
        assert (search_widget (row, typeof (Gtk.Label), "12:34") == null);
        row = new MessageRow (last, first);
        assert (search_widget (row, typeof (Gtk.Label), "12:35") != null);
    }
}

public int run_message_action_ui_test () {
    Adw.init ();
    check_message_times ();
    Markdown.mode = MarkdownMode.ENABLED;
    MessageRow.self_display_name = "Morgan";
    var msg = new Message ();
    msg.id = 42;
    msg.sender_name = "A&B <C>";
    string body = "waves **hello** https://example.com";
    var call = RpcParsers.parse_message (object_from_json ("""
        {"id":43,"fromId":1,"isInfo":false,"viewType":"Call","state":28,
         "text":"Canceled call"}
        """));
    foreach (var style in new MessageStyle[] {
            MessageStyle.BUBBLES, MessageStyle.IRC, MessageStyle.WORKSPACE }) {
        MessageRow.style = style;
        msg.text = "/me " + body;
        var row = new MessageRow (msg);
        string markup = "* <b>A&amp;B &lt;C&gt;</b> " + Markdown.format (body);
        var label = search_widget (row, typeof (Gtk.Label), markup) as Gtk.Label;
        assert (label != null && label.selectable);
        assert (label.get_text () == "* A&B <C> waves hello https://example.com");
        assert (label.has_css_class ("message-action"));
#if A11Y
        assert (MessageRow.accessible_summary (msg).has_prefix ("A&B <C> waves"));
#endif

        msg.is_forwarded = true;
        row = new MessageRow (msg);
        assert (search_widget (row, typeof (Gtk.Label), Markdown.format (msg.text)) != null);
        msg.is_forwarded = false;

        foreach (string text in new string[] { "/me", "/me  ", "/meet Alex", "try /me waving" }) {
            msg.text = text;
            row = new MessageRow (msg);
            assert (search_widget (row, typeof (Gtk.Label), Markdown.format (text)) != null);
        }

        msg.is_outgoing = true;
        msg.text = "/me\tstarts a checklist\n* [ ] one item";
        row = new MessageRow (msg);
        assert (search_widget (row, typeof (Gtk.Label),
            "* <b>Morgan</b> starts a checklist") != null);
        string? edited = null;
        row.checkbox_toggle_requested.connect ((id, text) => {
            assert (id == 42);
            edited = text;
        });
        var task = search_widget (row, typeof (Gtk.Button), "⬜") as Gtk.Button;
        assert (task != null);
        task.clicked ();
        assert (edited == "/me\tstarts a checklist\n* [x] one item");
        msg.is_outgoing = false;

        msg.full_message_expanded = true;
        msg.full_message_text = "/me reads the full text";
        row = new MessageRow (msg);
        assert (search_widget (row, typeof (Gtk.Label),
            "* <b>A&amp;B &lt;C&gt;</b> reads the full text") != null);
        msg.full_message_expanded = false;
        msg.full_message_text = null;

        row = new MessageRow (call);
        label = search_widget (row, typeof (Gtk.Label), call.text) as Gtk.Label;
        assert (label != null && label.halign == Gtk.Align.CENTER);
        assert (label.has_css_class ("dim-label") && label.has_css_class ("caption"));
#if A11Y
        assert (MessageRow.accessible_summary (call) == _("Info") + ": " + call.text);
#endif
    }
    return 0;
}
