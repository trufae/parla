using Dc;

private void test_poll_updates () {
    var p = new PollState ();
    try {
        assert (!p.apply_updates ("""[null,{"payload":false},{"payload":{"v":2,"t":"create"}},
            {"payload":{"v":1,"t":"create","q":{},"opts":[null,4]}},
            {"payload":{"v":1,"t":"create","q":"?","opts":[{"id":"a","text":"A"},{"id":"a","text":"B"}]}}]"""));
        assert (!p.ready);
        assert (p.apply_updates ("""[
            {"serial":1,"payload":{"v":1,"t":"create","q":" Lunch? ","anon":false,"multi":true,"creator":"alice",
                "opts":[{"id":"x","text":" Rice "},{"id":"y","text":"Soup"}]}},
            {"serial":2,"payload":{"v":1,"t":"vote","voter":"bob","ids":["x","x",{},"y","z"],"name":" Bob "}},
            {"serial":3,"payload":{"v":1,"t":"vote","voter":"alice","ids":["y"],"name":"Alice"}},
            {"serial":4,"payload":{"v":1,"t":"vote","voter":"ignored","ids":["z"]}},
            {"serial":5,"payload":{"v":1,"t":"close","by":"bob"}}
        ]"""));
        assert (p.ready && p.serial == 5 && p.question == "Lunch?" && p.options[0] == "Rice");
        assert (!p.closed && p.total == 2 && p.count (0) == 1 && p.count (1) == 2);
        assert (string.joinv (",", p.voters (1)) == "Alice,Bob" && p.selection ("bob") == 3);
        assert (p.close_update ("bob", false) == null);
        assert (!p.apply_updates ("""[{"serial":3,"payload":{"v":1,"t":"retract","voter":"alice"}}]"""));
        assert (p.apply_updates ("[" + p.retract_update ("bob") + "]"));
        assert (p.total == 1 && p.count (0) == 0 && p.count (1) == 1);
        string close = p.close_update ("alice", true);
        assert (json_str (object_from_json (close), "summary") == "Final results · 1 vote");
        assert (p.apply_updates ("[" + close + "," + p.vote_update ("bob", "Bob", 1) + "]"));
        assert (p.closed && p.total == 1 && p.retract_update ("alice") == null);
    } catch (Error e) { error ("%s", e.message); }
}

private void test_poll_quiz () {
    var draft = new PollDraft ();
    draft.question = " 2 + 2? ";
    draft.options = { "3", "4" };
    draft.multiple = draft.quiz = true;
    assert (!draft.valid ());
    draft.correct = 1;
    draft.explanation = " Four. ";
    var p = new PollState ();
    try {
        string create = draft.create_update ("creator");
        assert (json_str (object_from_json (create), "document") == "2 + 2?");
        assert (p.apply_updates ("[" + create + "]"));
        assert (p.anonymous && !p.multiple && p.quiz && p.correct == 1 && p.explanation == "Four.");
        assert (p.vote_update ("a:test", "Private", 3) == null);
        string vote = p.vote_update ("a:test", "Private", 1);
        assert (!vote.contains ("Private") && vote.contains ("1 answer"));
        assert (p.apply_updates ("[" + vote + "]"));
        assert (!p.apply_updates ("""[
            {"payload":{"v":1,"t":"vote","voter":"a:test","ids":["o2"]}},
            {"payload":{"v":1,"t":"retract","voter":"a:test"}}
        ]"""));
        assert (p.selection ("a:test") == 1 && p.voters (0).length == 0);
        assert (p.retract_update ("a:test") == null);
    } catch (Error e) { error ("%s", e.message); }
}

public void register_poll_tests () {
    Test.add_func ("/poll/updates", test_poll_updates);
    Test.add_func ("/poll/quiz", test_poll_quiz);
}

private async Gtk.Widget wait_poll_widget (Gtk.Widget root, Type type, string? text = null) {
    for (int i = 0; i < 200; i++) {
        var widget = search_widget (root, type, text);
        if (widget != null && widget.visible) return widget;
        yield nap (10);
    }
    error ("Missing %s %s", type.name (), text ?? "");
}

private async void check_poll_card (string binary) {
    var rpc = new RpcClient ();
    try {
        yield rpc.start ({ binary });
        rpc.account_id = 1;
        var settings = new SettingsManager ();
        settings.webxdc_apps = false;
        Webxdc.setup (rpc, settings);
        var draft = new PollDraft ();
        draft.question = "Tea?";
        draft.options = { "Black", "Green" };
        draft.anonymous = false;
        draft.multiple = true;
        int id = yield PollSession.send_new (rpc, 1, 10, draft, 12);
        var messages = yield rpc.get_parsed_messages_for (1, { id, 44 });
        var msg = messages[0];
        var row = new MessageRow (msg, null, null, BubbleAvatarDisplay.NONE, false, false, null, null, 1);
        var card = yield wait_poll_widget (row, typeof (PollCard));
        var vote = (Gtk.Button) search_widget (card, typeof (Gtk.Button), _("Vote"));
        assert (!vote.sensitive && search_widget (card, typeof (Gtk.ProgressBar)) == null);
        var check = (Gtk.CheckButton) search_widget (card, typeof (Gtk.CheckButton));
        check.active = true;
        assert (vote.sensitive);
        var session = (yield Webxdc.card_info (1, id)).poll;
        assert (session.pending == 1);
        yield rpc.call ("send_webxdc_status_update", Params.begin ().add_int (1).add_int (id)
            .add_string (session.state.vote_update ("other", "Other", 2)).add_string ("").build ());
        Webxdc.card_event (rpc, 1, "WebxdcStatusUpdate", object_from_json ("""{"msgId":43}"""));
        yield wait_poll_widget (card, typeof (Gtk.Label), ngettext ("%u vote", "%u votes", 1).printf (1));
        assert (check.active && vote.sensitive);
        vote.clicked ();
        var bar = (Gtk.ProgressBar) yield wait_poll_widget (card, typeof (Gtk.ProgressBar));
        assert (bar.fraction == 0.5 && session.state.selection ("self-id") == 1);
        var results = (Gtk.Expander) search_widget (card, typeof (Gtk.Expander));
        assert (results != null);
        results.expanded = true;
        assert (search_widget (results, typeof (Gtk.Label), "Other") != null);
        assert (search_widget (card, typeof (Gtk.Label), "1  ·  50%") != null);
        yield rpc.call ("send_webxdc_status_update", Params.begin ().add_int (1).add_int (id)
            .add_string (session.state.vote_update ("third", "Third", 1)).add_string ("").build ());
        Webxdc.card_event (rpc, 1, "WebxdcStatusUpdate", object_from_json ("""{"msgId":43}"""));
        yield wait_poll_widget (card, typeof (Gtk.Label), "2  ·  67%");
        assert (bar == search_widget (card, typeof (Gtk.ProgressBar)));
        assert (results.expanded && search_widget (results, typeof (Gtk.Label), "Other") != null);
        var retract = (Gtk.Button) search_widget (card, typeof (Gtk.Button), _("Retract Vote"));
        retract.clicked ();
        yield wait_poll_widget (card, typeof (Gtk.CheckButton));
        assert (session.state.total == 2 && session.state.selection ("self-id") == 0);
        yield session.submit (session.state.close_update ("self-id", true));
        assert (search_widget (card, typeof (Gtk.CheckButton)) == null);
        assert (search_widget (card, typeof (Gtk.Label), _("Final results")) != null);
        var other = yield Webxdc.card_info (1, 44);
        assert (other.name == "Poll" && other.poll == null);
        /* A new binding must use the new instance even with a reused ID.
           One choice submits immediately, and quiz answers cannot be undone. */
        Webxdc.forget_account (rpc, 1);
        draft.quiz = true;
        draft.correct = 1;
        draft.explanation = "Explanation";
        yield PollSession.send_new (rpc, 1, 10, draft);
        row = new MessageRow (msg, null, null, BubbleAvatarDisplay.NONE, false, false, null, null, 1);
        card = yield wait_poll_widget (row, typeof (PollCard));
        assert (search_widget (card, typeof (Gtk.Button), _("Vote")) == null);
        assert (search_widget (card, typeof (Gtk.Label), "Explanation") == null);
        ((Gtk.CheckButton) search_widget (card, typeof (Gtk.CheckButton))).active = true;
        yield wait_poll_widget (card, typeof (Gtk.Label), "Explanation");
        assert (search_widget (card, typeof (Gtk.Label), "✗") != null);
        assert (search_widget (card, typeof (Gtk.Button), _("Retract Vote")) == null);

        var dialog = new PollDialog ();
        var send = (Gtk.Button) search_widget (dialog.child, typeof (Gtk.Button), _("Send"));
        assert (send != null && !send.sensitive);
        ((Gtk.Button) search_widget (dialog.child, typeof (Gtk.Button), _("Add an Option"))).clicked ();
        ((Gtk.Button) search_widget (dialog.child, typeof (Gtk.Button), _("Remove option"))).clicked ();
        assert (!send.sensitive);
        var question = (Gtk.Entry) search_widget (dialog.child, typeof (Gtk.Entry));
        question.text = "Which one?";
        var options = question.get_next_sibling ().get_next_sibling ();
        var first = options.get_first_child ();
        var second = options.get_last_child ();
        ((Gtk.Entry) search_widget (first, typeof (Gtk.Entry))).text = "One";
        assert (!send.sensitive);
        ((Gtk.Entry) search_widget (second, typeof (Gtk.Entry))).text = "Two";
        assert (send.sensitive);
        var quiz = (Adw.SwitchRow) search_widget (dialog.child, typeof (Gtk.Label),
            _("Quiz mode")).get_ancestor (typeof (Adw.SwitchRow));
        var multiple = (Adw.SwitchRow) search_widget (dialog.child, typeof (Gtk.Label),
            _("Multiple answers")).get_ancestor (typeof (Adw.SwitchRow));
        multiple.active = true;
        quiz.active = true;
        assert (!send.sensitive && !multiple.visible);
        quiz.active = false;
        assert (multiple.visible && multiple.active && send.sensitive);
        quiz.active = true;
        ((Gtk.Entry) search_widget (second, typeof (Gtk.Entry))).activate ();
        assert (options.get_last_child () != second && !send.sensitive);
        ((Gtk.CheckButton) second.get_first_child ()).active = true;
        assert (send.sensitive);
        Webxdc.forget_account (rpc, 1);
    } catch (Error e) { error ("%s", e.message); }
    rpc.stop ();
}

public int run_poll_ui_test (string binary, string archive) {
    Environment.set_variable ("PARLA_TEST_SERVER", "polls", true);
    Environment.set_variable ("PARLA_TEST_POLL", archive, true);
    Environment.set_variable ("PARLA_TEST_LOG", "/dev/null", true);
    Environment.set_variable ("DC_ACCOUNTS_PATH", "", true);
    Adw.init ();
    var loop = new MainLoop ();
    check_poll_card.begin (binary, () => loop.quit ());
    loop.run ();
    return 0;
}
