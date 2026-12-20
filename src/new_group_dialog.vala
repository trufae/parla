namespace Dc {

    public class NewGroupDialog : Adw.Dialog {

        public signal void group_created (int chat_id);

        private RpcClient rpc;
        private int account_id;
        private bool is_channel;
        private string kind_label;
        private Gtk.Entry name_entry;
        private Gtk.ListBox member_listbox;
        private GenericArray<Contact> members = new GenericArray<Contact> ();
        private LocalFile? picked_avatar = null;
        private Adw.Avatar avatar_widget;

        public NewGroupDialog (RpcClient rpc, bool is_channel = false) {
            this.rpc = rpc;
            this.account_id = rpc.account_id;
            this.is_channel = is_channel;
            this.kind_label = is_channel ? _("Channel") : _("Group");
            this.title = is_channel ? _("New Channel") : _("New Group");
            this.content_width = 360;
            this.content_height = 480;
            this.closed.connect (() => { picked_avatar = null; });

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            var header = new Adw.HeaderBar ();
            var create_btn = new Gtk.Button.with_label (_("Create"));
            create_btn.add_css_class ("suggested-action");
            create_btn.clicked.connect (() => {
                do_create.begin ();
            });
            header.pack_end (create_btn);
            box.append (header);

            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            content.margin_start = 16;
            content.margin_end = 16;
            content.margin_top = 12;
            content.margin_bottom = 16;

            /* Avatar */
            avatar_widget = new Adw.Avatar (72, kind_label, true);
            avatar_widget.halign = Gtk.Align.CENTER;
            content.append (avatar_widget);

            var avatar_btn = new Gtk.Button.with_label (_("Set Avatar"));
            avatar_btn.halign = Gtk.Align.CENTER;
            avatar_btn.add_css_class ("flat");
            avatar_btn.clicked.connect (() => {
                pick_avatar.begin ();
            });
            content.append (avatar_btn);

            /* Name */
            var name_lbl = new Gtk.Label (is_channel ? _("Channel Name") : _("Group Name"));
            name_lbl.add_css_class ("heading");
            name_lbl.halign = Gtk.Align.START;
            content.append (name_lbl);

            name_entry = new Gtk.Entry ();
            name_entry.placeholder_text = is_channel ? _("My Channel")
                                                     : _("My Group");
            name_entry.changed.connect (() => {
                avatar_widget.text = name_entry.text.length > 0
                    ? name_entry.text : kind_label;
            });
            content.append (name_entry);
            name_lbl.mnemonic_widget = name_entry;

            bool direct_add = rpc.can_add_members_directly (is_channel);
            if (is_channel) {
                string text = _("Only you can write in a channel. Members read messages without seeing each other.");
                if (!direct_add)
                    text += "\n\n" + _("After creating the channel, open Chat Details and select Invite Link to invite subscribers.");
                var hint = new Gtk.Label (text);
                hint.wrap = true;
                hint.xalign = 0;
                hint.add_css_class ("dim-label");
                hint.add_css_class ("caption");
                content.append (hint);
                create_btn.update_property (Gtk.AccessibleProperty.DESCRIPTION, text);
            }

            if (direct_add) append_member_picker (content);

            var scroll = new Gtk.ScrolledWindow ();
            scroll.vexpand = true;
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = content;
            box.append (scroll);

            this.child = box;
        }

        private void append_member_picker (Gtk.Box content) {
            content.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            /* Members */
            var members_header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var members_lbl = new Gtk.Label (_("Members"));
            members_lbl.add_css_class ("heading");
            members_lbl.halign = Gtk.Align.START;
            members_lbl.hexpand = true;
            members_header.append (members_lbl);
            content.append (members_header);

            /* Add member button — opens contact picker */
            var add_btn = new Gtk.Button.with_label (_("Add Member…"));
            add_btn.add_css_class ("suggested-action");
            add_btn.clicked.connect (on_pick_member);
            content.append (add_btn);

            /* Member list */
            member_listbox = new Gtk.ListBox ();
            member_listbox.selection_mode = Gtk.SelectionMode.NONE;
            member_listbox.add_css_class ("boxed-list");
            content.append (member_listbox);
        }

        private void on_pick_member () {
            if (rpc.account_id != account_id) return;
            var picker = new ContactPickerDialog (rpc);
            picker.contact_picked.connect (add_member);
            picker.present (this);
        }

        public void add_member (int contact_id, string email) {
            if (member_listbox == null || email.length == 0 || !email.contains ("@")) return;

            // Only a manually entered address on a legacy Core lacks an ID.
            foreach (var member in members) {
                if (contact_id > 0 && member.id > 0
                        ? member.id == contact_id : member.address == email) return;
            }

            var contact = new Contact ();
            contact.id = contact_id;
            contact.address = email;
            members.add (contact);

            var row = new Adw.ActionRow ();
            row.title = email;

            var avatar = new Adw.Avatar (28, email, true);
            row.add_prefix (avatar);

            var remove_btn = new Gtk.Button.from_icon_name ("user-trash-symbolic");
            remove_btn.valign = Gtk.Align.CENTER;
            remove_btn.add_css_class ("flat");
            remove_btn.add_css_class ("error");
            remove_btn.clicked.connect (() => {
                members.remove (contact);
                member_listbox.remove (row);
            });
            row.add_suffix (remove_btn);

            member_listbox.append (row);
        }

        private async void do_create () {
            if (rpc.account_id != account_id) return;
            var avatar = picked_avatar;
            string name = name_entry.text.strip ();
            if (name.length == 0) {
                name_entry.add_css_class ("error");
                return;
            }
            name_entry.remove_css_class ("error");

            try {
                int new_chat_id = is_channel
                    ? yield rpc.create_broadcast (name)
                    : yield rpc.create_group (name, true);
                if (rpc.account_id != account_id) return;

                /* Set avatar if picked */
                if (avatar != null) {
                    try {
                        yield rpc.set_chat_profile_image (new_chat_id, avatar.path);
                    } catch (Error ae) {
                        /* non-fatal */
                    }
                }

                /* Add members */
                foreach (var member in members) {
                    try {
                        int contact_id = member.id;
                        if (contact_id <= 0)
                            contact_id = yield rpc.get_or_create_contact_for (account_id, member.address);
                        if (rpc.account_id != account_id) return;
                        yield rpc.add_contact_to_chat (new_chat_id, contact_id);
                    } catch (Error me) {
                        /* skip failed member, continue */
                    }
                }

                if (rpc.account_id == account_id) group_created (new_chat_id);
                this.close ();
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        private async void pick_avatar () {
            var file = yield pick_image_file (
                (Gtk.Window) this.get_root (),
                is_channel ? _("Select Channel Avatar") : _("Select Group Avatar"));
            if (file != null && get_root () != null) {
                picked_avatar = file;
                avatar_widget.custom_image = load_avatar (file.path);
            }
        }
    }
}
