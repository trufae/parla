namespace Dc {
    internal class PollDialog : Adw.Dialog {
        public signal void submitted (PollDraft draft);

        private Gtk.Entry question;
        private Gtk.Box options;
        private int option_count;
        private Gtk.Button add;
        private Gtk.CheckButton anonymous;
        private Gtk.CheckButton multiple;
        private Gtk.CheckButton quiz;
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
            content_width = 400;
            content_height = 500;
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
            question.changed.connect (update);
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
            form.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            anonymous = new Gtk.CheckButton.with_label (_("Anonymous voting"));
            anonymous.active = true;
            form.append (anonymous);
            multiple = new Gtk.CheckButton.with_label (_("Multiple answers"));
            form.append (multiple);
            quiz = new Gtk.CheckButton.with_label (_("Quiz mode"));
            quiz.toggled.connect (update);
            form.append (quiz);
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

        private void add_option () {
            var row = new OptionRow ();
            var first = options.get_first_child () as OptionRow;
            if (first != null) row.correct.group = first.correct;
            row.entry.changed.connect (update);
            row.correct.toggled.connect (update);
            row.remove_button.clicked.connect (remove_option);
            options.append (row);
            option_count++;
            update ();
            row.entry.grab_focus ();
        }

        private void remove_option (Gtk.Button button) {
            options.remove (button.get_parent ());
            option_count--;
            update ();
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
                row.remove_button.visible = option_count > 2;
            }
            add.visible = n < PollDraft.MAX_OPTIONS;
            if (quiz.active) multiple.active = false;
            multiple.sensitive = !quiz.active;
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
