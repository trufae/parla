namespace Dc {
    internal class PollDialog : Adw.Dialog {
        public signal void submitted (PollDraft draft);

        private Gtk.Entry question;
        private Gtk.Box options;
        private int option_count;
        private Gtk.Button add;
        private Adw.SwitchRow anonymous;
        private Adw.SwitchRow multiple;
        private Adw.SwitchRow quiz;
        private Gtk.Label hint;
        private Gtk.Entry explanation;
        private Gtk.Button send;

        private class OptionRow : Gtk.Box {
            public Gtk.Entry entry = new Gtk.Entry ();
            public Gtk.CheckButton correct = new Gtk.CheckButton ();
            public Gtk.Button remove_button;

            public OptionRow () {
                Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 6);
                correct.tooltip_text = _("Correct answer");
                append (correct);
                entry.hexpand = true;
                entry.max_length = 150;
                append (entry);
                remove_button = flat_icon_button ("list-remove-symbolic", _("Remove option"));
                append (remove_button);
            }
        }

        public PollDialog () {
            title = _("New Poll");
            content_width = 420;
            content_height = 550;
            var toolbar = new Adw.ToolbarView ();
            var header = new Adw.HeaderBar ();
            send = new Gtk.Button.with_label (_("Send"));
            send.add_css_class ("suggested-action");
            send.clicked.connect (submit);
            header.pack_end (send);
            toolbar.add_top_bar (header);

            var form = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            form.margin_start = form.margin_end = 16;
            form.margin_top = form.margin_bottom = 16;
            question = new Gtk.Entry ();
            question.placeholder_text = _("Ask a question");
            question.max_length = 300;
            question.add_css_class ("heading");
            question.changed.connect (update);
            question.activate.connect (focus_next_option);
            form.append (question);

            var heading = new Gtk.Label (_("Poll options"));
            heading.add_css_class ("heading");
            heading.xalign = 0;
            form.append (heading);
            options = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            form.append (options);
            add = flat_button (_("Add an Option"));
            add.clicked.connect (add_option);
            form.append (add);
            var settings = new Adw.PreferencesGroup ();
            anonymous = new Adw.SwitchRow ();
            anonymous.title = _("Anonymous voting");
            anonymous.active = true;
            anonymous.notify["active"].connect (update_privacy);
            update_privacy ();
            settings.add (anonymous);
            multiple = new Adw.SwitchRow ();
            multiple.title = _("Multiple answers");
            settings.add (multiple);
            quiz = new Adw.SwitchRow ();
            quiz.title = _("Quiz mode");
            quiz.notify["active"].connect (update);
            settings.add (quiz);
            form.append (settings);
            hint = new Gtk.Label (_("Select the correct answer above. Quiz answers are final."));
            hint.add_css_class ("dim-label");
            hint.add_css_class ("caption");
            hint.wrap = true;
            hint.xalign = 0;
            form.append (hint);
            explanation = new Gtk.Entry ();
            explanation.placeholder_text = _("Explanation (optional)");
            explanation.max_length = 500;
            form.append (explanation);
            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = form;
            toolbar.content = scroll;
            child = toolbar;
            add_option ();
            add_option ();
            set_focus (question);
        }

        private void update_privacy () {
            anonymous.subtitle = anonymous.active
                ? _("Voter names are hidden")
                : _("Everyone can see who voted for each option");
        }

        private void focus_next_option (Gtk.Entry entry) {
            var next = entry == question ? options.get_first_child () : entry.get_parent ().get_next_sibling ();
            if (next != null) ((OptionRow) next).entry.grab_focus ();
            else if (entry.text.strip () != "" && option_count < PollDraft.MAX_OPTIONS) add_option ();
            else if (send.sensitive) send.grab_focus ();
        }

        private void add_option () {
            if (option_count >= PollDraft.MAX_OPTIONS) return;
            var row = new OptionRow ();
            var first = options.get_first_child () as OptionRow;
            if (first != null) row.correct.group = first.correct;
            row.entry.changed.connect (update);
            row.entry.activate.connect (focus_next_option);
            row.correct.toggled.connect (update);
            row.remove_button.clicked.connect (remove_option);
            options.append (row);
            option_count++;
            update ();
            row.entry.grab_focus ();
        }

        private void remove_option (Gtk.Button button) {
            var row = button.get_parent ();
            var neighbor = row.get_next_sibling () ?? row.get_prev_sibling ();
            options.remove (row);
            option_count--;
            update ();
            ((OptionRow) neighbor).entry.grab_focus ();
        }

        private PollDraft draft () {
            var d = new PollDraft ();
            d.question = question.text.strip ();
            d.anonymous = anonymous.active;
            d.multiple = multiple.active && !quiz.active;
            d.quiz = quiz.active;
            d.explanation = explanation.text.strip ();
            for (var item = options.get_first_child (); item != null; item = item.get_next_sibling ()) {
                var row = (OptionRow) item;
                string text = row.entry.text.strip ();
                if (text == "") continue;
                if (row.correct.active) d.correct = d.options.length;
                d.options += text;
            }
            return d;
        }

        private void update () {
            int n = 0;
            for (var item = options.get_first_child (); item != null; item = item.get_next_sibling ()) {
                var row = (OptionRow) item;
                row.entry.placeholder_text = _("Option %d").printf (++n);
                row.correct.visible = quiz.active;
#if A11Y
                row.correct.update_property (Gtk.AccessibleProperty.LABEL,
                    _("Mark option %d as correct").printf (n), -1);
                row.remove_button.update_property (Gtk.AccessibleProperty.LABEL,
                    _("Remove option %d").printf (n), -1);
#endif
                row.remove_button.visible = option_count > 2;
            }
            add.visible = n < PollDraft.MAX_OPTIONS;
            // Preserve the user's multiple-answer preference across mode changes.
            multiple.visible = !quiz.active;
            hint.visible = explanation.visible = quiz.active;
            send.sensitive = draft ().valid ();
        }

        private void submit () {
            var poll = draft ();
            if (!poll.valid ()) return;
            submitted (poll);
            close ();
        }
    }
}
