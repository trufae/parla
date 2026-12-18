namespace Dc {

    /* Keep a visible chat in place across sidebar reconciliation. Restoring
       after row allocation accounts for removals, sorting and height changes
       without a timeout that could overwrite a later scroll gesture. */
    internal class ChatListLayout : Gtk.Widget {
        private Gtk.ListBox list;
        private Gtk.ListBoxRow? scroll_anchor;
        private double anchor_y;
        private double scroll_value;
        private Gtk.Adjustment? scroll_adjustment;
        private ulong scroll_changed;

        public ChatListLayout (Gtk.ListBox list) {
            this.list = list;
            list.set_parent (this);
        }

        public override Gtk.SizeRequestMode get_request_mode () {
            return list.get_request_mode ();
        }

        public override void measure (Gtk.Orientation orientation, int for_size,
                out int minimum, out int natural, out int minimum_baseline, out int natural_baseline) {
            list.measure (orientation, for_size, out minimum, out natural,
                out minimum_baseline, out natural_baseline);
        }

        public override void dispose () {
            cancel_scroll_restore ();
            if (list != null && list.get_parent () == this) list.unparent ();
            base.dispose ();
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
            snapshot_child (list, snapshot);
        }

        public void preserve_position (HashTable<int, int> next_order) {
            cancel_scroll_restore ();
            var viewport = get_ancestor (typeof (Gtk.Viewport)) as Gtk.Viewport;
            if (viewport == null || !get_mapped ()) return;
            var adj = viewport.vadjustment;
            if (adj.value <= 0) return;

            int best_move = int.MAX;
            double best_distance = double.MAX;
            for (var c = list.get_first_child (); c != null; c = c.get_next_sibling ()) {
                var row = c as Gtk.ListBoxRow;
                var chat = row != null ? row.child as ChatRow : null;
                if (chat == null || !row.get_child_visible () || !next_order.contains (chat.chat_id)) continue;
                Graphene.Rect bounds;
                if (!row.compute_bounds (list, out bounds)) continue;
                double distance = double.max (0, double.max (
                    adj.value - bounds.origin.y - bounds.size.height,
                    bounds.origin.y - adj.value - adj.page_size));
                int movement = (next_order.lookup (chat.chat_id) - row.get_index ()).abs ();
                /* Prefer visible survivors that stayed with their neighbours
                   over a chat just pinned or bumped to the top. If the whole
                   viewport was removed, use the nearest surviving row. */
                if (distance > best_distance || (distance == best_distance && movement >= best_move)) continue;
                scroll_anchor = row;
                anchor_y = bounds.origin.y;
                best_distance = distance;
                best_move = movement;
            }
            if (scroll_anchor == null) return;
            scroll_value = adj.value;
            scroll_adjustment = adj;
            double upper = adj.upper;
            double page = adj.page_size;
            scroll_changed = adj.value_changed.connect (() => {
                // Honour input before layout; ignore GTK clamping a shorter list.
                if (adj.upper == upper && adj.page_size == page) scroll_value = adj.value;
            });
        }

        public override void size_allocate (int width, int height, int baseline) {
            list.allocate (width, height, baseline, null);
            if (scroll_adjustment == null) return;
            var adj = scroll_adjustment;
            double value = scroll_value;
            Graphene.Rect bounds;
            if (scroll_anchor != null && scroll_anchor.get_parent () == list
                    && scroll_anchor.get_child_visible ()) {
                if (scroll_anchor.compute_bounds (list, out bounds))
                    value += bounds.origin.y - anchor_y;
            }
            cancel_scroll_restore ();
            double before = adj.value;
            adj.value = value.clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
            if (adj.value != before) {
                /* The viewport has already placed us using the old value.
                   Compensate in this frame, then let it allocate normally;
                   queue_allocate during its allocation alone gets swallowed. */
                var transform = new Gsk.Transform ().translate ({ 0, (float) (before - adj.value) });
                list.allocate (width, height, baseline, transform);
                add_tick_callback ((widget, clock) => {
                    widget.queue_allocate ();
                    var viewport = widget.get_ancestor (typeof (Gtk.Viewport));
                    if (viewport != null) viewport.queue_allocate ();
                    return Source.REMOVE;
                });
            }
        }

        private void cancel_scroll_restore () {
            if (scroll_adjustment != null && scroll_changed != 0)
                scroll_adjustment.disconnect (scroll_changed);
            scroll_changed = 0;
            scroll_adjustment = null;
            scroll_anchor = null;
        }

        public override void unroot () {
            cancel_scroll_restore ();
            base.unroot ();
        }

        public void focus_surviving_neighbor (Gtk.ListBoxRow row, HashTable<int, int> next_order) {
            for (int distance = 1; distance < int.MAX; distance++) {
                var after = list.get_row_at_index (row.get_index () + distance);
                var before = list.get_row_at_index (row.get_index () - distance);
                if (after == null && before == null) return;
                foreach (var candidate in new Gtk.ListBoxRow?[] { after, before }) {
                    var chat = candidate != null ? candidate.child as ChatRow : null;
                    if (chat != null && candidate.get_child_visible () && next_order.contains (chat.chat_id)) {
                        candidate.grab_focus ();
                        return;
                    }
                }
            }
        }
    }

    /**
     * A single row in the chat list sidebar.
     * Shows avatar placeholder, chat name, last message preview, time, and unread badge.
     * Can switch between full and compact (avatar-only) presentations.
     */
    public class ChatRow : Gtk.Box {

        public int chat_id { get; private set; }

        private Gtk.Box mid_box;
        private Gtk.Overlay avatar_overlay;
        private Gtk.Widget? compact_unread_marker = null;
        private Gtk.Image? compact_pin_icon = null;
        private bool compact = false;
#if A11Y
        private ChatEntry entry;
#endif
        private FileDropTarget? file_drop_target;

        public signal bool accept_file_drop ();
        public signal void file_dropped (LocalFile file);
        public signal void file_drop_failed (string message);
        public signal bool accept_message_drop (MessageDrag message);
        public signal void message_dropped (MessageDrag message);

        public ChatRow (ChatEntry entry) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 10);
            this.chat_id = entry.id;
#if A11Y
            this.entry = entry;
#endif
            bool is_request = entry.is_contact_request;
            bool has_unread = entry.unread_count > 0 && !is_request;
            bool is_muted = entry.is_muted;
            bool is_pinned = entry.is_pinned;
            bool has_mention = entry.has_mention;
            add_css_class ("chat-row");
            if (has_mention) add_css_class ("chat-row-mention");
            set_margins (8, 4);

            /* Avatar circle wrapped in an overlay so we can stick compact-mode
               badge/pin markers on top of it. */
            var avatar = presence_avatar (40, entry.name, entry.avatar_path,
                entry.was_seen_recently, null, "list-presence-avatar-ring");

            avatar_overlay = new Gtk.Overlay ();
            avatar_overlay.child = avatar;
            avatar_overlay.valign = Gtk.Align.CENTER;
            avatar_overlay.halign = Gtk.Align.CENTER;

            /* Compact unread indicator (badge or count) — shown only in compact */
            if (is_request) {
                compact_unread_marker = add_compact_marker (
                    new Gtk.Label ("!"), "compact-request-marker", Gtk.Align.START);
            } else if (has_unread) {
                int n = entry.unread_count;
                compact_unread_marker = add_compact_marker (
                    new Gtk.Label (n > 99 ? "99+" : n.to_string ()),
                    is_muted ? "compact-unread-badge-muted" : "compact-unread-badge",
                    Gtk.Align.START);
            }

            /* Compact pin indicator — small bottom-right dot */
            if (is_pinned) {
                compact_pin_icon = new Gtk.Image.from_icon_name ("view-pin-symbolic");
                compact_pin_icon.pixel_size = 12;
                add_compact_marker (compact_pin_icon, "compact-pin-marker", Gtk.Align.END);
            }

            append (avatar_overlay);

            /* Middle: name + preview (hidden in compact mode) */
            mid_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            mid_box.hexpand = true;
            mid_box.valign = Gtk.Align.CENTER;

            /* Top row: name + time */
            var top = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);

            if (has_unread) {
                var dot = new Gtk.Label ("●");
                dot.add_css_class (is_muted ? "unread-dot-muted" : "unread-dot");
                top.append (dot);
            }

            if (has_mention) {
                var at = new Gtk.Label ("@");
                at.add_css_class ("mention-marker");
                at.tooltip_text = _("You were mentioned");
                top.append (at);
            }

            var name_label = expanding_label (entry.name);
            name_label.add_css_class ("heading");
            if (has_unread) name_label.add_css_class ("unread-name");
            top.append (name_label);

            if (is_muted) {
                var mute_icon = new Gtk.Image.from_icon_name (
                    "notifications-disabled-symbolic");
                mute_icon.pixel_size = 12;
                mute_icon.add_css_class ("dim-label");
                mute_icon.tooltip_text = _("Notifications muted");
                top.append (mute_icon);
            }

            if (is_pinned) {
                var pin_label = new Gtk.Label ("📌");
                pin_label.add_css_class ("dim-label");
                pin_label.add_css_class ("caption");
                top.append (pin_label);
            }

            var time_label = new Gtk.Label (format_time (entry.timestamp));
            time_label.add_css_class ("dim-label");
            time_label.add_css_class ("caption");
            top.append (time_label);

            mid_box.append (top);

            /* Bottom row: preview + badge */
            var bot = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var preview_label = expanding_label (
                MessageRow.spread_adjacent_emoji (format_preview (entry)));
            if (!has_unread) preview_label.add_css_class ("dim-label");
            preview_label.max_width_chars = 30;
            bot.append (preview_label);

            /* Contact requests get a "Request" label instead of a count badge */
            if (is_request || has_unread) {
                var badge_label = new Gtk.Label (
                    is_request ? _("Request") : entry.unread_count.to_string ());
                badge_label.add_css_class (is_request ? "contact-request-badge"
                    : is_muted ? "unread-badge-muted" : "unread-badge");
                badge_label.halign = Gtk.Align.END;
                badge_label.valign = Gtk.Align.CENTER;
                bot.append (badge_label);
            }

            mid_box.append (bot);
            append (mid_box);

            /* Internal message drops forward immediately; external files
               open an attachment draft. The window validates the chat. */
            file_drop_target = new FileDropTarget (this, "chat-drop-active", true);
            file_drop_target.accept.connect (() => accept_file_drop ());
            file_drop_target.dropped.connect ((file) => file_dropped (file));
            file_drop_target.failed.connect ((message) => file_drop_failed (message));
            file_drop_target.accept_message.connect ((message) => accept_message_drop (message));
            file_drop_target.message_dropped.connect ((message) => message_dropped (message));
        }

        public void set_compact (bool compact) {
#if A11Y
            get_parent ().update_property (Gtk.AccessibleProperty.LABEL,
                accessible_summary (compact), -1);
#endif
            if (this.compact == compact) return;
            this.compact = compact;
            mid_box.visible = !compact;
            avatar_overlay.hexpand = compact;
            if (compact) {
                set_margins (0, 2);
                add_css_class ("chat-row-compact");
            } else {
                set_margins (8, 4);
                remove_css_class ("chat-row-compact");
            }
            if (compact_unread_marker != null) compact_unread_marker.visible = compact;
            if (compact_pin_icon != null) compact_pin_icon.visible = compact;
        }

        /* Start-aligned label that takes the remaining width and ellipsizes. */
        private static Gtk.Label expanding_label (string text) {
            var label = new Gtk.Label (text);
            label.ellipsize = Pango.EllipsizeMode.END;
            label.hexpand = true;
            label.halign = Gtk.Align.START;
            label.xalign = 0;
            return label;
        }

        private void set_margins (int horizontal, int vertical) {
            margin_start = horizontal;
            margin_end = horizontal;
            margin_top = vertical;
            margin_bottom = vertical;
        }

        /* Overlay marker on the avatar, hidden until set_compact shows it. */
        private Gtk.Widget add_compact_marker (Gtk.Widget marker, string css,
                                               Gtk.Align valign) {
            marker.add_css_class (css);
            marker.halign = Gtk.Align.END;
            marker.valign = valign;
            marker.visible = false;
            avatar_overlay.add_overlay (marker);
            return marker;
        }

#if A11Y
        // List items need an explicit name, including in compact mode (#57).
        private string accessible_summary (bool compact) {
            var sb = new StringBuilder (entry.name);
            if (entry.is_contact_request) sb.append (_(", contact request"));
            else if (entry.unread_count > 0)
                sb.append_printf (_(", %d unread"), entry.unread_count);
            if (entry.has_mention) sb.append (_(", mentioned you"));
            if (entry.is_pinned) sb.append (_(", pinned"));
            if (entry.is_muted) sb.append (_(", muted"));
            if (compact) return sb.str;
            string time = format_time (entry.timestamp);
            if (time.length > 0) sb.append (", ").append (time);
            string preview = format_preview (entry);
            if (preview.length > 0) sb.append (": ").append (preview);
            return sb.str;
        }
#endif

        private static string format_preview (ChatEntry entry) {
            string preview = Markdown.single_line_preview (
                entry.last_message ?? "", 0);
            if (entry.summary_prefix != null && entry.summary_prefix.length > 0) {
                if (preview.length > 0) {
                    return "%s: %s".printf (entry.summary_prefix, preview);
                }
                return entry.summary_prefix;
            }
            return preview;
        }

        private static string format_time (int64 timestamp) {
            if (timestamp <= 0) return "";

            var now = new DateTime.now_local ();
            var dt = new DateTime.from_unix_local (timestamp);

            /* Same day: show time, otherwise show date */
            if (now.get_year () == dt.get_year () &&
                now.get_day_of_year () == dt.get_day_of_year ()) {
                return dt.format ("%H:%M");
            }
            /* This week: show day name */
            int diff = (int) (now.to_unix () - dt.to_unix ());
            if (diff < 7 * 86400) {
                return dt.format ("%a");
            }
            /* Older: show date */
            return dt.format ("%d/%m/%y");
        }
    }

    public class ChatContextMenu : Object {

        private unowned Window window;
        private unowned RpcClient rpc;
        private unowned GLib.ListStore chat_store;

        public ChatContextMenu (Window window, RpcClient rpc,
                                GLib.ListStore chat_store) {
            this.window = window;
            this.rpc = rpc;
            this.chat_store = chat_store;
        }

        public void show (int chat_id, double x, double y, Gtk.Widget parent) {
            bool is_pinned = false;
            bool is_archived = false;
            bool is_muted = false;
            bool has_unread = false;
            var entry = find_chat_entry (chat_store, chat_id);
            if (entry != null) {
                is_pinned = entry.is_pinned;
                is_archived = entry.is_archived;
                is_muted = entry.is_muted;
                has_unread = entry.unread_count > 0;
            }

            var popover = new Gtk.Popover ();
            popover.has_arrow = false;
            popover.set_parent (parent);
            popover.set_pointing_to ({ (int) x, (int) y, 1, 1 });

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            box.add_css_class ("menu");

            /* Same visibility matrix as the official client: an archived
               chat only offers Unarchive (pinning would unarchive it). */
            if (!is_archived) {
                append_menu_button (box, popover,
                    is_pinned ? _("Unpin") : _("Pin")).selected.connect (() => {
                        toggle_pin.begin (chat_id, is_pinned);
                    });
            }
            append_menu_button (box, popover,
                is_archived ? _("Unarchive") : _("Archive")).selected.connect (() => {
                    toggle_archive.begin (chat_id, is_archived);
                });
            /* Mute is normally managed from the Details dialog, but for
               archived chats it is the mechanism that keeps them archived
               (core auto-unarchives unmuted chats on new messages), so it
               earns a direct entry here. */
            if (is_archived) {
                append_menu_button (box, popover,
                    is_muted ? _("Unmute") : _("Mute")).selected.connect (() => {
                        set_mute_state.begin (chat_id, !is_muted, null);
                    });
            }
            if (has_unread || rpc.supports_mark_unread) {
                append_menu_button (box, popover,
                    has_unread ? _("Mark as Read") : _("Mark as Unread"))
                    .selected.connect (() => {
                        set_unread_state.begin (chat_id, !has_unread);
                    });
            }
            append_menu_button (box, popover, _("View Media"))
                .selected.connect (() => { show_media (chat_id); });
            append_menu_button (box, popover, _("Chat Details"))
                .selected.connect (() => { show_info (chat_id); });
            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            append_menu_button (box, popover, _("Clear Chat…"), true)
                .selected.connect (() => {
                    confirm_clear_history.begin (chat_id);
                });
            if (entry != null && entry.can_leave_chat) {
                append_menu_button (box, popover,
                    entry.chat_type == "InBroadcast" ? _("Leave Channel…") : _("Leave Group…"), true)
                    .selected.connect (() => { confirm_leave.begin (chat_id); });
            }
            append_menu_button (box, popover, _("Delete Chat…"), true)
                .selected.connect (() => { confirm_delete.begin (chat_id); });

            popover.child = box;
            unparent_on_close (popover);
            popover.popup ();
        }

        private static PopoverButton append_menu_button (
                Gtk.Box box, Gtk.Popover popover, string label,
                bool destructive = false, bool sensitive = true) {
            var btn = new PopoverButton (popover, label, destructive);
            btn.sensitive = sensitive;
            box.append (btn);
            return btn;
        }

        private async void toggle_pin (int chat_id, bool currently_pinned) {
            try {
                string visibility = currently_pinned ? "Normal" : "Pinned";
                yield rpc.set_chat_visibility (chat_id, visibility);
                yield window.load_chats ();
            } catch (Error e) {
                window.show_toast (_("Failed to update pin: ") + e.message);
            }
        }

        private async void toggle_archive (int chat_id, bool currently_archived) {
            var entry = find_chat_entry (chat_store, chat_id);
            bool already_muted = entry != null && entry.is_muted;
            try {
                yield rpc.set_chat_visibility (chat_id,
                    currently_archived ? "Normal" : "Archived");
                if (currently_archived) {
                    window.show_toast (_("Chat unarchived"));
                } else if (already_muted) {
                    window.show_toast (_("Chat archived"));
                } else {
                    /* Unmuted chats pop back on the next message; offer the
                       one-click way to make the archive stick. */
                    var toast = window.show_action_toast (
                        _("Chat archived. New messages will unarchive it."),
                        _("Mute"));
                    toast.button_clicked.connect (() => {
                        set_mute_state.begin (chat_id, true,
                            _("Muted. Chat will stay archived."));
                    });
                }
                yield window.load_chats ();
            } catch (Error e) {
                window.show_toast (_("Failed to update archive: ") + e.message);
            }
        }

        private async void set_mute_state (int chat_id, bool mute,
                                           string? done_message) {
            try {
                yield rpc.set_chat_mute_duration (chat_id, mute ? -1 : 0);
                window.show_toast (done_message ??
                    (mute ? _("Chat muted") : _("Chat unmuted")));
                window.request_reload_chats ();
            } catch (Error e) {
                window.show_toast (_("Failed to update mute: ") + e.message);
            }
        }

        private async void set_unread_state (int chat_id, bool unread) {
            try {
                if (unread) {
                    yield window.mark_chat_unread (chat_id);
                } else {
                    yield rpc.marknoticed_chat (chat_id);
                }
                window.request_reload_chats ();
                window.show_toast (unread ? _("Marked unread") : _("Marked read"));
            } catch (Error e) {
                window.show_toast (_("Failed to update unread marker: ") + e.message);
            }
        }

        private void show_media (int chat_id) {
            var entry = find_chat_entry (chat_store, chat_id);
            var dialog = new GalleryDialog (window, rpc, chat_id,
                                            entry != null ? entry.name : null);
            dialog.present (window);
        }

        public void show_info (int chat_id, int contact_id = 0, string? address = null) {
            var dialog = new ChatInfoDialog (window, rpc, chat_id, contact_id, address);
            weak ChatInfoDialog info_dialog = dialog;

            dialog.chat_deleted.connect ((cid) => {
                window.show_toast (_("Chat deleted"));
                if (window.current_chat_id == cid)
                    window.clear_chat_view ();
                window.request_reload_chats ();
            });

            dialog.chat_changed.connect (() => {
                window.request_reload_chats ();
                if (window.current_chat_id == info_dialog.chat_id)
                    window.request_messages_reload ();
            });

            dialog.contact_blocked.connect ((cid) => {
                window.show_toast (_("Chat blocked"));
                if (window.current_chat_id == cid)
                    window.clear_chat_view ();
                window.request_reload_chats ();
            });

            dialog.present (window);
        }

        private async void confirm_clear_history (int chat_id) {
            int account_id = rpc.account_id;
            string chat_name = _("this chat");
            var entry = find_chat_entry (chat_store, chat_id);
            if (entry != null) chat_name = entry.name;

            try {
                int[] ids = yield chat_message_ids_for_clear (rpc, account_id, chat_id, false);
                if (rpc.account_id != account_id) return;
                if (ids.length == 0) {
                    window.show_toast (_("No messages to clear"));
                    return;
                }
                if (yield confirm_chat_clear (window, chat_name, false, ids.length)) {
                    if (rpc.account_id == account_id)
                        do_clear_history.begin (chat_id, ids);
                }
            } catch (Error e) {
                window.show_toast (_("Could not load messages: ") + e.message);
            }
        }

        private async void confirm_leave (int chat_id) {
            var choice = yield confirm_group_leave (window, rpc, chat_id);
            if (choice != LeaveChoice.CANCEL)
                do_leave.begin (chat_id, choice == LeaveChoice.DELETE_HISTORY);
        }

        private async void do_leave (int chat_id, bool delete_history) {
            int account_id = rpc.account_id;
            bool left = false;
            try {
                yield rpc.leave_group (chat_id);
                left = true;
                if (delete_history) yield rpc.delete_chat (chat_id, account_id);
                if (rpc.account_id != account_id) return;
                window.show_toast (delete_history
                    ? _("Chat left and deleted") : _("Chat left; history kept"));
                if (delete_history && window.current_chat_id == chat_id)
                    window.clear_chat_view ();
                else if (window.current_chat_id == chat_id)
                    window.request_messages_reload ();
                yield window.load_chats ();
            } catch (Error e) {
                window.show_toast ((left
                    ? _("Chat left, but its history could not be deleted: ")
                    : _("Could not finish leaving; chat history was kept: ")) + e.message);
                window.request_reload_chats ();
                if (window.current_chat_id == chat_id)
                    window.request_messages_reload ();
            }
        }

        private async void confirm_delete (int chat_id) {
            int account_id = rpc.account_id;
            string chat_name = _("this chat");
            var entry = find_chat_entry (chat_store, chat_id);
            if (entry != null) chat_name = entry.name;

            if (yield confirm_chat_deletion (window, chat_name)) {
                if (rpc.account_id == account_id) do_delete.begin (chat_id);
            }
        }

        private async void do_clear_history (int chat_id, int[] ids) {
            try {
                yield rpc.delete_messages (ids);
                window.show_toast (_("Chat cleared for this profile"));
                if (window.current_chat_id == chat_id)
                    window.request_messages_reload ();
                window.request_reload_chats ();
            } catch (Error e) {
                window.show_toast (_("Clear failed: ") + e.message);
            }
        }

        private async void do_delete (int chat_id) {
            try {
                yield rpc.delete_chat (chat_id);
                window.show_toast (_("Chat deleted"));
                if (window.current_chat_id == chat_id)
                    window.clear_chat_view ();
                yield window.load_chats ();
            } catch (Error e) {
                window.show_toast (_("Delete failed: ") + e.message);
            }
        }
    }
}
