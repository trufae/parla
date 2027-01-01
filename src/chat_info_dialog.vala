namespace Dc {

    /* Mute presets; seconds < 0 means forever (matches the official
       app's set). */
    public const string[] MUTE_DURATION_LABELS = {
        N_("For 1 hour"), N_("For 8 hours"), N_("For 1 day"), N_("For 7 days"), N_("Forever")
    };
    public const int[] MUTE_DURATION_SECONDS = {
        3600, 28800, 86400, 604800, -1
    };

    public delegate void RowActivated ();
    public delegate void ComboSelected (uint index);

    public class ChatInfoDialog : Adw.Dialog {

        private unowned Window app_window;
        private RpcClient rpc;
        public int chat_id { get; private set; }
        private int account_id;
        private bool dialog_closed = false;
        private Gtk.DropDown timer_combo;
        private Adw.ActionRow timer_row;
        private const int[] TIMER_VALUES = { 0, 60, 300, 1800, 3600, 21600, 86400, 604800, 2419200 };
        private int64 current_timer = 0;
        private uint timer_revision = 0;
        private bool updating_timer = false;
        private bool saving_timer = false;
        private bool can_set_timer = false;
        private Gtk.Box description_section;
        private Gtk.TextView description_view;
        private Gtk.Label description_status;
        private Gtk.Button description_save;
        private Gtk.Button description_reload;
        private string? saved_description;
        private bool saving_description;
        private uint description_revision;
        private ulong description_handler;
        private bool is_group = false;
        private Gtk.ListBox? members_list = null;
        private Gtk.Box content;
        private ImageViewer viewer;
        private string chat_name = "";
        private bool is_channel = false;
        private bool can_edit_members = false;
        private bool is_unpromoted = false;
        private Contact? dm_contact = null;

        public signal void chat_deleted (int chat_id);
        public signal void chat_changed ();
        public signal void contact_blocked (int chat_id);

        private Gtk.ListBox boxed_list () {
            var list = new Gtk.ListBox ();
            list.selection_mode = Gtk.SelectionMode.NONE;
            list.add_css_class ("boxed-list");
            return list;
        }

        private Adw.ActionRow action_row (string title, string subtitle,
                                          string icon_name) {
            var row = new Adw.ActionRow ();
            row.title = title;
            row.subtitle = subtitle;
            row.add_prefix (new Gtk.Image.from_icon_name (icon_name));
            row.activatable = true;
            return row;
        }

        // ActionRow carrying a trailing drop-down; on_selected fires with the
        // chosen index.
        private Adw.ActionRow dropdown_row (string title, string[] labels,
                                            uint active, ComboSelected on_selected) {
            var row = new Adw.ActionRow ();
            row.title = title;
            var combo = new Gtk.DropDown.from_strings (labels);
            combo.selected = active;
            combo.valign = Gtk.Align.CENTER;
            combo.notify["selected"].connect (() => on_selected (combo.selected));
            row.add_suffix (combo);
            row.activatable_widget = combo;
            return row;
        }

        // action_row + its activation handler + append, in one call.
        private Adw.ActionRow add_action_row (Gtk.ListBox list, string title,
                                              string subtitle, string icon,
                                              RowActivated activate) {
            var row = action_row (title, subtitle, icon);
            row.activated.connect (() => activate ());
            list.append (row);
            return row;
        }

        public ChatInfoDialog (Window window, RpcClient rpc, int chat_id,
                               int contact_id = 0, string? address = null) {
            this.app_window = window;
            this.rpc = rpc;
            this.chat_id = chat_id;
            this.account_id = rpc.account_id;
            this.title = chat_id > 0 ? _("Chat Details") : _("Contact Details");
            this.content_width = 360;
            this.content_height = 500;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            var header = new Adw.HeaderBar ();
            header.show_end_title_buttons = true;
            box.append (header);

            content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            content.margin_start = 16;
            content.margin_end = 16;
            content.margin_top = 12;
            content.margin_bottom = 16;

            var spinner = new Gtk.Spinner ();
            spinner.spinning = true;
            spinner.halign = Gtk.Align.CENTER;
            spinner.margin_top = 40;
            content.append (spinner);

            var scroll = new Gtk.ScrolledWindow ();
            scroll.vexpand = true;
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = content;
            box.append (scroll);

            /* Same image viewer the conversation uses, overlaid on the
               dialog (the window-level one would be hidden behind it). */
            viewer = new ImageViewer ();
            viewer.set_window (window);

            var overlay = new Gtk.Overlay ();
            overlay.child = box;
            overlay.add_overlay (viewer.widget);
            this.child = overlay;

            /* Route keys to the viewer while it is open, so Escape closes
               the viewer, not the dialog. */
            var kc = new Gtk.EventControllerKey ();
            kc.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            kc.key_pressed.connect ((kv, code, state) => {
                if (viewer.visible) return viewer.handle_key (kv, state);
                return false;
            });
            ((Gtk.Widget) this).add_controller (kc);

            /* Adw.Dialog handles Escape itself before the controller above —
               block it while the viewer is up and dismiss the viewer from
               close_attempt. */
            viewer.widget.notify["visible"].connect (() => {
                can_close = !viewer.visible;
            });
            close_attempt.connect (() => {
                if (viewer.visible) viewer.hide ();
            });

            ulong timer_handler = app_window.chat_ephemeral_timer_changed.connect (
                (acct, chat, timer) => {
                    if (acct != account_id || chat != this.chat_id) return;
                    timer_revision++;
                    current_timer = timer;
                    refresh_timer ();
                });
            closed.connect (() => {
                dialog_closed = true;
                app_window.disconnect (timer_handler);
                if (description_handler != 0) app_window.disconnect (description_handler);
            });
            load_info.begin (spinner, contact_id, address);
        }

        private void refresh_timer () {
            if (dialog_closed || timer_combo == null) return;
            updating_timer = true;
            var labels = new Gtk.StringList (null);
            uint selected = TIMER_VALUES.length;
            for (uint i = 0; i < TIMER_VALUES.length; i++) {
                labels.append (ephemeral_duration (TIMER_VALUES[i]));
                if (TIMER_VALUES[i] == current_timer) selected = i;
            }
            if (selected == TIMER_VALUES.length)
                labels.append (ephemeral_duration (current_timer));
            timer_combo.model = labels;
            timer_combo.selected = selected;
            timer_row.sensitive = can_set_timer && !saving_timer;
            updating_timer = false;
        }

        private async void save_timer (int timer) {
            if (dialog_closed) return;
            saving_timer = true;
            timer_row.sensitive = false;
            uint revision = timer_revision;
            try {
                yield rpc.set_chat_ephemeral_timer_for (account_id, chat_id, timer);
                // An event received while saving is newer than this request.
                if (!dialog_closed && revision == timer_revision)
                    app_window.chat_ephemeral_timer_changed (account_id, chat_id, timer);
            } catch (Error e) {
                if (!dialog_closed)
                    show_error (this, _("Could not change disappearing messages: ") + e.message);
            } finally {
                saving_timer = false;
                refresh_timer ();
            }
        }

        private async void load_info (Gtk.Spinner spinner, int contact_id, string? address) {
            try {
                if (chat_id == 0) {
                    if (contact_id <= 0 && address != null) {
                        contact_id = yield rpc.lookup_contact_for (account_id, address);
                        if (dialog_closed || rpc.account_id != account_id) return;
                    }
                    if (contact_id > 0) {
                        chat_id = yield rpc.get_chat_id_by_contact_for (account_id, contact_id);
                        if (dialog_closed || rpc.account_id != account_id) return;
                    }
                    if (chat_id <= 0) {
                        var contact = new Contact ();
                        if (contact_id > 0) {
                            var obj = yield rpc.get_contact_for (account_id, contact_id);
                            if (dialog_closed || rpc.account_id != account_id) return;
                            if (obj == null) throw new IOError.NOT_FOUND (_("Contact is no longer available"));
                            contact = RpcParsers.parse_contact (contact_id, obj);
                        } else {
                            contact.address = address ?? "";
                        }
                        spinner.visible = false;
                        show_contact_without_chat (contact);
                        return;
                    }
                }

                var chat = yield rpc.get_full_chat_by_id_for (
                    account_id, chat_id);
                if (dialog_closed || rpc.account_id != account_id) return;
                if (chat == null) throw new IOError.NOT_FOUND (_("Chat is no longer available"));
                if (timer_revision == 0) current_timer = json_int (chat, "ephemeralTimer");

                spinner.visible = false;

                string name = json_str (chat, "name") ?? _("Chat");
                string chat_type = json_str (chat, "chatType") ?? "";
                string? profile_image = json_str (chat, "profileImage");
                bool encrypted = json_bool (chat, "isEncrypted");
                // Core 2.71 removed unencrypted chats and the isEncrypted flag.
                bool supports_encryption = encrypted || !chat.has_member ("isEncrypted");
                bool is_dm_chat = chat_type == "Single"
                    && !json_bool (chat, "isSelfTalk")
                    && !json_bool (chat, "isDeviceChat");

                is_channel = chat_type == "Broadcast" || chat_type == "OutBroadcast"
                    || chat_type == "InBroadcast";
                is_group = chat_type == "Group" || is_channel;
                bool direct_add = rpc.can_add_members_directly (is_channel);
                can_edit_members = ChatActions.can_edit_members (
                    chat_type, supports_encryption, json_bool (chat, "canSend"));
                is_unpromoted = json_bool (chat, "isUnpromoted");
                chat_name = name;
                dm_contact = null;

                int dm_contact_id = 0;
                if (is_dm_chat && chat.has_member ("contactIds")) {
                    var ids = chat.get_array_member ("contactIds");
                    if (ids.get_length () > 0)
                        dm_contact_id = (int) ids.get_int_element (0);
                }

                append_avatar (name, profile_image);

                if (can_edit_members) {
                    var change_avatar_btn = flat_button (_("Change Avatar"));
                    change_avatar_btn.clicked.connect (() => pick_avatar.begin ());
                    change_avatar_btn.halign = Gtk.Align.CENTER;
                    content.append (change_avatar_btn);
                }

                var name_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                name_box.halign = Gtk.Align.CENTER;

                var name_lbl = new Gtk.Label (name);
                name_lbl.add_css_class ("title-1");
                name_lbl.ellipsize = Pango.EllipsizeMode.END;
                name_lbl.max_width_chars = 24;
                name_box.append (name_lbl);

                if (is_dm_chat && dm_contact_id > 1) {
                    var edit_contact_btn = flat_icon_button (
                        "document-edit-symbolic", _("Edit contact name"));
                    edit_contact_btn.clicked.connect (() =>
                        show_edit_contact_name_dialog.begin (dm_contact_id, name_lbl));
                    name_box.append (edit_contact_btn);
                } else if (can_edit_members) {
                    var edit_group_btn = flat_icon_button (
                        "document-edit-symbolic", is_channel ? _("Edit channel name") : _("Edit group name"));
                    edit_group_btn.clicked.connect (() =>
                        show_edit_group_name_dialog.begin (name_lbl));
                    name_box.append (edit_group_btn);
                }

                content.append (name_box);

                string type_str = chat_type == "Broadcast" || chat_type == "OutBroadcast"
                        || chat_type == "InBroadcast" ? _("Channel")
                    : chat_type == "Group" ? _("Group")
                    : chat_type == "Mailinglist" ? _("Mailing List")
                    : json_bool (chat, "isSelfTalk") ? _("Saved Messages")
                    : json_bool (chat, "isDeviceChat") ? _("Device Messages")
                    : chat_type == "Single" ? _("Direct Chat") : _("Chat");
                if (encrypted) type_str += _(" · End-to-end encrypted");
                var type_lbl = new Gtk.Label (type_str);
                type_lbl.add_css_class ("dim-label");
                type_lbl.halign = Gtk.Align.CENTER;
                content.append (type_lbl);
                if (is_group) append_description (chat);
                if (is_dm_chat && dm_contact_id > 0) {
                    var contact_list = boxed_list ();
                    if (supports_encryption) {
                        add_action_row (contact_list, _("Compare Message Keys"),
                            _("Compare emojis or full fingerprints with this contact"),
                            "object-select-symbolic", () => {
                                MessageKeyComparison.show.begin (this, rpc, account_id, dm_contact_id);
                            });
                    }
                    add_action_row (contact_list, _("Share Contact"),
                        _("View, share or save this contact as a vCard"),
                        "avatar-default-symbolic", () => {
                        VcardDialog.show_contact.begin (app_window, rpc, account_id, dm_contact_id);
                    });
                    content.append (contact_list);
                }

                if (can_edit_members) {
                    var invite_list = boxed_list ();
                    add_action_row (invite_list, _("Invite Link"),
                        _("Share a link or QR code for others to join"),
                        "mail-forward-symbolic", () => {
                        var dialog = new InviteCodeDialog (rpc, account_id, chat_id);
                        dialog.present (this);
                    });
                    content.append (invite_list);
                }

                timer_row = new Adw.ActionRow ();
                timer_row.title = _("Disappearing messages");
                timer_row.subtitle = _("Applies to new messages for everyone in this chat");
                timer_combo = new Gtk.DropDown (null, null);
                timer_combo.valign = Gtk.Align.CENTER;
                timer_row.add_suffix (timer_combo);
                timer_row.activatable_widget = timer_combo;
                can_set_timer = supports_encryption && json_bool (chat, "canSend")
                    && chat_type != "Mailinglist" && chat_type != "InBroadcast";
                refresh_timer ();
                timer_combo.notify["selected"].connect (() => {
                    uint idx = timer_combo.selected;
                    if (!updating_timer && !saving_timer && can_set_timer
                            && idx < TIMER_VALUES.length && TIMER_VALUES[idx] != current_timer)
                        save_timer.begin (TIMER_VALUES[idx]);
                });

                /* Mute selector. Core only reports the boolean isMuted, not
                   the remaining time, so a timed mute shows as "Forever"
                   here; picking any entry always applies that duration. */
                bool is_muted = json_bool (chat, "isMuted");
                string[] mute_labels = new string[MUTE_DURATION_LABELS.length + 1];
                mute_labels[0] = _("Off");
                for (int i = 0; i < MUTE_DURATION_LABELS.length; i++) {
                    mute_labels[i + 1] = _(MUTE_DURATION_LABELS[i]);
                }
                var mute_row = dropdown_row (_("Mute notifications"), mute_labels,
                    is_muted ? mute_labels.length - 1 : 0, (idx) => {
                    if (idx < mute_labels.length) {
                        int secs = idx == 0
                            ? 0 : MUTE_DURATION_SECONDS[(int) idx - 1];
                        set_mute.begin (secs);
                    }
                });

                var ephem_list = boxed_list ();
                add_action_row (ephem_list, _("Open Chat"), _("Open this conversation"),
                    "mail-message-new-symbolic", () => open_chat (chat_id));
                add_action_row (ephem_list,
                    _("Gallery"),
                    _("Browse apps and media shared in this chat"),
                    "view-grid-symbolic", () => {
                    var dialog = new GalleryDialog (
                        app_window, rpc, chat_id, chat_name);
                    dialog.presenter_dialog = this;
                    dialog.present (this);
                });
                add_action_row (ephem_list, _("Export Conversation…"),
                    _("Save messages and attachments to files"), "document-save-symbolic", () => {
                    var dialog = new ConversationExportDialog (app_window, rpc, account_id, chat_id);
                    dialog.present (this);
                });
                ephem_list.append (mute_row);
                ephem_list.append (timer_row);
                content.append (ephem_list);

                content.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

                if (chat.has_member ("contactIds")) {
                    var ids = chat.get_array_member ("contactIds");

                    var header_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);

                    var members_lbl = new Gtk.Label (
                        is_group ? _("Members (%u)").printf (ids.get_length ()) : _("Contact"));
                    members_lbl.add_css_class ("heading");
                    members_lbl.halign = Gtk.Align.START;
                    members_lbl.hexpand = true;
                    header_box.append (members_lbl);

                    if (can_edit_members && direct_add) {
                        var add_member_btn = flat_icon_button (
                            "list-add-symbolic", _("Add member"));
                        add_member_btn.clicked.connect (() =>
                            add_member_dialog.begin ());
                        header_box.append (add_member_btn);
                    }

                    content.append (header_box);

                    members_list = boxed_list ();

                    for (uint i = 0; i < ids.get_length (); i++) {
                        int cid = (int) ids.get_int_element (i);
                        var contact_obj = yield rpc.get_contact_for (account_id, cid);
                        if (dialog_closed || rpc.account_id != account_id) return;
                        var contact = contact_obj != null
                            ? RpcParsers.parse_contact (cid, contact_obj)
                            : null;
                        if (contact == null) continue;
                        if (is_dm_chat && contact.id > 1 && dm_contact == null)
                            dm_contact = contact;

                        var row = build_contact_row (contact);
                        members_list.append (row);
                    }

                    content.append (members_list);
                }

                content.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

                var actions_list = boxed_list ();

                if (is_group && chat_type != "InBroadcast" && direct_add) {
                    add_action_row (actions_list,
                        is_channel ? _("New Channel with Same Members")
                                   : _("New Group with Same Members"),
                        _("Start a new one without picking members again"),
                        "system-users-symbolic",
                        () => show_duplicate_group_dialog.begin ());
                }

                if (dm_contact != null) {
                    actions_list.append (build_contact_block_row (dm_contact));
                } else if (chat_type == "Mailinglist" || chat_type == "InBroadcast") {
                    add_action_row (actions_list, _("Block Chat…"),
                        _("Hide this chat and new messages; keep the history"),
                        "action-unavailable-symbolic", () => confirm_block_chat.begin ());
                }
                if (actions_list.get_first_child () != null) content.append (actions_list);

                var deletion_list = boxed_list ();

                add_action_row (deletion_list, _("Clear Chat…"),
                    _("Delete messages for this profile and keep the chat"),
                    "edit-clear-symbolic",
                    () => confirm_clear_history.begin (false));

                if (MessageDeletion.can_delete_in_chat (chat)) {
                    add_action_row (deletion_list,
                        _("Delete Sent Messages for Everyone…"),
                        _("Ask other participants to delete messages sent by this profile"),
                        "edit-delete-symbolic",
                        () => confirm_clear_history.begin (true));
                }

                if (can_leave_chat (chat)) {
                    add_action_row (deletion_list,
                        is_channel ? _("Leave Channel…") : _("Leave Group…"),
                        _("Stop receiving messages, with the option to keep the history"),
                        "system-log-out-symbolic",
                        () => confirm_leave_group.begin ());
                }

                add_action_row (deletion_list, _("Delete Chat…"),
                    _("Delete the chat and its messages for this profile"), "user-trash-symbolic",
                    () => confirm_delete_chat.begin ());

                content.append (deletion_list);

            } catch (Error e) {
                if (dialog_closed) return;
                spinner.visible = false;
                var err = new Gtk.Label (_("Failed to load: ") + e.message);
                err.add_css_class ("dim-label");
                err.wrap = true;
                content.append (err);
            }
        }

        private void append_avatar (string name, string? profile_image) {
            var avatar = new Adw.Avatar (80, name, true);
            avatar.custom_image = load_avatar (profile_image);
            avatar.halign = Gtk.Align.CENTER;
            if (profile_image == null || profile_image.length == 0) {
                content.append (avatar);
                return;
            }

            var button = new Gtk.Button ();
            button.child = avatar;
            button.add_css_class ("flat");
            button.add_css_class ("circular");
            button.halign = Gtk.Align.CENTER;
            button.tooltip_text = _("View image");
            button.clicked.connect (() => viewer.show_list ({ profile_image }, 0));
            content.append (button);
        }

        private void show_contact_without_chat (Contact contact) {
            string name = contact_label (contact);
            append_avatar (name, contact.profile_image);

            var title = new Gtk.Label (name);
            title.add_css_class ("title-1");
            title.wrap = true;
            title.justify = Gtk.Justification.CENTER;
            content.append (title);

            if (contact.address != "" && contact.address != name) {
                var address = new Gtk.Label (contact.address);
                address.add_css_class ("dim-label");
                address.wrap = true;
                address.selectable = true;
                address.justify = Gtk.Justification.CENTER;
                content.append (address);
            }
            if (contact.status != null && contact.status != "") {
                var status = new Gtk.Label (contact.status);
                status.wrap = true;
                status.justify = Gtk.Justification.CENTER;
                content.append (status);
            }

            var actions = boxed_list ();
            var start = action_row (_("Start Chat"), _("Open a direct conversation"),
                "mail-message-new-symbolic");
            weak Adw.ActionRow start_row = start;
            start.activated.connect (() => start_chat.begin (contact, start_row));
            actions.append (start);
            content.append (actions);
        }

        private async void start_chat (Contact contact, Adw.ActionRow row) {
            if (dialog_closed || rpc.account_id != account_id || !row.sensitive) return;
            row.sensitive = false;
            try {
                int contact_id = contact.id;
                if (contact_id <= 0) {
                    contact_id = yield rpc.get_or_create_contact_for (account_id, contact.address);
                    if (dialog_closed || rpc.account_id != account_id) return;
                }
                int direct_chat_id = yield rpc.get_or_create_chat_by_contact_for (account_id, contact_id);
                if (dialog_closed || rpc.account_id != account_id) return;
                if (direct_chat_id <= 0) throw new IOError.FAILED (_("Could not create chat"));
                open_chat (direct_chat_id);
            } catch (Error e) {
                if (!dialog_closed && rpc.account_id == account_id)
                    show_error (this, _("Could not open chat: ") + e.message);
            } finally {
                row.sensitive = true;
            }
        }

        private void open_chat (int target_chat_id) {
            if (rpc.account_id != account_id) return;
            var dialogs = app_window.get_dialogs ();
            for (uint i = dialogs.get_n_items (); i > 0; i--) {
                var details = dialogs.get_item (i - 1) as ChatInfoDialog;
                if (details != null) details.close ();
            }
            app_window.open_chat_from_details.begin (account_id, target_chat_id);
        }

        private async void set_mute (int seconds) {
            try {
                yield rpc.set_chat_mute_duration (chat_id, seconds);
                chat_changed ();
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        private Adw.ActionRow build_contact_row (Contact contact) {
            var row = contact_row (contact, is_group && contact.id > 0, false);

            if (is_group) {
                row.tooltip_text = _("View contact details");
                row.activated.connect (() => app_window.show_contact_profile (account_id, contact.id));

                var context_menu = new ContextMenuGestures (row, app_window.settings);
                context_menu.requested.connect ((x, y, long_press) => {
                    row.grab_focus ();
                    show_contact_menu (contact, row, x, y);
                    return true;
                });

                var menu_keys = new Gtk.EventControllerKey ();
                menu_keys.key_pressed.connect ((keyval, keycode, state) => {
                    bool shift_f10 = keyval == Gdk.Key.F10 &&
                        (state & Gdk.ModifierType.SHIFT_MASK) != 0;
                    if (keyval != Gdk.Key.Menu && !shift_f10) return false;
                    show_contact_menu (contact, row,
                        row.get_width () / 2, row.get_height () / 2);
                    return true;
                });
                row.add_controller (menu_keys);
            }

            if (contact.address.length > 0) {
                string addr = contact.address;
                var copy_btn = flat_icon_button (
                    "edit-copy-symbolic", _("Copy email address"));
                copy_btn.clicked.connect (() =>
                    this.get_clipboard ().set_text (addr));
                row.add_suffix (copy_btn);
            }

            if (can_edit_members && contact.id > 1) {
                var remove_btn = flat_icon_button (
                    "user-trash-symbolic",
                    is_channel ? _("Remove from channel…") : _("Remove from group…"), true);
                remove_btn.clicked.connect (() => confirm_remove_member.begin (contact, row));
                row.add_suffix (remove_btn);
            }

            return row;
        }

        private void show_contact_menu (Contact contact, Adw.ActionRow row,
                                        double x, double y) {
            Gtk.Box box;
            var popover = popover_menu (row, x, y, out box);

            var details_btn = new PopoverButton (popover, _("View Contact Details"));
            details_btn.sensitive = contact.id > 0;
            details_btn.selected.connect (() =>
                app_window.show_contact_profile (account_id, contact.id));
            box.append (details_btn);

            if (contact.address.length > 0) {
                var copy_btn = new PopoverButton (popover, _("Copy Email Address"));
                copy_btn.selected.connect (() =>
                    this.get_clipboard ().set_text (contact.address));
                box.append (copy_btn);
            }

            if (can_edit_members && contact.id > 1) {
                box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                var remove_btn = new PopoverButton (popover,
                    is_channel ? _("Remove from Channel…") : _("Remove from Group…"), true);
                remove_btn.selected.connect (() => confirm_remove_member.begin (contact, row));
                box.append (remove_btn);
            }

            popover.popup ();
        }

        private Adw.ActionRow build_contact_block_row (Contact contact) {
            var row = new Adw.ActionRow ();
            row.add_prefix (new Gtk.Image.from_icon_name ("action-unavailable-symbolic"));
            row.activatable = true;
            update_contact_block_row (row, contact);
            row.activated.connect (() => {
                if (contact.is_blocked) {
                    set_contact_blocked.begin (contact, row, false);
                } else {
                    confirm_block_contact.begin (contact, row);
                }
            });
            return row;
        }

        private void update_contact_block_row (Adw.ActionRow row,
                                                Contact contact) {
            string label = contact_label (contact);
            if (contact.is_blocked) {
                row.title = _("Unblock Contact");
                row.subtitle = _("Allow messages from %s").printf (label);
            } else {
                row.title = _("Block Contact…");
                row.subtitle = _("Block direct messages from %s and keep the history").printf (label);
            }
        }

        private static string contact_label (Contact contact) {
            if (contact.display_name.length > 0) return contact.display_name;
            if (contact.address.length > 0) return contact.address;
            return _("this contact");
        }

        private async void show_edit_contact_name_dialog (int contact_id,
                                                           Gtk.Label name_lbl) {
            string? name = yield prompt_text (this, _("Edit Contact Name"),
                _("Leave empty to use the contact's own name."), _("Save"),
                name_lbl.label, _("Contact name"));
            if (name != null)
                yield save_contact_name (contact_id, name.strip (), name_lbl);
        }

        private async void save_contact_name (int contact_id, string new_name,
                                              Gtk.Label name_lbl) {
            try {
                yield rpc.change_contact_name (contact_id, new_name);

                var contact_obj = yield rpc.get_contact_for (
                    rpc.account_id, contact_id);
                var contact = contact_obj != null
                    ? RpcParsers.parse_contact (contact_id, contact_obj)
                    : null;
                if (contact != null) {
                    dm_contact = contact;
                    chat_name = contact_label (contact);
                    name_lbl.label = chat_name;
                    if (members_list != null && !is_group) {
                        clear_listbox (members_list);
                        members_list.append (build_contact_row (contact));
                    }
                } else if (new_name.length > 0) {
                    chat_name = new_name;
                    name_lbl.label = new_name;
                }

                chat_changed ();
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        private void append_description (Json.Object chat) {
            var title = new Gtk.Label (_("Description"));
            title.add_css_class ("heading");
            title.xalign = 0;
            description_section = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            description_section.append (title);
            description_view = new Gtk.TextView ();
            description_view.editable = false;
            description_view.accepts_tab = false;
            description_view.wrap_mode = Gtk.WrapMode.WORD_CHAR;
            description_view.left_margin = description_view.right_margin = 8;
            description_view.top_margin = description_view.bottom_margin = 8;
            description_view.add_css_class ("message-details-edit-view");
            title.mnemonic_widget = description_view;
            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.height_request = 90;
            scroll.child = description_view;
            description_section.append (scroll);
            description_status = new Gtk.Label ("");
            description_status.wrap = true;
            description_status.xalign = 0;
            description_status.add_css_class ("dim-label");
            description_section.append (description_status);
            description_save = new Gtk.Button.with_label (_("Save Description"));
            description_save.halign = Gtk.Align.END;
            description_save.visible = false;
            description_save.clicked.connect (() => save_description.begin ());
            description_section.append (description_save);
            description_reload = new Gtk.Button.with_label (_("Reload Description"));
            description_reload.visible = false;
            description_reload.clicked.connect (() => refresh_description.begin (null));
            description_section.append (description_reload);
            description_view.buffer.changed.connect (update_description_button);
            content.append (description_section);
            description_handler = app_window.chat_details_changed.connect ((acct, id) => {
                if (acct == account_id && id == chat_id) refresh_description.begin (null);
            });
            refresh_description.begin (chat);
        }

        private static bool may_edit_description (Json.Object? chat) {
            return chat != null && !json_bool (chat, "isContactRequest") &&
                ChatActions.can_edit_members (json_str (chat, "chatType") ?? "",
                    !chat.has_member ("isEncrypted") || json_bool (chat, "isEncrypted"),
                    json_bool (chat, "canSend"));
        }

        private void update_description_button () {
            description_save.sensitive = description_view.editable && !saving_description &&
                saved_description != null && description_view.buffer.text.strip () != saved_description;
        }

        private async void refresh_description (Json.Object? chat) {
            if (dialog_closed || saving_description || rpc.account_id != account_id) return;
            uint revision = ++description_revision;
            description_reload.visible = false;
            try {
                if (chat == null) chat = yield rpc.get_full_chat_by_id_for (account_id, chat_id);
                if (dialog_closed || revision != description_revision || rpc.account_id != account_id) return;
                description_save.visible = may_edit_description (chat);
                description_view.editable = description_save.visible && saved_description != null;
                update_description_button ();
                string current = yield rpc.get_chat_description_for (account_id, chat_id);
                if (dialog_closed || revision != description_revision || rpc.account_id != account_id) return;
                // A metadata notification may arrive while the user is typing.
                bool dirty = saved_description != null && description_view.buffer.text != saved_description;
                if (!dirty) description_view.buffer.text = current;
                saved_description = current;
                description_view.editable = description_save.visible;
                description_section.visible = description_view.editable || dirty || current != "";
                description_status.label = description_view.editable
                    ? _("Saving changes may notify other participants.") : "";
                update_description_button ();
            } catch (IOError.NOT_SUPPORTED e) {
                if (revision == description_revision) description_section.visible = false;
            } catch (Error e) {
                if (dialog_closed || revision != description_revision || rpc.account_id != account_id) return;
                description_status.label = _("Could not load the description.");
                description_reload.visible = true;
            }
        }

        private async void save_description () {
            if (dialog_closed || saving_description || !description_save.sensitive ||
                    rpc.account_id != account_id) return;
            string draft = description_view.buffer.text.strip ();
            saving_description = true;
            description_revision++;
            description_view.editable = false;
            update_description_button ();
            try {
                var chat = yield rpc.get_full_chat_by_id_for (account_id, chat_id);
                if (dialog_closed || rpc.account_id != account_id) return;
                description_save.visible = may_edit_description (chat);
                if (!description_save.visible) {
                    description_status.label = _("This description is read-only.");
                    return;
                }
                yield rpc.set_chat_description_for (account_id, chat_id, draft);
                if (dialog_closed || rpc.account_id != account_id) return;
                saved_description = draft;
                description_view.buffer.text = draft;
                chat_changed ();
            } catch (Error e) {
                if (!dialog_closed && rpc.account_id == account_id)
                    description_status.label = _("Could not save the description. Your changes are still here.");
                return;
            } finally {
                saving_description = false;
                description_view.editable = description_save.visible;
                update_description_button ();
            }
            // Read back Core's normalized value, even if ChatModified arrived during the save.
            refresh_description.begin (null);
        }

        private async void show_edit_group_name_dialog (Gtk.Label name_lbl) {
            string? name = yield prompt_text (this,
                is_channel ? _("Edit Channel Name") : _("Edit Group Name"), null,
                _("Save"), name_lbl.label,
                is_channel ? _("Channel name") : _("Group name"));
            if (name == null) return;
            string new_name = name.strip ();
            /* Groups must keep a name, so ignore an empty entry. */
            if (new_name.length > 0)
                yield save_group_name (new_name, name_lbl);
        }

        private async void save_group_name (string new_name, Gtk.Label name_lbl) {
            try {
                yield rpc.set_chat_name (chat_id, new_name);
                chat_name = new_name;
                name_lbl.label = new_name;
                chat_changed ();
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        private async void confirm_remove_member (Contact contact, Adw.ActionRow row) {
            int account_id = rpc.account_id;
            string body = _("Remove “%s” from “%s”? They keep messages already received.").printf (
                contact_label (contact), chat_name);
            body += is_channel
                ? _(" They will no longer receive new messages sent to this channel.")
                : _(" They will no longer receive new group messages.");
            if (!is_channel && !is_unpromoted) body += _(" Group members will be notified.");
            if (!(yield confirm_action (this,
                is_channel ? _("Remove Subscriber?") : _("Remove Member?"),
                body, "remove",
                is_channel ? _("Remove Subscriber") : _("Remove Member")))) return;
            if (rpc.account_id != account_id) return;
            try {
                yield rpc.remove_contact_from_chat (chat_id, contact.id);
                members_list.remove (row);
                chat_changed ();
            } catch (Error e) {
                row.subtitle = _("Remove failed: ") + e.message;
            }
        }

        private async void add_member_dialog () {
            if (rpc.account_id != account_id) return;
            var picker = new ContactPickerDialog (rpc);
            picker.contact_picked.connect ((contact_id, email) => {
                do_add_member.begin (contact_id, email);
            });
            picker.present (this);
        }

        private async void do_add_member (int contact_id, string email) {
            try {
                if (contact_id <= 0)
                    contact_id = yield rpc.get_or_create_contact_for (account_id, email);
                if (dialog_closed || rpc.account_id != account_id) return;
                yield rpc.add_contact_to_chat (chat_id, contact_id);

                var contact_obj = yield rpc.get_contact_for (account_id, contact_id);
                if (dialog_closed || rpc.account_id != account_id) return;
                var contact = contact_obj != null
                    ? RpcParsers.parse_contact (contact_id, contact_obj)
                    : null;
                if (contact != null && members_list != null) {
                    var row = build_contact_row (contact);
                    members_list.append (row);
                }
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        private async void confirm_block_contact (Contact contact,
                                                  Adw.ActionRow row) {
            int account_id = rpc.account_id;
            if (yield confirm_chat_block (this, contact_label (contact), true)) {
                if (rpc.account_id == account_id)
                    set_contact_blocked.begin (contact, row, true);
            }
        }

        private async void confirm_block_chat () {
            int account_id = rpc.account_id;
            if (!(yield confirm_chat_block (this, chat_name, false))) return;
            if (rpc.account_id != account_id) return;
            try {
                yield rpc.block_chat (chat_id);
                contact_blocked (chat_id);
                this.close ();
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        private async void set_contact_blocked (Contact contact,
                                                Adw.ActionRow row,
                                                bool blocked) {
            try {
                if (blocked) {
                    yield rpc.block_contact (contact.id);
                } else {
                    yield rpc.unblock_contact (contact.id);
                }
                contact.is_blocked = blocked;
                update_contact_block_row (row, contact);
                if (blocked) contact_blocked (chat_id);
                else chat_changed ();
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        private async void confirm_clear_history (bool for_all) {
            int account_id = rpc.account_id;
            try {
                int[] ids = yield chat_message_ids_for_clear (
                    rpc, account_id, chat_id, for_all);
                if (rpc.account_id != account_id) return;
                if (ids.length == 0) {
                    app_window.show_toast (for_all
                        ? _("No sent messages can be deleted for everyone")
                        : _("No messages to clear"));
                    return;
                }
                if (!(yield confirm_chat_clear (this, chat_name, for_all, ids.length))) return;
                if (rpc.account_id != account_id) return;
                if (for_all) yield rpc.delete_messages_for_all (ids);
                else yield rpc.delete_messages (ids);
                chat_changed ();
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        /* Query the member list at activation time rather than reusing the
           snapshot from load_info, so members added or removed while this
           dialog is open are reflected. */
        private async void show_duplicate_group_dialog () {
            if (rpc.account_id != account_id) return;
            var dialog = new NewGroupDialog (rpc, is_channel);
            try {
                var chat = yield rpc.get_full_chat_by_id_for (
                    account_id, chat_id);
                if (chat != null && chat.has_member ("contactIds")) {
                    var ids = chat.get_array_member ("contactIds");
                    for (uint i = 0; i < ids.get_length (); i++) {
                        int cid = (int) ids.get_int_element (i);
                        /* Self is added automatically on creation. */
                        if (cid <= 1) continue;
                        var contact = yield rpc.get_contact_for (account_id, cid);
                        if (contact != null)
                            dialog.add_member (cid, json_str (contact, "address") ?? "");
                    }
                }
            } catch (Error e) {
                show_error (this, e.message);
                return;
            }

            if (dialog_closed || rpc.account_id != account_id) return;
            dialog.group_created.connect ((new_chat_id) => {
                on_duplicate_created.begin (new_chat_id);
            });
            dialog.present (this);
        }

        private async void on_duplicate_created (int new_chat_id) {
            yield app_window.load_chats ();
            app_window.select_chat_by_id (new_chat_id);
            app_window.show_toast (is_channel
                ? _("Channel created") : _("Group created"));
            this.close ();
        }

        private async void confirm_leave_group () {
            var choice = yield confirm_group_leave (this, rpc, chat_id);
            if (choice != LeaveChoice.CANCEL)
                do_leave_group.begin (choice == LeaveChoice.DELETE_HISTORY);
        }

        private async void do_leave_group (bool delete_history) {
            int account_id = rpc.account_id;
            bool left = false;
            try {
                yield rpc.leave_group (chat_id);
                left = true;
                if (delete_history) {
                    yield rpc.delete_chat (chat_id, account_id);
                    chat_deleted (chat_id);
                } else {
                    chat_changed ();
                    app_window.show_toast (_("Chat left; history kept"));
                }
                this.close ();
            } catch (Error e) {
                chat_changed ();
                show_error (this, (left
                    ? _("Chat left, but its history could not be deleted: ")
                    : _("Could not finish leaving; chat history was kept: ")) + e.message);
            }
        }

        private async void confirm_delete_chat () {
            int account_id = rpc.account_id;
            if (yield confirm_chat_deletion (this, chat_name)) {
                if (rpc.account_id == account_id) do_delete_chat_from_dialog.begin ();
            }
        }

        private async void do_delete_chat_from_dialog () {
            try {
                yield rpc.delete_chat (chat_id);
                chat_deleted (chat_id);
                this.close ();
            } catch (Error e) {
                show_error (this, e.message);
            }
        }

        private async void pick_avatar () {
            var file = yield pick_image_file (
                (Gtk.Window) this.get_root (), _("Select Avatar Image"));
            if (file == null || get_root () == null) return;
            try {
                yield rpc.set_chat_profile_image (chat_id, file.path);
            } catch (Error e) {
                show_error (this, e.message);
            }
        }
    }
}
