namespace Dc {
    /* The regular app button remains visible until a valid create arrives. */
    internal class PollCard : Gtk.Box {
        private PollSession session;
        private PollState poll;
        private Gtk.Box content;
        private Gtk.Label question;
        private Gtk.Label kind;
        private Gtk.Label total;
        private Gtk.Button stop;
        private Gtk.Button? vote;
        private bool voting;
        private int displayed_vote = -1;
        private Gtk.ProgressBar[] bars = {};
        private Gtk.Label[] scores = {};
        private Gtk.Box? voter_list;
        private Gtk.Button? retract;
        private Gtk.Expander? results_expander;

        public PollCard (PollSession session, Gtk.Button app_options) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 6, visible: false);
            add_css_class ("poll-card");
            hexpand = false;
            this.session = session;
            poll = session.state;
            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var title = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
            title.hexpand = true;
            question = label ("", "poll-question");
            question.selectable = true;
            title.append (question);
            kind = label ("", "caption");
            kind.add_css_class ("dim-label");
            title.append (kind);
            header.append (title);
            app_options.valign = Gtk.Align.START;
            header.append (app_options);
            append (header);
            content = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            content.margin_top = content.margin_bottom = 4;
            append (content);
            append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            var footer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            total = label ("", "caption");
            total.add_css_class ("dim-label");
            total.hexpand = true;
            footer.append (total);
            stop = flat_button (_("Stop Poll"));
            stop.add_css_class ("caption");
            stop.clicked.connect (confirm_stop);
            footer.append (stop);
            append (footer);

            session.bind_property ("sending", this, "sensitive",
                BindingFlags.SYNC_CREATE | BindingFlags.INVERT_BOOLEAN);
            session.changed.connect (render);
            session.invalidated.connect (on_invalidated);
            render ();
            session.refresh ();
        }

        private void on_invalidated () {
            session.refresh ();
        }

        private static Gtk.Label label (string text, string? css = null) {
            var result = new Gtk.Label (text);
            if (css != null) result.add_css_class (css);
            result.xalign = 0;
            result.wrap = true;
            result.wrap_mode = Pango.WrapMode.WORD_CHAR;
            result.max_width_chars = 36;
            return result;
        }

        private void render () {
            if (!poll.ready) return;
            visible = true;
            stop.visible = poll.can_close (session.self_addr, session.sender);
            total.label = poll.quiz
                ? ngettext ("%u answer", "%u answers", poll.total).printf (poll.total)
                : ngettext ("%u vote", "%u votes", poll.total).printf (poll.total);
            int mine = poll.selection (session.voter);
            bool results = poll.closed || mine != 0;
            if (question.label != poll.question) question.label = poll.question;
            kind.label = poll.closed ? _("Final results")
                : poll.quiz ? (poll.anonymous ? _("Anonymous quiz") : _("Public quiz"))
                : poll.multiple ? (poll.anonymous ? _("Anonymous poll · Multiple answers")
                                                 : _("Public poll · Multiple answers"))
                : poll.anonymous ? _("Anonymous poll") : _("Public poll");
            // Remote votes should never steal focus or collapse voter details.
            if (voting && !results) return;
            if (results && displayed_vote == mine) {
                update_results ();
                return;
            }
            voting = !results;
            displayed_vote = results ? mine : -1;
            while (content.get_first_child () != null) content.remove (content.get_first_child ());
            vote = retract = null;
            results_expander = null;
            voter_list = null;
            bars = {};
            scores = {};
            if (results) build_results (mine);
            else build_choices ();
        }

        private void build_choices () {
            if (poll.quiz) content.append (label (_("Quiz answers are final."), "caption"));
            Gtk.CheckButton? first = null;
            for (int i = 0; i < poll.options.length; i++) {
                var check = new Gtk.CheckButton ();
                check.add_css_class ("poll-option");
                var text = label (poll.options[i]);
                text.hexpand = true;
                text.margin_start = 8;
                check.child = text;
#if A11Y
                check.update_property (Gtk.AccessibleProperty.LABEL, poll.options[i], -1);
#endif
                if (!poll.multiple) {
                    if (first == null) first = check;
                    else check.group = first;
                }
                check.set_data<int> ("option", 1 << i);
                check.active = (session.pending & (1 << i)) != 0;
                check.sensitive = session.voter != "";
                check.toggled.connect (on_toggle);
                content.append (check);
            }
            if (poll.multiple) {
                vote = new Gtk.Button.with_label (_("Vote"));
                vote.add_css_class ("suggested-action");
                vote.sensitive = session.pending != 0;
                vote.clicked.connect (submit_choices);
                content.append (vote);
            }
        }

        private void on_toggle (Gtk.CheckButton check) {
            int bit = check.get_data<int> ("option");
            if (poll.multiple) {
                if (check.active) session.pending |= bit;
                else session.pending &= ~bit;
                vote.sensitive = session.pending != 0;
            } else if (check.active) {
                send.begin (poll.vote_update (session.voter, MessageRow.self_display_name, bit));
            }
        }

        private void submit_choices () {
            send.begin (poll.vote_update (session.voter, MessageRow.self_display_name, session.pending));
        }

        private void build_results (int mine) {
            for (int i = 0; i < poll.options.length; i++) {
                bool chosen = (mine & (1 << i)) != 0;
                bool correct = poll.quiz && i == poll.correct;
                bool wrong = poll.quiz && chosen && !correct;
                var option = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                var text = label (poll.options[i]);
                if (chosen) text.add_css_class ("heading");
                text.hexpand = true;
                row.append (text);
                if (correct || chosen) {
                    var mark = new Gtk.Label (wrong ? "✗" : "✓");
                    mark.add_css_class (wrong ? "error" : correct ? "success" : "heading");
                    mark.tooltip_text = wrong ? _("Your answer was incorrect")
                        : correct && chosen ? _("Your answer was correct")
                        : correct ? _("Correct answer") : _("Your vote");
#if A11Y
                    mark.update_property (Gtk.AccessibleProperty.LABEL, mark.tooltip_text, -1);
#endif
                    row.append (mark);
                }
                var score = new Gtk.Label (null);
                score.add_css_class ("poll-score");
                scores += score;
                row.append (score);
                option.append (row);
                var bar = new Gtk.ProgressBar ();
                if (correct || wrong) bar.add_css_class (wrong ? "incorrect" : "correct");
                else if (!chosen) bar.add_css_class ("unselected");
                bars += bar;
                option.append (bar);
                content.append (option);
            }
            if (poll.explanation != "") content.append (label (poll.explanation, "poll-explanation"));
            if (!poll.anonymous) {
                results_expander = new Gtk.Expander (_("View voters"));
                voter_list = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
                results_expander.child = voter_list;
                results_expander.notify["expanded"].connect (update_voters);
                content.append (results_expander);
            }
            if (!poll.quiz && mine != 0) {
                retract = flat_button (_("Retract Vote"));
                retract.clicked.connect (on_retract);
                content.append (retract);
            }
            update_results ();
        }

        private void update_results () {
            for (int i = 0; i < bars.length; i++) {
                uint count = poll.count (i);
                double fraction = poll.total == 0 ? 0 : (double) count / poll.total;
                scores[i].label = "%u  ·  %d%%".printf (count, (int) (fraction * 100 + 0.5));
                bars[i].fraction = fraction;
#if A11Y
                bars[i].update_property (Gtk.AccessibleProperty.LABEL, poll.options[i], -1);
#endif
            }
            if (retract != null) retract.visible = !poll.closed;
            if (results_expander != null) {
                results_expander.visible = poll.total > 0;
                update_voters ();
            }
        }

        private void update_voters () {
            if (results_expander == null || !results_expander.expanded) return;
            while (voter_list.get_first_child () != null)
                voter_list.remove (voter_list.get_first_child ());
            for (int i = 0; i < poll.options.length; i++) {
                var voters = poll.voters (i);
                if (voters.length == 0) continue;
                voter_list.append (label (poll.options[i], "heading"));
                var names = label (string.joinv (", ", voters), "caption");
                names.selectable = true;
                voter_list.append (names);
            }
        }

        private void on_retract () {
            send.begin (poll.retract_update (session.voter));
        }

        private void confirm_stop () {
            stop_poll.begin ();
        }

        private async void stop_poll () {
            if (yield confirm_action (this, _("Stop Poll?"),
                    _("Everyone will see the final results. Voting cannot be reopened."),
                    "stop", _("Stop Poll")))
                yield send (poll.close_update (session.self_addr, session.sender));
        }

        private async void send (string? update) {
            try {
                yield session.submit (update);
            } catch (Error e) {
                if (!poll.multiple) voting = false;
                render ();
                if (get_root () != null) show_error (this, _("Could not update poll: ") + e.message);
            }
        }
    }
}
