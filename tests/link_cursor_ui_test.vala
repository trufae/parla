using Dc;

private Graphene.Point label_byte_point (Gtk.Label label, int index) {
    int x, y;
    label.get_layout_offsets (out x, out y);
    var rect = label.get_layout ().index_to_pos (index);
    double px = x + (rect.x + rect.width / 2.0) / Pango.SCALE;
    double py = y + (rect.y + rect.height / 2.0) / Pango.SCALE;
    return { (float) px, (float) py };
}

private void hover_label_byte (Gtk.Label label, Gtk.EventControllerMotion motion,
                                int index, bool enter) {
    var p = label_byte_point (label, index);
    if (enter) motion.enter (p.x, p.y);
    else motion.motion (p.x, p.y);
}

private void check_link_menu (MessageRow row, Gtk.Label label, string uri) {
    // Right click without hover, even when the previous cursor is stale.
    label.set_cursor_from_name ("pointer");
    Graphene.Point p;
    assert (label.compute_point (row, label_byte_point (label, 0), out p));
    assert (!MessageLinks.show_menu_at (row, label, p.x, p.y));
    label.set_cursor_from_name ("text");
    assert (label.compute_point (row, label_byte_point (label,
        label.get_text ().index_of (uri) + uri.length - 1), out p));
    var target = row.pick (p.x, p.y, Gtk.PickFlags.DEFAULT);
    assert (target.get_ancestor (typeof (Gtk.Label)) == label);
    assert (MessageLinks.show_menu_at (row, label, p.x, p.y));
    var open = search_widget (row, typeof (PopoverButton), _("Open Link")) as PopoverButton;
    assert (open != null);
    assert (search_widget (row, typeof (PopoverButton), _("Copy Link")) != null);
    string? activated = null;
    label.activate_link.connect ((link) => {
        activated = link;
        return true;
    });
    open.selected ();
    assert (activated == uri);
    ((Gtk.Popover) open.get_ancestor (typeof (Gtk.Popover))).popdown ();
}

public int run_link_cursor_ui_test () {
    Adw.init ();
    foreach (var style in new MessageStyle[] {
            MessageStyle.BUBBLES, MessageStyle.IRC, MessageStyle.WORKSPACE }) {
        MessageRow.style = style;
        var msg = new Message ();
        string second = "https://example.org/query?a=1&b=2";
        msg.text = "Préface https://example.com/path tail " + second;
        var row = new MessageRow (msg);
        var label = search_widget (row, typeof (Gtk.Label),
            Markdown.format (msg.text)) as Gtk.Label;
        assert (label != null && label.selectable);
        var window = new Gtk.Window ();
        window.child = row;
        window.set_default_size (320, 240);
        window.present ();
        var deadline = get_monotonic_time () + 2 * TimeSpan.SECOND;
        while ((!label.get_mapped () || label.get_width () == 0) &&
                get_monotonic_time () < deadline)
            MainContext.default ().iteration (false);
        assert (label.get_mapped () && label.get_width () > 0);
        label.select_region (0, 0);
        Gtk.EventControllerMotion? motion = null;
        var controllers = label.observe_controllers ();
        for (uint i = 0; i < controllers.get_n_items (); i++) {
            motion = controllers.get_item (i) as Gtk.EventControllerMotion;
            if (motion != null && motion.propagation_phase == Gtk.PropagationPhase.CAPTURE) break;
            motion = null;
        }
        assert (motion != null);
        int link_index = msg.text.index_of ("https://") + 2;
        // Entering a link must work even without a separate motion event.
        hover_label_byte (label, motion, link_index, true);
        assert (label.cursor.get_name () == "pointer");
        hover_label_byte (label, motion, link_index + 1, false);
        assert (label.cursor.get_name () == "pointer");
        hover_label_byte (label, motion, 0, false);
        assert (label.cursor.get_name () == "text");
        hover_label_byte (label, motion, link_index, false);
        motion.leave ();
        assert (label.cursor.get_name () == "text");
        // Text selection keeps GTK's selection cursor and link behavior.
        label.select_region (0, -1);
        hover_label_byte (label, motion, link_index, true);
        assert (label.cursor.get_name () == "text");
        label.select_region (0, 0);
        check_link_menu (row, label, second);
        window.destroy ();
    }
    stdout.printf ("Chat link cursors and context menus passed for all three message styles.\n");
    return 0;
}
