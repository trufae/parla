using Dc;

private async void check_chat_navigation (Adw.Window window, ChatSplitView split,
                                        Gtk.Widget sidebar, Gtk.Box content,
                                        Gtk.Entry draft) {
    for (int i = 0; i < 100 && !split.get_mapped (); i++) yield nap (20);
    assert (split.get_mapped ());
    assert (!split.collapsed && split.show_sidebar);
    split.desktop.min_sidebar_width = 48;
    split.desktop.max_sidebar_width = 48;
    split.desktop.sidebar_width_unit = Adw.LengthUnit.PX;
    split.show_sidebar = false;
    yield nap (50);
    assert (!split.show_sidebar);

    // Reparent the existing pages, preserving their content and focus.
    draft.text = "Unsent draft";
    draft.grab_focus ();
    split.collapsed = true;
    yield nap (50);
    var navigation = split.child as Adw.NavigationView;
    assert (navigation != null);
    assert (!navigation.pop_on_escape);
    assert (!split.show_sidebar);
    assert (navigation.visible_page.child == content);
    assert (navigation.navigation_stack.get_n_items () == 2);
    assert (window.get_focus ().is_ancestor (draft));

    // The native swipe target must span the whole page for touchscreen
    // drags AND touchpad scrolling, including away from the screen edge.
    foreach (bool drag in new bool[] { true, false }) {
        var area = navigation.get_swipe_area (Adw.NavigationDirection.BACK, drag);
        assert (area.x == 0 && area.y == 0);
        assert (area.width == navigation.get_width ());
        assert (area.height == navigation.get_height ());
        assert (area.width > 200 && area.height > 200);
    }

    int changes = 0;
    split.notify["show-sidebar"].connect (() => { changes++; });
    // A completed native back gesture pops the page, without going through
    // the app's sidebar button. Its result must still reach visibility users.
    assert (navigation.pop ());
    assert (split.show_sidebar && changes == 1);
    assert (navigation.visible_page.child == sidebar);
    assert (!navigation.pop ());
    assert (changes == 1);

    // Reopening the same chat must work after a gesture, without duplicates.
    split.show_sidebar = false;
    split.show_sidebar = false;
    assert (changes == 2 && navigation.navigation_stack.get_n_items () == 2);
    assert (draft.text == "Unsent draft");
    split.show_sidebar = true;
    assert (changes == 3 && navigation.visible_page.child == sidebar);

    // Desktop widths and hidden-sidebar controls survive a round trip.
    split.collapsed = false;
    assert (split.child == split.desktop && split.show_sidebar);
    assert (split.desktop.sidebar == sidebar && split.desktop.content == content);
    assert (split.desktop.min_sidebar_width == 48);
    assert (split.desktop.max_sidebar_width == 48);
    split.show_sidebar = false;
    assert (!split.show_sidebar && changes == 4);
    assert (draft.text == "Unsent draft");

    // Resizing while a navigation animation is in flight must not leave
    // duplicate parents, stale pages, or a lost draft.
    Gtk.Settings.get_default ().gtk_enable_animations = true;
    for (int i = 0; i < 3; i++) {
        split.collapsed = true;
        split.show_sidebar = true;
        split.show_sidebar = false;
        split.collapsed = false;
        assert (split.desktop.content == content);
        assert (draft.text == "Unsent draft");
        yield nap (50);
    }
    window.destroy ();
}

public int run_chat_navigation_ui_test () {
    Adw.init ();
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    var sidebar = new Gtk.Label ("Chats");
    var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    var messages = new Gtk.ScrolledWindow ();
    messages.vexpand = true;
    messages.hscrollbar_policy = Gtk.PolicyType.NEVER;
    messages.child = new Gtk.Label ("Conversation");
    content.append (messages);
    var draft = new Gtk.Entry ();
    content.append (draft);
    var split = new ChatSplitView (sidebar, content);
    var window = new Adw.Window ();
    window.set_default_size (400, 500);
    window.content = split;
    window.present ();
    var loop = new MainLoop ();
    check_chat_navigation.begin (window, split, sidebar, content, draft,
                                () => { loop.quit (); });
    loop.run ();
    stdout.printf ("Chat navigation: full-width touch/touchpad area, back, reopen, drafts and resizing passed.\n");
    return 0;
}

private async Adw.ActionRow? find_profile_action (Dc.Window window, ConversationView group,
                                                  string action) {
    string tooltip = _("View profile for %s").printf ("Sender");
    var avatar = (Gtk.Button) search_widget (group, typeof (Gtk.Button), tooltip);
    assert (avatar != null && avatar.child is Adw.Avatar);
    avatar.clicked ();

    var profile = window.visible_dialog as ChatInfoDialog;
    assert (profile != null);
    for (int i = 0; i < 100; i++) {
        var label = search_widget (profile, typeof (Gtk.Label), action);
        if (label != null) return label.get_ancestor (typeof (Adw.ActionRow)) as Adw.ActionRow;
        yield nap (20);
    }
    return null;
}

private async void check_profile_image_viewer (Dc.Window window) {
    var profile = window.visible_dialog as ChatInfoDialog;
    var avatar = search_widget (profile, typeof (Gtk.Button), _("View image")) as Gtk.Button;
    var viewer = profile.child.get_last_child ();
    assert (avatar != null && viewer.has_css_class ("image-viewer-overlay"));
    var parent = viewer.get_parent ();
    avatar.clicked ();
    var fullscreen = viewer.get_root () as Gtk.Window;
    assert (fullscreen != null && fullscreen.transient_for == window && fullscreen.modal);
    // Bare Xvfb has no window manager to honor fullscreen requests.
    // On macOS, also check the actual transition and the dialog bounds.
    if (Platform.is_macos ()) {
        for (int i = 0; i < 100 && (!fullscreen.is_fullscreen ()
                || viewer.get_width () <= profile.get_width ()); i++) yield nap (20);
        assert (fullscreen.is_fullscreen () && viewer.get_width () > profile.get_width ());
    }
    assert (viewer.get_mapped () && !profile.can_close);
    var controllers = fullscreen.observe_controllers ();
    Gtk.EventControllerKey? keys = null;
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        keys = controllers.get_item (i) as Gtk.EventControllerKey;
        if (keys != null && keys.propagation_phase == Gtk.PropagationPhase.CAPTURE) break;
    }
    assert (keys != null && keys.key_pressed (Gdk.Key.x, 0, 0));
    assert (viewer.visible && !profile.can_close);
    assert (keys.key_pressed (Gdk.Key.q, 0, 0));
    for (int i = 0; i < 100 && fullscreen.get_mapped (); i++) yield nap (20);
    assert (!fullscreen.get_mapped ());
    assert (!viewer.visible && viewer.get_parent () == parent);
    assert (profile.can_close && window.visible_dialog == profile);

    // A window manager close during startup must also restore the overlay.
    avatar.clicked ();
    var reopened = viewer.get_root () as Gtk.Window;
    assert (reopened != window && reopened != fullscreen);
    reopened.close ();
    for (int i = 0; i < 100 && reopened.get_mapped (); i++) yield nap (20);
    assert (!reopened.get_mapped ());
    assert (!viewer.visible && viewer.get_parent () == parent && profile.can_close);

    window.settings.save_fullscreen_images (false);
    avatar.clicked ();
    assert (viewer.get_root () == window && viewer.visible && !profile.can_close);
    profile.close ();
    assert (!viewer.visible && profile.can_close && window.visible_dialog == profile);
}

private Gtk.MenuButton chat_title_menu (Dc.Window window) {
    var search = search_widget (window, typeof (Gtk.Button),
        _("Search in conversation (%s)").printf (Platform.primary_shortcut_text ("F")));
    var header = (Adw.HeaderBar) search.get_ancestor (typeof (Adw.HeaderBar));
    return (Gtk.MenuButton) search_widget (header.title_widget, typeof (Gtk.MenuButton));
}

#if A11Y
[CCode (cname = "gtk_test_accessible_assert_property", cheader_filename = "gtk/gtk.h")]
private extern void assert_menu_property (Gtk.Accessible item, Gtk.AccessibleProperty property, string value);
#endif

private Gtk.Widget? chat_menu_action (Gtk.Popover menu, string label) {
    var text = search_widget (menu, typeof (Gtk.Label), label);
    if (text == null) return null;
    for (var item = text.get_parent (); item != null; item = item.get_parent ()) {
        if (item.accessible_role != Gtk.AccessibleRole.MENU_ITEM) continue;
#if A11Y
        assert_menu_property (item, Gtk.AccessibleProperty.LABEL, label);
        if (label == _("Gallery"))
            assert (Gtk.test_accessible_has_property (item, Gtk.AccessibleProperty.KEY_SHORTCUTS));
#endif
        return item;
    }
    error ("No menu item for %s", label);
}

private async void open_chat_menu (Gtk.MenuButton title) {
    // Let a closing dialog return focus before GTK opens the next popup.
    for (int i = 0; i < 100 && !title.grab_focus (); i++) yield nap (20);
    title.popup ();
    yield nap (100);
    assert (title.popover is Gtk.PopoverMenu);
    assert (title.popover.get_mapped ());
}

private async VoiceCall wait_for_ended_call (Gtk.Application app) {
    for (int i = 0; i < 100; i++) {
        foreach (var top in app.get_windows ()) {
            if (top is VoiceCall && !((VoiceCall) top).active) return (VoiceCall) top;
        }
        yield nap (20);
    }
    error ("Call window did not reach the ended state");
}

private async void check_chat_menu (Dc.Window window) {
    var title = chat_title_menu (window);
    assert (title.get_mapped () && title.label == "Sender");
    var menu = title.popover;
    assert (!menu.get_mapped ());
    yield open_chat_menu (title);
    assert (chat_menu_action (menu, _("Profile Details")).get_mapped ());
    assert (chat_menu_action (menu, _("Chat Details")) == null);
    assert (chat_menu_action (menu, _("Profile Details")).activate ());
    for (int i = 0; i < 100 && window.visible_dialog == null; i++) yield nap (20);
    var profile = window.visible_dialog as ChatInfoDialog;
    assert (!menu.get_mapped () && profile != null && profile.chat_id == 22);
    for (int i = 0; i < 100 && search_widget (profile, typeof (Gtk.Label), "sender@example.org") == null; i++)
        yield nap (20);
    assert (search_widget (profile, typeof (Gtk.Label), "sender@example.org") != null);
    profile.close ();

    yield open_chat_menu (title);
    assert (chat_menu_action (menu, _("Gallery")).activate ());
    for (int i = 0; i < 100 && (window.visible_dialog == null ||
            window.visible_dialog.get_width () == 0); i++) yield nap (20);
    assert (!menu.get_mapped () && window.visible_dialog is GalleryDialog);
    assert (window.visible_dialog.title == _("Gallery"));
    window.visible_dialog.close ();

    foreach (bool video in new bool[] { false, true }) {
        yield open_chat_menu (title);
        var action = chat_menu_action (menu, video ? _("Start video call") : _("Start voice call"));
        bool supported = video ? VoiceCall.video_supported () : VoiceCall.supported ();
        assert ((action != null) == supported);
        if (!supported) {
            title.popdown ();
            continue;
        }
        assert (action.get_mapped () && action.sensitive);
        assert (action.activate ());
        var outgoing = yield wait_for_ended_call (window.application);
        assert (!menu.get_mapped ());
        assert (outgoing.title == (video ? _("Video call") : _("Voice call")));
        assert (search_widget (outgoing, typeof (Gtk.Label), "Sender") != null);
        outgoing.close ();
    }
}

private async void check_contact_profile (Dc.Application app, Dc.Window window) {
    // Exercise the switch without presenting Settings. On libadwaita 1.5,
    // closing it before the first frame leaves it behind the contact profile.
    var preferences = new SettingsDialog (window, app.rpc);
    var row = retry_widget (preferences.child, _("Open images in full screen")) as Adw.ActionRow;
    assert (row != null);
    var toggle = row.activatable_widget as Gtk.Switch;
    assert (toggle != null && !toggle.active && !window.settings.fullscreen_images);
    toggle.active = true;
    var restored = new SettingsManager ();
    restored.load ();
    assert (window.settings.fullscreen_images && restored.fullscreen_images);

    var size_row = retry_widget (preferences.child, _("Profile picture size")) as Adw.ComboRow;
    assert (size_row != null && size_row.selected == (uint) MessageAvatarSize.DEFAULT);
    size_row.selected = (uint) MessageAvatarSize.LARGE;
    restored.load ();
    assert (restored.message_avatar_size == MessageAvatarSize.LARGE);

    window.settings.save_bubble_avatar_display (BubbleAvatarDisplay.BOTH);
    var group = window.current_view ();
    string tooltip = _("View profile for %s").printf ("Sender");
    for (int i = 0; i < 100 && search_widget (group, typeof (Gtk.Button), tooltip) == null; i++)
        yield nap (20);
    var sender_button = search_widget (group, typeof (Gtk.Button), tooltip) as Gtk.Button;
    assert (sender_button != null && ((Adw.Avatar) sender_button.child).size == 48);
    var start = yield find_profile_action (window, group, _("Start Chat"));
    assert (start != null);
    assert (search_widget (window.visible_dialog, typeof (Gtk.Label), "sender@example.org") != null);
    yield check_profile_image_viewer (window);
    assert (window.current_chat_id == 10 && window.chat_store.get_n_items () == 12);
    start.activated ();
    for (int i = 0; i < 100 && window.current_chat_id != 22; i++) yield nap (20);
    assert (window.current_chat_id == 22);
    assert (window.visible_dialog == null);

    yield check_chat_menu (window);
    if (VoiceCall.supported ()) {
        // The fake Core supplies a ringing message without an IncomingCall event.
        var direct = window.current_view ();
        Gtk.Button? answer = null;
        for (int i = 0; i < 100; i++) {
            answer = search_widget (direct, typeof (Gtk.Button), _("Answer call")) as Gtk.Button;
            if (answer != null && answer.get_mapped ()) break;
            yield nap (20);
        }
        assert (answer != null && answer.get_mapped ());
        try { yield app.rpc.call ("test_expire_call", Params.begin ().build ()); }
        catch (Error e) { error ("Expire test call: %s", e.message); }
        answer.clicked ();
        var incoming = yield wait_for_ended_call (app);
        assert (search_widget (incoming, typeof (Gtk.Label),
            _("This call is no longer ringing")) != null);
        incoming.close ();
    }

    var title = chat_title_menu (window);
    yield open_chat_menu (title);
    assert (window.select_chat_by_id (10));
    assert (!title.active && title.label == "Chat 10");
    yield nap (100);
    foreach (string format in new string[] { "legacy", "2.71", "unavailable" }) {
        try { yield app.rpc.call ("test_key_format", Params.begin ().add_string (format).build ()); }
        catch (Error e) { error ("Switch key format: %s", e.message); }
        var compare = yield find_profile_action (window, group, _("Compare Message Keys"));
        assert (compare != null);
        var profile = window.visible_dialog;
        compare.activated ();
        var keys = window.visible_dialog as Adw.AlertDialog;
        assert (keys != null && keys.heading == _("Compare Message Keys"));
        for (int i = 0; i < 100 && keys.body == _("Loading encryption keys…"); i++) yield nap (20);
        if (format == "unavailable") {
            assert (keys.extra_child == null);
            assert (keys.body == _("Parla could not load both message key fingerprints for this chat."));
        } else {
            assert (search_widget (keys, typeof (Gtk.Label), "🐵 ⚽ 🎸 🚁 🐧\n🐼 🐙 🌵 🐻 🐭") != null);
            var full = search_widget (keys, typeof (Gtk.Expander)) as Gtk.Expander;
            assert (full != null && ((Gtk.Label) full.child).label ==
                "2E6F A2CB 23B5 32D7 2863\n4B58 64B0 8F61 A9ED 9443\n\n"
                + "CCCB 5AA9 F6E1 141C 9431\n65F1 DB18 B18C BCF7 0487");
        }
        keys.close ();
        profile.close ();
    }

    var open = yield find_profile_action (window, group, _("Open Chat"));
    assert (open != null);
    open.activated ();
    assert (window.current_chat_id == 22);
}

public void test_call_compatibility () {
    var chat = object_from_json ("""{"chatType":"Single","canSend":false}""");
    assert (!VoiceCall.can_call (chat, true));
    assert (!VoiceCall.can_call (chat, false));
    chat.set_boolean_member ("isContactRequest", true);
    assert (VoiceCall.can_call (chat, true));
    assert (!VoiceCall.can_call (chat, false));
    foreach (string flag in new string[] { "isSelfTalk", "isDeviceChat", "isDeviceTalk" }) {
        chat.set_boolean_member (flag, true);
        assert (!VoiceCall.can_call (chat, true));
        chat.remove_member (flag);
    }
    chat.set_boolean_member ("isEncrypted", false);
    assert (!VoiceCall.can_call (chat, true));
    chat.set_boolean_member ("isEncrypted", true);
    assert (VoiceCall.can_call (chat, true));
    chat.remove_member ("isContactRequest");
    assert (!VoiceCall.can_call (chat, false));
    chat.remove_member ("canSend");
    assert (VoiceCall.can_call (chat, false));

    var event = object_from_json ("""{"kind":"IncomingCallAccepted","chat_id":23,"msg_id":2329}""");
    assert (!VoiceCall.accepted_here (event, false));
    assert (VoiceCall.accepted_here (event, true));
    event.set_boolean_member ("from_this_device", false);
    assert (!VoiceCall.accepted_here (event, true));
    event.set_boolean_member ("from_this_device", true);
    assert (VoiceCall.accepted_here (event, false));
}

private Adw.AlertDialog? call_dialog (VoiceCall call) {
    // libadwaita can use a separate window for a fixed-size voice call.
    foreach (var top in Gtk.Window.list_toplevels ()) {
        if (top.transient_for == call && top.visible)
            return search_widget (top, typeof (Adw.AlertDialog)) as Adw.AlertDialog;
    }
    return call.visible_dialog as Adw.AlertDialog;
}

private async void check_background_call (Dc.Application app, Dc.Window window) {
    if (!VoiceCall.supported ()) return;
    assert (!window.settings.call_notifications_enabled);
    try { yield app.rpc.call ("test_background_call", Params.begin ().build ()); }
    catch (Error e) { error ("Deliver background call: %s", e.message); }

    VoiceCall? incoming = null;
    for (int i = 0; i < 100; i++) {
        foreach (var app_window in app.get_windows ()) {
            if (app_window is VoiceCall) incoming = (VoiceCall) app_window;
        }
        if (incoming != null && search_widget (incoming, typeof (Gtk.Label),
                _("For profile %s").printf ("Secondary profile")) != null) break;
        yield nap (20);
    }
    assert (incoming != null && incoming.active && incoming.get_mapped ());
    assert (incoming.modal && incoming.transient_for == window);
    assert (search_widget (incoming, typeof (Gtk.Label), "Background caller") != null);
    var encryption = search_widget (incoming, typeof (Gtk.Label),
        _("This call and all your chats are end-to-end encrypted."));
    assert (encryption != null && encryption.visible);
    var verify = search_widget (incoming, typeof (CallVerificationButton)) as CallVerificationButton;
    assert (verify != null && !verify.visible && call_dialog (incoming) == null);
    assert (search_widget (incoming, typeof (Gtk.Button), _("Compare Message Keys")) == null);
    assert (search_widget (incoming, typeof (Gtk.Label),
        _("For profile %s").printf ("Secondary profile")) != null);
    assert (app.rpc.account_id == 1 && window.current_chat_id == 22);

    app.activate_action ("decline-call", new Variant ("(ii)", 1, 2329));
    assert (incoming.active);

    // Supply a comparison code without a live microphone or a network call.
    string code = "🐸 🐰 🎾 🍎\n🦋 🍒 🐵 💡";
    verify.set_code (code);
    assert (verify.visible && verify.label == _("Verify Call"));
    assert (search_widget (incoming, typeof (Gtk.Label), code) == null);
    verify.clicked ();
    var dialog = call_dialog (incoming);
    assert (dialog != null && dialog.heading == _("Verify Call"));
    var emojis = dialog.extra_child as Gtk.Label;
    assert (emojis.label == code && emojis.selectable && emojis.get_direction () == Gtk.TextDirection.LTR);
    dialog.close ();
    assert (verify.visible && call_dialog (incoming) == null);
    verify.clicked ();
    verify.set_code (null);
    assert (!verify.visible && call_dialog (incoming) == null);
    verify.set_code (code);
    verify.clicked ();
    assert (call_dialog (incoming) != null);

    try { yield app.rpc.call ("test_background_call_answered", Params.begin ().build ()); }
    catch (Error e) { error ("Resolve background call: %s", e.message); }
    for (int i = 0; i < 100 && incoming.active; i++) yield nap (20);
    assert (!incoming.active && !incoming.modal);
    assert (!encryption.visible && !verify.visible && call_dialog (incoming) == null);
    assert (search_widget (incoming, typeof (Gtk.Label), _("Answered on another device")) != null);
    incoming.close ();
}

/* Uses the offline account fixture from chat_lifetime_test.py --navigation. */
private async void check_chat_navigation_window (Dc.Application app, Dc.Window window) {
    for (int i = 0; i < 200 && window.chat_store.get_n_items () != 12; i++) yield nap (25);
    assert (window.chat_store.get_n_items () == 12);
    var split = (ChatSplitView) search_widget (window, typeof (ChatSplitView));
    assert (!split.collapsed && split.desktop.min_sidebar_width == 48);
    assert (!chat_title_menu (window).visible);
    yield window.open_chat_from_notification (1, 10);
    yield nap (300);
    var view = window.current_view ();
    var composer = search_widget (view, typeof (ComposeBar));
    var draft = (Gtk.TextView) search_widget (composer, typeof (Gtk.TextView));
    draft.buffer.text = "Draft survives going back";

    window.set_default_size (390, 640);
    for (int i = 0; i < 100 && !split.collapsed; i++) yield nap (20);
    assert (split.collapsed && !split.show_sidebar);
    assert (window.settings.sidebar_mode == SidebarMode.COMPACT);
    var navigation = (Adw.NavigationView) split.child;
    assert (navigation.pop ());
    yield nap (100);
    assert (split.show_sidebar && !window.is_chat_visible (10));
    assert (!navigation.visible_page.child.has_css_class ("sidebar-compact"));
    var search = search_widget (navigation.visible_page, typeof (Gtk.SearchEntry));
    assert (search != null && search.visible);

    // Activate the current chat's actual list row after the native back action.
    var chat = (ChatRow) search_widget (navigation.visible_page, typeof (ChatRow));
    assert (chat != null && chat.chat_id == 10);
    var row = (Gtk.ListBoxRow) chat.get_parent ();
    ((Gtk.ListBox) row.get_parent ()).row_activated (row);
    yield nap (100);
    assert (!split.show_sidebar && window.current_chat_id == 10);
    assert (window.current_view () == view);
    assert (draft.buffer.text == "Draft survives going back");
    assert (view.compose_entry_has_focus ());

    var title = chat_title_menu (window);
    yield open_chat_menu (title);
    assert (title.popover.get_width () <= window.get_width ());
    assert (chat_menu_action (title.popover, _("Chat Details")).get_mapped ());
    assert (chat_menu_action (title.popover, _("Gallery")).get_mapped ());
    assert (chat_menu_action (title.popover, _("Start voice call")) == null);
    assert (chat_menu_action (title.popover, _("Start video call")) == null);
    title.popdown ();

    window.set_default_size (920, 640);
    for (int i = 0; i < 100 && split.collapsed; i++) yield nap (20);
    assert (!split.collapsed && split.show_sidebar);
    assert (split.desktop.min_sidebar_width == 48);
    assert (split.desktop.sidebar.has_css_class ("sidebar-compact"));
    assert (window.settings.sidebar_mode == SidebarMode.COMPACT);
    assert (draft.buffer.text == "Draft survives going back");
    yield check_contact_profile (app, window);
    yield check_background_call (app, window);
    app.rpc.stop ();
    window.destroy ();
}

public int run_chat_navigation_window_test () {
    Adw.init ();
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    var settings = new SettingsManager ();
    settings.save_notifications_enabled (false);
    var reloaded = new SettingsManager ();
    reloaded.load ();
    assert (!reloaded.notifications_enabled && reloaded.call_notifications_enabled);
    settings.save_call_notifications_enabled (false);
    settings.save_notifications_enabled (true);
    reloaded.load ();
    assert (reloaded.notifications_enabled && !reloaded.call_notifications_enabled);
    settings.save_sidebar_mode (SidebarMode.COMPACT);
    settings.save_message_style (MessageStyle.BUBBLES);
    var app = new Dc.Application ();
    app.flags |= ApplicationFlags.NON_UNIQUE;
    try { app.register (null); }
    catch (Error e) { error ("Register navigation test: %s", e.message); }
    var window = new Dc.Window (app);
    window.present ();
    var loop = new MainLoop ();
    check_chat_navigation_window.begin (app, window, () => { loop.quit (); });
    loop.run ();
    stdout.printf ("Chat navigation, drafts, contact profiles and fullscreen images passed.\n");
    return 0;
}
