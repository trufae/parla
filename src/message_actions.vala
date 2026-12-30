namespace Dc {

    public class MessageActions : Object {

        private unowned Window window;
        private unowned RpcClient rpc;
        private unowned GLib.ListStore message_store;
        private unowned PinnedMessagesManager pinned;
        private unowned ComposeBar compose_bar;
        private unowned SettingsManager settings;
        private MentionRoster? reaction_roster = null;
        private int account_id;
        private HashTable<int, bool> retrying = new HashTable<int, bool> (
            direct_hash, direct_equal);
        public string chat_type { get; set; default = ""; }
        public bool is_self_talk { get; set; default = false; }

        public signal void select_requested (int msg_id);

        public MessageActions (Window window, RpcClient rpc,
                               GLib.ListStore message_store,
                               PinnedMessagesManager pinned,
                               ComposeBar compose_bar,
                               SettingsManager settings) {
            this.window = window;
            this.rpc = rpc;
            this.account_id = rpc.account_id;
            this.message_store = message_store;
            this.pinned = pinned;
            this.compose_bar = compose_bar;
            this.settings = settings;
        }

        public void set_reaction_roster (MentionRoster? roster) {
            reaction_roster = roster;
        }

        public void show_context_menu (int msg_id, bool is_outgoing,
                                       double x, double y,
                                       Gtk.Widget parent) {
            Gtk.Box vbox;
            var popover = popover_menu (parent, x, y, out vbox);

            /* Reactions — first so they are most easily reachable */
            append_emoji_rows (vbox, popover, msg_id, parent, x, y);
            var msg = find_message (message_store, msg_id);

            vbox.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            var reply_btn = new PopoverButton (popover, _("Reply"));
            reply_btn.selected.connect (() => start_replying (msg_id));
            vbox.append (reply_btn);

            var forward_btn = new PopoverButton (popover, _("Forward…"));
            forward_btn.selected.connect (() => start_forwarding (msg_id));
            vbox.append (forward_btn);

            if (msg != null) {
                int linked = msg.original_msg_id > 0 ? msg.original_msg_id : msg.saved_message_id;
                if (linked > 0) {
                    var show = new PopoverButton (popover, msg.original_msg_id > 0
                        ? _("Show in Original Chat") : _("Show in Saved Messages"));
                    show.selected.connect (() => window.open_message_by_id.begin (account_id, 0, linked));
                    vbox.append (show);
                } else if (!is_self_talk && msg.can_save) {
                    var save = new PopoverButton (popover, _("Save to Saved Messages"));
                    save.selected.connect (() => { save_messages.begin (msg.chat_id, { msg_id }); });
                    vbox.append (save);
                }
            }

            bool msg_is_pinned = msg != null
                ? msg.is_pinned : pinned.is_pinned (msg_id);
            var pin_btn = new PopoverButton (popover,
                msg_is_pinned ? _("Unpin") : _("Pin"));
            pin_btn.selected.connect (() => pinned.toggle_pin.begin (msg_id));
            vbox.append (pin_btn);

            if (msg != null && msg.can_edit_text) {
                var edit_btn = new PopoverButton (popover, _("Edit"));
                edit_btn.selected.connect (() => start_editing (msg_id));
                vbox.append (edit_btn);
            }

            if (msg != null && msg.can_retry) {
                var retry_btn = new PopoverButton (popover, _("Retry"));
                retry_btn.sensitive = !retrying.contains (msg_id)
                    && !rpc.is_retrying_message_for (account_id, msg_id);
                retry_btn.selected.connect (() => { retry_message.begin (msg_id); });
                vbox.append (retry_btn);
            }

            var select_btn = new PopoverButton (popover, _("Select Messages"),
                false, false, "Space");
            select_btn.selected.connect (() => select_requested (msg_id));
            vbox.append (select_btn);

            var details_btn = new PopoverButton (popover, _("Details..."));
            details_btn.selected.connect (() => show_details (msg_id));
            vbox.append (details_btn);

            /* Save file (for messages with attachments) */
            if (msg != null && msg.has_local_file) {
                string fpath = msg.file_path;
                string? fname = msg.file_name;
                var save_btn = new PopoverButton (popover, _("Save file"));
                save_btn.selected.connect (() =>
                    window.save_attachment.begin (fpath, fname));
                vbox.append (save_btn);
                if (msg.is_vcard ()) {
                    var open_btn = new PopoverButton (popover, _("Open with System App"));
                    open_btn.selected.connect (() =>
                        window.open_attachment_with_system.begin (fpath));
                    vbox.append (open_btn);
                }
            }

            /* Transcribe voice messages with the external whisper tool */
            if (msg != null && msg.is_audio_file () && msg.has_local_file
                && Transcriber.available ()) {
                string apath = msg.file_path;
                var transcribe_btn = new PopoverButton (popover, _("Transcribe"));
                transcribe_btn.selected.connect (() =>
                    Transcriber.shared ().transcribe (apath));
                vbox.append (transcribe_btn);
            }

            if (msg != null && msg.is_image_file () && msg.has_local_file) {
                var sticker_btn = new PopoverButton (popover,
                    msg.is_sticker_file () ? _("Add Sticker…") : _("Save as Sticker…"));
                sticker_btn.selected.connect (() =>
                    StickerManagerDialog.prompt_add_sticker (window, msg));
                vbox.append (sticker_btn);
            }

            vbox.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            var view = parent.get_ancestor (typeof (ConversationView)) as ConversationView;
            int[] photos = {};
            if (view != null && msg != null && msg.is_image_file ())
                photos = view.mosaic_message_ids (msg_id);
            if (photos.length > 1) {
                var one = new PopoverButton (popover, _("Delete This Photo…"), true);
                one.selected.connect (() => view.confirm_delete_messages.begin ({ msg_id }));
                vbox.append (one);
                var all = new PopoverButton (popover,
                    _("Delete All %d Photos…").printf (photos.length), true);
                all.selected.connect (() => view.confirm_delete_messages.begin (photos));
                vbox.append (all);
            } else {
                var delete_btn = new PopoverButton (popover, _("Delete…"), true);
                delete_btn.selected.connect (() => confirm_delete_message.begin (msg_id));
                vbox.append (delete_btn);
            }

            preserve_scroll_until_closed (popover);
            popover.popup ();
        }

        private async void confirm_delete_message (int msg_id) {
            var choice = yield confirm_message_deletion (window, rpc, { msg_id });
            if (choice == DeleteChoice.FOR_ME)
                delete_message.begin (msg_id, false);
            else if (choice == DeleteChoice.FOR_EVERYONE)
                delete_message.begin (msg_id, true);
        }

        /** Two rows of quick reaction emoji, plus "…" opening the full
            chooser when available. Shared by the context menu and the
            Workspace hover-action popover. */
        private void append_emoji_rows (Gtk.Box vbox, Gtk.Popover popover,
                                        int msg_id, Gtk.Widget parent,
                                        double x, double y) {
            string[] emojis = ChatActions.reaction_choices (chat_type);
            if (!ChatActions.is_channel (chat_type) && gtk_emoji_chooser_available ()) {
                emojis += "…";
            }
            var msg = find_message (message_store, msg_id);
            var emoji_row1 = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2);
            var emoji_row2 = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2);
            for (int i = 0; i < emojis.length; i++) {
                string emoji = emojis[i];
                var btn = new PopoverButton (popover, emoji);
                bool is_more = (emoji == "…");
                if (is_more) {
                    btn.tooltip_text = _("More emojis…");
                    btn.selected.connect (() => {
                        show_emoji_picker (msg_id, parent, x, y);
                    });
                } else {
                    bool selected = has_my_reaction (msg, emoji);
                    if (selected) btn.add_css_class ("suggested-action");
                    btn.tooltip_text = selected ? _("Remove reaction") : _("React");
                    btn.selected.connect (() => {
                        send_reaction.begin (msg_id, emoji);
                    });
                }
                if (i < 4) emoji_row1.append (btn);
                else emoji_row2.append (btn);
            }
            vbox.append (emoji_row1);
            vbox.append (emoji_row2);
            if (msg != null && msg.my_reactions != null && msg.my_reactions.length > 0) {
                var remove = new PopoverButton (popover, _("Remove reaction"));
                remove.selected.connect (() => { send_reaction.begin (msg_id, ""); });
                vbox.append (remove);
            }
        }

        /** Standalone quick-reaction popover pointing at (x, y) in parent. */
        public void show_reaction_menu (int msg_id, Gtk.Widget parent,
                                        double x, double y) {
            Gtk.Box vbox;
            var popover = popover_menu (parent, x, y, out vbox);
            append_emoji_rows (vbox, popover, msg_id, parent, x, y);

            preserve_scroll_until_closed (popover);
            popover.popup ();
        }

        private void preserve_scroll_until_closed (Gtk.Popover popover) {
            var view = window.current_view ();
            popover.closed.connect (() => {
                if (view != null) view.preserve_scroll_on_focus_change ();
            });
        }

        private bool has_my_reaction (Message? msg, string emoji) {
            if (msg == null || msg.my_reactions == null) return false;
            foreach (string me in msg.my_reactions.split (",")) {
                if (me == emoji) return true;
            }
            return false;
        }

        public async void send_reaction (int msg_id, string emoji) {
            var client = rpc;
            var owner = window;
            var store = message_store;
            if (client.account_id != account_id) return;
            var current = find_message (store, msg_id);
            if (current == null) return;
            string[] emojis = {};
            if (emoji.length > 0 && !has_my_reaction (current, emoji)) emojis += emoji;
            try {
                yield client.send_reaction_for (account_id, msg_id, emojis);
            } catch (Error e) {
                owner.show_toast (Markup.escape_text (_("Reaction failed: ") + e.message));
                return;
            }
            try {
                // A reaction update must not depend on reloading unrelated
                // message content or sender metadata. Refresh the originating
                // store even if another chat became visible during the RPC.
                var reactions = yield client.get_message_reactions_for (account_id, msg_id);
                if (client.account_id != account_id) return;
                current = find_message (store, msg_id);
                if (current == null) return;
                var updated = current.dup ();
                RpcParsers.parse_reactions (reactions, updated);
                var view = owner.current_view ();
                if (view != null && view.chat_id == updated.chat_id) {
                    view.replace_message (msg_id, updated);
                } else {
                    int idx = find_message_index (store, msg_id);
                    if (idx >= 0) store.splice (idx, 1, new Object[] { updated });
                }
            } catch (Error e) {
                owner.show_toast (Markup.escape_text (_("Could not refresh reactions: ") + e.message));
            }
        }

        private void show_emoji_picker (int msg_id, Gtk.Widget parent,
                                         double x, double y) {
            var chooser = create_emoji_chooser ();
            if (chooser == null) {
                window.show_toast (_("Emoji picker unavailable"));
                return;
            }
            chooser.emoji_picked.connect ((emoji) => {
                send_reaction.begin (msg_id, emoji);
            });
            chooser.set_parent (parent);
            chooser.set_pointing_to ({ (int) x, (int) y, 1, 1 });

            preserve_scroll_until_closed (chooser);
            unparent_on_close (chooser);
            chooser.popup ();
        }

        public async void delete_message (int msg_id, bool for_all) {
            try {
                if (for_all) {
                    yield rpc.delete_messages_for_all (new int[] { msg_id });
                } else {
                    yield rpc.delete_messages (new int[] { msg_id });
                }
                int idx = find_message_index (message_store, msg_id);
                if (idx >= 0) message_store.remove (idx);
            } catch (Error e) {
                window.show_toast (_("Delete failed: ") + e.message);
            }
        }

        public void start_editing (int msg_id) {
            var m = find_message (message_store, msg_id);
            if (m != null) start_editing_message (m);
        }

        public void start_editing_last () {
            var m = find_last_editable_text_message (message_store);
            if (m != null) start_editing_message (m);
        }

        private void start_editing_message (Message m) {
            compose_bar.begin_edit (m.id, m.text ?? "");
        }

        public void start_replying (int msg_id) {
            var m = find_message (message_store, msg_id);
            if (m == null) return;
            string sender = m.is_outgoing ? _("You") : (m.sender_name ?? "");
            string preview = m.text ?? _("(attachment)");
            compose_bar.begin_reply (msg_id, sender, preview);
        }

        public async bool save_messages (int chat_id, owned int[] ids) {
            var owner = window;
            var client = rpc;
            if (is_self_talk || ids.length == 0 || !context_active (client, owner)) return false;
            try {
                int count = yield client.save_messages_for (account_id, chat_id, (owned) ids);
                if (!context_active (client, owner)) return false;
                owner.request_chat_messages_reload (chat_id);
                owner.request_reload_chats ();
                owner.show_toast (count > 0 ? ngettext ("Saved %d message", "Saved %d messages", count)
                    .printf (count) : _("No new messages to save"));
                return true;
            } catch (Error e) {
                if (context_active (client, owner))
                    owner.show_toast (Markup.escape_text (_("Could not save messages: ") + e.message));
                return false;
            }
        }

        public void start_forwarding (int msg_id) {
            start_forwarding_many (new int[] { msg_id });
        }

        public void start_forwarding_many (int[] msg_ids) {
            forward_with_picker (window, rpc, msg_ids);
        }

        /** Ask for a destination chat or contact and forward msg_ids there.
            Shared by the message context menu and the gallery dialog. */
        public static ContactPickerDialog? forward_with_picker (
                Window window, RpcClient rpc, int[] msg_ids) {
            if (msg_ids.length == 0) return null;
            int[] forward_ids = msg_ids.copy ();
            /* The message being forwarded lives in the currently-selected
               account; capture it so we know the source when the destination
               is a different account. */
            int src_acct = rpc.account_id;
            var picker = new ContactPickerDialog (rpc, window.chat_store,
                                                  _("Forward To"), true);
            picker.chat_picked.connect ((chat_id) => {
                forward_to_chat.begin (window, rpc, forward_ids.copy (),
                                       src_acct, picker.selected_account_id,
                                       chat_id);
            });
            picker.contact_picked.connect ((contact_id, email) => {
                forward_to_contact.begin (window, rpc, forward_ids.copy (),
                                          src_acct, picker.selected_account_id,
                                          contact_id, email);
            });
            picker.present (window);
            return picker;
        }

        public static async void forward_to_chat (Window window, RpcClient rpc,
                                                    owned int[] msg_ids,
                                                    int src_acct, int dest_acct,
                                                    int chat_id) {
            try {
                if (dest_acct == src_acct) {
                    /* Same account: use core's native forward so messages keep
                       their "Forwarded" flag. */
                    yield rpc.forward_messages_for (src_acct, msg_ids, chat_id);
                } else {
                    /* Cross-account: core can't forward across accounts, so
                       copy each message's text + attachment and re-send it into
                       the destination account. */
                    yield copy_messages_to_account (rpc, msg_ids, src_acct,
                                                    dest_acct, chat_id);
                }
                /* Only the active account's views are on screen. */
                if (dest_acct == rpc.account_id) {
                    window.request_reload_chats ();
                    window.request_chat_messages_reload (chat_id);
                }
                window.show_toast (msg_ids.length == 1
                    ? _("Message forwarded") : _("Messages forwarded"));
            } catch (Error e) {
                window.show_toast (_("Forward failed: ") + e.message);
            }
        }

        /* Re-send msg_ids (read from src_acct) into chat_id of dest_acct by
           copying text and any attachment file. */
        private static async void copy_messages_to_account (RpcClient rpc,
                                                            int[] msg_ids,
                                                            int src_acct,
                                                            int dest_acct,
                                                            int chat_id) throws Error {
            foreach (int msg_id in msg_ids) {
                var m = yield rpc.fetch_message_for (src_acct, msg_id);
                if (m == null) continue;

                bool has_file = m.has_local_file;
                /* Skip empty info/system messages with nothing to carry over. */
                if (!m.has_text && !has_file) continue;

                yield rpc.send_message_copy_for (dest_acct, chat_id, m, has_file);
            }
        }

        private static async void forward_to_contact (Window window,
                                                       RpcClient rpc,
                                                       owned int[] msg_ids,
                                                       int src_acct,
                                                       int dest_acct,
                                                       int contact_id,
                                                       string email) {
            int chat_id;
            try {
                int cid = contact_id;
                if (cid <= 0) {
                    cid = yield rpc.get_or_create_contact_for (dest_acct, email);
                }
                chat_id = yield rpc.get_or_create_chat_by_contact_for (dest_acct,
                                                                       cid);
            } catch (Error e) {
                window.show_toast (_("Forward failed: ") + e.message);
                return;
            }
            yield forward_to_chat (window, rpc, (owned) msg_ids, src_acct,
                                   dest_acct, chat_id);
        }

        public async void edit_message (int msg_id, string new_text) {
            try {
                yield rpc.send_edit_request (msg_id, new_text);
                yield update_row (msg_id);
            } catch (Error e) {
                window.show_toast (_("Edit failed: ") + e.message);
            }
        }

        public async Message? retry_message (int msg_id) {
            if (!context_active (rpc, window) || retrying.contains (msg_id)
                    || rpc.is_retrying_message_for (account_id, msg_id)) return null;
            // Keep dependencies alive if the originating view closes mid-RPC.
            var client = rpc;
            var owner = window;
            var store = message_store;
            retrying.insert (msg_id, true);
            try {
                string? failure = null;
                try {
                    yield client.retry_failed_message_for (account_id, msg_id);
                } catch (Error e) {
                    failure = e.message;
                }

                if (!context_active (client, owner)) return null;
                // Core can change state even when resending reports an error.
                Message? updated = null;
                try {
                    updated = yield client.fetch_message_for (account_id, msg_id);
                } catch (Error e) {
                    if (failure == null) failure = _("Could not refresh message: ") + e.message;
                }
                if (!context_active (client, owner)) return null;
                if (updated != null) {
                    var view = owner.current_view ();
                    if (view != null && view.chat_id == updated.chat_id) {
                        view.replace_message (msg_id, updated);
                    } else {
                        int idx = find_message_index (store, msg_id);
                        if (idx >= 0) store.splice (idx, 1, new Object[] { updated });
                    }
                }
                owner.request_reload_chats ();
                if (failure != null)
                    owner.show_toast (Markup.escape_text (_("Could not retry message: ") + failure));
                return updated;
            } finally {
                retrying.remove (msg_id);
            }
        }

        private bool context_active (RpcClient client, Window owner) {
            var app = owner.application as Dc.Application;
            return app != null && app.rpc == client && client.account_id == account_id;
        }

        public async void update_row (int msg_id) {
            try {
                var msg = yield rpc.fetch_message (msg_id);
                if (msg == null) return;
                var view = window.current_view ();
                if (view != null) {
                    view.replace_message (msg_id, msg);
                } else {
                    int idx = find_message_index (message_store, msg_id);
                    if (idx >= 0) {
                        Object[] replacements = { msg };
                        message_store.splice (idx, 1, replacements);
                    }
                }
            } catch (Error e) {
                /* Reaction will appear on next message reload */
            }
        }

        public void activate_message (int msg_id, bool is_outgoing,
                                      double x, double y,
                                      Gtk.Widget parent) {
            switch (settings.double_click_action) {
            case 0: /* Reply */
                start_replying (msg_id);
                compose_bar.grab_entry_focus ();
                break;
            case 1: /* React with heart */
                send_reaction.begin (msg_id, "\xe2\x9d\xa4\xef\xb8\x8f");
                break;
            case 2: /* React with thumbsup */
                send_reaction.begin (msg_id, "\xf0\x9f\x91\x8d");
                break;
            case 3: /* Open user profile */
                open_sender_profile (msg_id);
                break;
            case 4: /* Nothing */
                break;
            case 5: /* Open context menu */
                Idle.add (() => {
                    show_context_menu (msg_id, is_outgoing, x, y, parent);
                    return Source.REMOVE;
                });
                return;
            }
        }

        public void show_details (int msg_id) {
            var m = find_message (message_store, msg_id);
            if (m == null) return;
            var dialog = new MessageDetailsDialog (
                window, rpc, this, m, reaction_roster);
            dialog.present (window);
        }

        public void open_sender_profile (int msg_id) {
            var m = find_message (message_store, msg_id);
            if (m == null) return;
            window.show_contact_profile (account_id,
                m.is_outgoing ? 1 : m.sender_contact_id, m.sender_address);
        }
    }
}
