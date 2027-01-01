namespace Dc {

    private delegate void MessageFunc (Message msg);
    private delegate bool WidgetTest (Gtk.Widget w);

    private class ConversationItem : Object {
        public Message first;
        public Message[] trailing_photos = {};
        public Message? previous;
        public bool unread_start;
        public bool show_time = true;

        public ConversationItem (Message first, Message? previous, bool unread_start) {
            this.first = first;
            this.previous = previous;
            this.unread_start = unread_start;
        }

        public bool contains (int id) {
            if (first.id == id) return true;
            foreach (var photo in trailing_photos) {
                if (photo.id == id) return true;
            }
            return false;
        }

        public bool matches (ConversationItem other) {
            if (first != other.first || show_time != other.show_time || unread_start != other.unread_start ||
                    trailing_photos.length != other.trailing_photos.length)
                return false;
            // The preceding message may have just entered the loaded range.
            // Only its timestamp and sender affect this row's layout.
            if (previous != other.previous) {
                if (previous == null || other.previous == null
                        || previous.id != other.previous.id || previous.timestamp != other.previous.timestamp
                        || MessageRow.same_sender (first, previous) != MessageRow.same_sender (first, other.previous))
                    return false;
            }
            for (int i = 0; i < trailing_photos.length; i++) {
                if (trailing_photos[i] != other.trailing_photos[i]) return false;
            }
            return true;
        }
    }

    private class PendingSend : Object {
        public string text;
        public string? file_path;
        public string? file_name;
        public int quote_msg_id;
        public string? view_type;
        /* Delete file_path only after acceptance or explicit discard. False for a voice draft
           restored from the blob directory, which the message keeps using. */
        public bool owns_file;
        public int account_id;
        public PollDraft? poll;
        public uint draft_revision;

        public PendingSend (string text, string? file_path,
                            string? file_name, int quote_msg_id,
                            string? view_type = null,
                            bool owns_file = false) {
            this.text = text;
            this.file_path = file_path;
            this.file_name = file_name;
            this.quote_msg_id = quote_msg_id;
            this.view_type = view_type;
            this.owns_file = owns_file;
        }
    }

    /* Signal closures connected to widgets owned by a ConversationView can
       otherwise form view -> widget -> closure -> view reference cycles.
       Keep their ids together so close() can break every cycle explicitly. */
    private class ConversationSignalHandler : Object {
        private GLib.Object? source;
        private ulong handler_id;

        public ConversationSignalHandler (GLib.Object source,
                                          ulong handler_id) {
            this.source = source;
            this.handler_id = handler_id;
        }

        public void disconnect_handler () {
            if (source != null && handler_id != 0 &&
                    SignalHandler.is_connected (source, handler_id)) {
                source.disconnect (handler_id);
            }
            handler_id = 0;
            source = null;
        }
    }

    /**
     * Per-chat conversation view. One instance per chat, cached by the
     * window so each conversation keeps its own draft, scroll position,
     * message store, search state, and pinned bar across chat switches.
     */
    public class ConversationView : Gtk.Box {

        public int chat_id { get; construct; }

        private unowned Window window;
        private unowned RpcClient rpc;
        private unowned SettingsManager settings;
        private ChatKind chat_kind = ChatKind.UNKNOWN;
        private bool chat_kind_loaded = false;

        private Gtk.ListView message_listview;
        /* Keyboard-focus bookkeeping for the message list, see
           on_focus_widget_changed. */
        private int last_focus_message_id = 0;
        private bool focus_in_message_list = false;
        private bool pointer_focus = false;
        private bool changing_message_focus = false;
        private Gtk.ScrolledWindow message_scroll;
        private GLib.ListStore message_store;
        private HashTable<int, bool> outgoing_by_id = new HashTable<int, bool> (
            direct_hash, direct_equal);
        internal GLib.ListStore messages { get { return message_store; } }
        private GLib.ListStore message_items = new GLib.ListStore (typeof (ConversationItem));
        private ComposeBar compose_bar;
        private Gtk.Box selection_bar;
        private Gtk.Button selection_delete_btn;
        private Gtk.Button selection_forward_btn;
        private Gtk.Button selection_export_btn;
        private Gtk.Box request_bar;
        private Gtk.Label request_notice;
        private Gtk.Button request_block_btn;
        private bool is_contact_request = false;
        private Gtk.Label read_only_notice;
        private bool? send_permission;
        private bool focus_after_permission;
        internal bool can_send_messages {
            get { return !closed && !is_contact_request && send_permission == true; }
        }
        private bool selection_mode = false;
        private Gtk.Button scroll_down_btn;
        private Gtk.Label loading_pill_label;
        private Gtk.Revealer loading_more_revealer;
        private Gtk.Spinner loading_more_spinner;
        private Gtk.Revealer message_search_revealer;
        private Gtk.SearchEntry message_search_entry;
        private MessageSearch message_search;
        private Gtk.Label search_position;
        private Gtk.Button search_previous;
        private Gtk.Button search_next;
        private int search_index = -1;
        private int search_return_id = 0;
        private double search_return_top = 0;
        private bool search_return_bottom = false;
        private int restore_message_id = 0;
        private double restore_message_top = 0;
        private FileDropTarget? file_drop_target;
        private ConversationMediaBar media_bar;
        private ulong playback_message_handler = 0;
        private ulong playback_finished_handler = 0;
        private GenericArray<ConversationSignalHandler> signal_handlers =
            new GenericArray<ConversationSignalHandler> ();
        private uint anchor_tick = 0;
        private bool closed = false;

        /* GTK anchors ordinary scrolling and model splices. We only follow
           the bottom or establish a position after explicit navigation and
           full model replacement. Input cancels pending positioning work. */
        private enum ViewportGoal { FREE, BOTTOM, ANCHOR }
        private ViewportGoal goal = ViewportGoal.BOTTOM;
        /* Bumped on every anchor handoff; stale anchor loops see a
           mismatch and stop. */
        private uint goal_generation = 0;
        public int first_unread_message_id { get; private set; default = 0; }
        private bool unread_snapshot_pending = false;
        private bool unread_scroll_cancelled = false;
        private bool loading_messages = false;
        private bool reload_requested = false;
        private uint activation_generation = 0;
        private uint seen_timer = 0;
        private HashTable<int, bool> seen_in_flight = new HashTable<int, bool> (
            direct_hash, direct_equal);
        private Json.Array? all_msg_ids = null;
        private Message? before_first_message = null;
        private uint loaded_start_index = 0;
        private uint loaded_end_index = 0;
        private uint history_generation = 0;
        private bool loading_more = false;
        private int pending_scroll_message_id = 0;
        private int pending_voice_direction = 0;
        private bool loading_chat = false;
        private bool messages_loaded = false;
        private bool messages_stale = false;
        private bool draft_loaded = false;
        private bool draft_loading = false;
        private GenericArray<LocalFile>? attachments_waiting_for_draft = null;
        private bool draft_rpc_available = true;
        private uint draft_save_timer = 0;
        private uint draft_revision = 0;
        private uint draft_saves_in_flight;
        private signal void draft_saves_finished ();
        private bool draft_save_pending = false;
        private string pending_draft_text = "";
        private string? pending_draft_file_path = null;
        private string? pending_draft_file_name = null;
        private int pending_draft_quote_msg_id = 0;
        private bool pending_draft_voice = false;

        private enum DraftSaveResult {
            UNAVAILABLE,
            FAILED,
            SAVED
        }

        private uint focus_scroll_tick = 0;
        private uint focus_scroll_generation = 0;
        private double focus_scroll_value = 0;
        private uint bottom_scroll_idle = 0;
        private Queue<PendingSend> send_queue = new Queue<PendingSend> ();
        private bool sending_queue = false;

        private PinnedMessagesManager pinned;
        private WebxdcAppsBar webxdc_bar;
        private MessageActions msg_actions;

        /* Roster of chat members for mention rendering + composer autocomplete.
           Only group-style chats give the roster to the composer. */
        private MentionRoster? mention_roster = null;
        /* Contact metadata used by reaction popovers. Unlike mentions, this is
           useful in both direct and group chats. */
        private MentionRoster? reaction_roster = null;
        private bool roster_dirty = true;
        private bool roster_loading = false;

        public ConversationView (int chat_id, Window window, RpcClient rpc,
                                 SettingsManager settings,
                                 ChatKind chat_kind = ChatKind.UNKNOWN) {
            Object (
                orientation: Gtk.Orientation.VERTICAL,
                spacing: 0,
                chat_id: chat_id
            );
            this.window = window;
            this.rpc = rpc;
            this.settings = settings;
            this.chat_kind = chat_kind;
            this.chat_kind_loaded = chat_kind != ChatKind.UNKNOWN;
            hexpand = true;
            vexpand = true;
            halign = Gtk.Align.FILL;
            valign = Gtk.Align.FILL;

            /* Marker for the custom-background rules (see
               Application.apply_background): when a custom window background
               is active, the message area is made transparent so the chosen
               color/gradient shows behind the messages in every chat. */
            add_css_class ("conversation-view");

            message_store = new GLib.ListStore (typeof (Message));
            pinned = new PinnedMessagesManager (message_store, settings);
            pinned.set_rpc (rpc);
            track_signal (pinned, pinned.scroll_requested.connect ((mid) => {
                scroll_to_message (mid);
            }));
            track_signal (pinned, pinned.operation_failed.connect ((message) => {
                window.show_toast (message);
            }));

            webxdc_bar = new WebxdcAppsBar (settings);
            webxdc_bar.set_rpc (rpc);
            webxdc_bar.set_pinned (pinned);
            track_signal (webxdc_bar, webxdc_bar.scroll_requested.connect ((mid) => {
                scroll_to_message (mid);
            }));
            track_signal (webxdc_bar, webxdc_bar.forward_requested.connect ((mid) => {
                msg_actions.start_forwarding (mid);
            }));
            track_signal (webxdc_bar, webxdc_bar.save_requested.connect ((mid) => {
                save_webxdc_from_bar.begin (mid);
            }));

            media_bar = new ConversationMediaBar ();
            track_signal (media_bar, media_bar.previous_requested.connect (() => {
                window.navigate_voice_playback (-1);
            }));
            track_signal (media_bar, media_bar.next_requested.connect (() => {
                window.navigate_voice_playback (1);
            }));
            track_signal (media_bar, media_bar.message_requested.connect (
                    (acct_id, origin_chat_id, mid) => {
                window.open_media_message.begin (
                    acct_id, origin_chat_id, mid);
            }));

            var playback = AudioPlayback.shared ();
            playback_message_handler = connect_playback_updates (playback, this);
            playback_finished_handler = connect_playback_finished (playback, this);

            build_ui ();

            msg_actions = new MessageActions (window, rpc, message_store,
                                              pinned, compose_bar, settings);
            msg_actions.set_reaction_roster (reaction_roster);
            track_signal (msg_actions, msg_actions.select_requested.connect ((mid) => {
                begin_selection_mode (mid);
            }));
        }

        private void track_signal (GLib.Object source, ulong handler_id) {
            signal_handlers.add (
                new ConversationSignalHandler (source, handler_id));
        }

        private bool end_anchor () {
            anchor_tick = 0;
            return Source.REMOVE;
        }

        private static ulong connect_playback_updates (
                AudioPlayback playback, ConversationView target) {
            WeakRef view_ref = WeakRef (target);
            return playback.notify["current-item"].connect (() => {
                var view = view_ref.get () as ConversationView;
                if (view != null && !view.closed)
                    view.update_conversation_media_bar ();
            });
        }

        private static ulong connect_playback_finished (
                AudioPlayback playback, ConversationView target) {
            WeakRef view_ref = WeakRef (target);
            return playback.finished.connect ((mid) => {
                var view = view_ref.get () as ConversationView;
                if (view == null || view.closed) return;
                var item = AudioPlayback.shared ().current_item;
                if (item != null && item.account_id == view.rpc.account_id
                        && item.chat_id == view.chat_id
                        && item.message_id == mid) {
                    view.queue_next_voice_message (mid);
                }
            });
        }

        private void build_ui () {
            message_scroll = new Gtk.ScrolledWindow ();
            message_scroll.name = "conversation-scroll";
            message_scroll.hexpand = true;
            message_scroll.vexpand = true;
            message_scroll.halign = Gtk.Align.FILL;
            message_scroll.valign = Gtk.Align.FILL;
            message_scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;

            var adjustment = message_scroll.vadjustment;
            track_signal (adjustment,
                adjustment.notify["upper"].connect (on_scroll_bounds_changed));
            track_signal (adjustment,
                adjustment.notify["page-size"].connect (on_scroll_bounds_changed));
            track_signal (adjustment, adjustment.notify["value"].connect (() => {
                flush_pending_seen ();
                if (loading_chat) return;
                /* While a row is anchored the engine owns the viewport:
                   value changes are its own corrections plus ListView
                   estimation churn, never user intent (real input cancels
                   the anchor through the controllers below). */
                if (goal == ViewportGoal.ANCHOR) {
                    update_date_pill ();
                    return;
                }
                // Layout can change the estimated range before the bottom
                // anchor is allocated. Only input releases bottom following.
                if (goal != ViewportGoal.BOTTOM)
                    goal = is_at_bottom () ? ViewportGoal.BOTTOM : ViewportGoal.FREE;
                scroll_down_btn.visible = goal != ViewportGoal.BOTTOM;
                maybe_autoscroll ();
                update_date_pill ();
                if (goal == ViewportGoal.FREE && !loading_messages && pending_scroll_message_id == 0) {
                    if (is_near_top () && !loading_more && loaded_start_index > 0)
                        load_earlier_messages.begin ();
                    else if (at_loaded_bottom () && has_later_messages () && !loading_more)
                        load_later_messages.begin ();
                }
            }));

            /* Real user input outranks every programmatic scroll: wheel or
               touchpad over the list and any press on the scrollbar cancel
               an active anchor, bottom following and a still-loading jump. */
            var wheel = new Gtk.EventControllerScroll (
                Gtk.EventControllerScrollFlags.BOTH_AXES);
            wheel.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            track_signal (wheel, wheel.scroll.connect ((dx, dy) => {
                on_user_scroll_input ();
                return false;
            }));
            message_scroll.add_controller (wheel);

            // Observe touch without competing with the scroller's gesture.
            var touch = new Gtk.EventControllerLegacy ();
            touch.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            double touch_x = 0, touch_y = 0;
            track_signal (touch, touch.event.connect ((event) => {
                double x, y;
                if (!event.get_position (out x, out y)) return false;
                if (event.get_event_type () == Gdk.EventType.TOUCH_BEGIN) {
                    touch_x = x;
                    touch_y = y;
                } else if (event.get_event_type () == Gdk.EventType.TOUCH_UPDATE &&
                        Gtk.drag_check_threshold (message_scroll,
                            (int) touch_x, (int) touch_y, (int) x, (int) y)) {
                    on_user_scroll_input ();
                }
                return false;
            }));
            message_scroll.add_controller (touch);

            var scrollbar_press = new Gtk.GestureClick ();
            scrollbar_press.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            track_signal (scrollbar_press, scrollbar_press.pressed.connect ((n, x, y) => {
                on_user_scroll_input ();
            }));
            message_scroll.get_vscrollbar ().add_controller (scrollbar_press);

            track_signal (message_store, message_store.items_changed.connect (rebuild_message_items));
            /* Run before the ListView recycles its currently focused widget. */
            track_signal (message_items, message_items.items_changed.connect ((pos, removed, added) => {
                if (removed > 0) keep_focus_after_removal ();
            }));

            var factory = new Gtk.SignalListItemFactory ();
            track_signal (factory, factory.bind.connect ((obj) => {
                var li = (Gtk.ListItem) obj;
                var item = (ConversationItem) li.item;
                var msg = item.first;
                bool unread_start = item.unread_start;
                var prev = item.previous;

                /* Wrap the row in a vertical box so we can prepend a date
                   separator when the day changes. */
                var container = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

                /* Date separator: show when the day differs from the
                   previous message (or for the very first message). */
                if (prev == null || !MessageRow.same_day (msg.timestamp, prev.timestamp)) {
                    container.append (MessageRow.build_date_separator (msg.timestamp));
                }
                if (unread_start) container.append (MessageRow.build_unread_separator ());

                var row = new MessageRow (
                    msg, unread_start ? null : prev,
                    item.trailing_photos,
                    settings.bubble_avatar_display,
                    bubble_avatars_apply_to_this_chat (),
                    chat_kind != ChatKind.DIRECT,
                    mention_roster,
                    reaction_roster,
                    rpc.account_id, item.show_time);
                Signal.connect_object (row, "selection-toggled",
                    (Callback) on_row_selection_toggled,
                    this, (ConnectFlags) 0);
                Signal.connect_object (row, "quote-clicked",
                    (Callback) on_row_quote_clicked,
                    this, (ConnectFlags) 0);
                Signal.connect_object (row, "action-requested",
                    (Callback) on_message_row_action_requested,
                    this, (ConnectFlags) 0);
                Signal.connect_object (row, "full-message-requested",
                    (Callback) on_row_full_message_requested,
                    this, (ConnectFlags) 0);
                Signal.connect_object (row, "full-message-view-requested",
                    (Callback) on_row_full_message_view_requested,
                    this, (ConnectFlags) 0);
                Signal.connect_object (row, "checkbox-toggle-requested",
                    (Callback) on_row_checkbox_toggle_requested,
                    this, (ConnectFlags) 0);
                Signal.connect_object (row, "contact-profile-requested",
                    (Callback) on_row_contact_profile_requested,
                    this, (ConnectFlags) 0);
                if (msg.highlighted) {
                    msg.highlighted = false;
                    row.highlight (msg.id);
                }
                foreach (var photo in item.trailing_photos) {
                    if (!photo.highlighted) continue;
                    photo.highlighted = false;
                    row.highlight (photo.id);
                }
                container.append (row);
                if (msg.is_call && !msg.is_outgoing && !msg.selection_visible
                        && msg.timestamp > get_real_time () / TimeSpan.SECOND - VoiceCall.RING_TIMEOUT
                        && VoiceCall.supported ()) {
                    check_call_answer (rpc, row);
                }
                li.child = container;
                /* Rows take the keyboard focus, so Up/Down walk the messages
                   and screen readers announce the summary; Tab then moves
                   into the row's selectable text. Neither selectable nor
                   activatable: a click must not grab focus onto the row.
                   on_focus_widget_changed keeps Tab from landing on the
                   first (oldest) row. */
                li.selectable = false;
                li.activatable = false;
                li.focusable = true;
#if A11Y
                li.accessible_label = (unread_start ? _("Unread messages. ") : "")
                    + MessageRow.accessible_summary (msg, item.trailing_photos.length + 1);
#endif
                flush_pending_seen ();
            }));
            /* bind builds a fresh row tree; drop it as soon as the list item
               is recycled so widgets, textures, and messages can finalize. */
            factory.unbind.connect (unbind_message_list_item);

            var selection = new Gtk.NoSelection (message_items);
            message_listview = new Gtk.ListView (selection, factory);
            message_listview.name = "conversation-messages";
            message_listview.hexpand = true;
            message_listview.vexpand = true;
            message_listview.halign = Gtk.Align.FILL;
            message_listview.valign = Gtk.Align.FILL;
            message_listview.add_css_class ("boxed-list-separate");
            /* Workspace rows are flush, full-width lines: give the list some
               air above the compose bar so the last message never looks
               clipped. Bubbles/IRC carry their own spacing already. */
            if (settings.message_style == MessageStyle.WORKSPACE) {
                message_listview.margin_bottom = 10;
            }

            /* Attach to the list, not each row, so label link gestures keep
               working. Selected text keeps GTK's native menu. */
            var context_menu = new ContextMenuGestures (message_listview, settings);
            track_signal (context_menu, context_menu.requested.connect ((x, y, long_press) => {
                if (long_press && selection_mode) return false;
                if (!long_press) {
                    var target = message_listview.pick (x, y, Gtk.PickFlags.DEFAULT);
                    var label = target?.get_ancestor (typeof (Gtk.Label)) as Gtk.Label;
                    if (label != null) {
                        int start, end;
                        if (label.get_selection_bounds (out start, out end)) return false;
                        if (MessageLinks.show_menu_at (message_listview, label, x, y))
                            return true;
                    }
                }
                int id;
                var row = pick_message_row (x, y, out id);
                if (row == null) return false;
                msg_actions.show_context_menu (id,
                    row.is_outgoing, x, y, message_listview);
                return true;
            }));

            /* Menu / Shift+F10 open the message menu for the focused row,
               anchored to it. A focused text label keeps GTK's own copy
               menu, which handles the key before it reaches the list. */
            var menu_keys = new Gtk.EventControllerKey ();
            track_signal (menu_keys, menu_keys.key_pressed.connect ((keyval, keycode, state) => {
                bool shift_f10 = keyval == Gdk.Key.F10 &&
                    (state & Gdk.ModifierType.SHIFT_MASK) != 0;
                if (keyval != Gdk.Key.Menu && !shift_f10) return false;
                if (selection_mode) return false;
                var row = focused_message_row ();
                if (row == null) return false;
                Graphene.Rect bounds;
                int id = row.message_id_at (window.focus_widget);
                if (!row.message_preview (id).compute_bounds (message_listview, out bounds))
                    return false;
                msg_actions.show_context_menu (id, row.is_outgoing,
                    bounds.origin.x + bounds.size.width / 2,
                    bounds.origin.y + bounds.size.height / 2,
                    message_listview);
                return true;
            }));
            message_listview.add_controller (menu_keys);

            // Handle row shortcuts before GTK consumes them on the list item.
            var message_keys = new Gtk.EventControllerKey ();
            message_keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            track_signal (message_keys, message_keys.key_pressed.connect ((keyval, keycode, state) => {
                if (keyval == Gdk.Key.Up || keyval == Gdk.Key.Down ||
                        keyval == Gdk.Key.Page_Up || keyval == Gdk.Key.Page_Down ||
                        keyval == Gdk.Key.Home || keyval == Gdk.Key.End)
                    on_user_scroll_input ();
                var focus = window.focus_widget;
                if (focus == null) return false;
                bool row_focus = focus.get_parent () == message_listview;
                bool check_focus = selection_mode && focus.has_css_class ("message-select-check");
                bool photo_focus = focus.has_css_class ("photo-mosaic-preview");
                if (!row_focus && !check_focus && !photo_focus) return false;
                var mods = state & Gtk.accelerator_get_default_mod_mask ();
                if (selection_mode && keyval == Gdk.Key.Tab &&
                        mods == Gdk.ModifierType.CONTROL_MASK) {
                    return selection_bar.child_focus (Gtk.DirectionType.TAB_FORWARD);
                }
                if (mods != 0) return false;
                var row = focused_message_row ();
                if (row == null) return false;
                int id = row.message_id_at (focus);
                if (check_focus && (keyval == Gdk.Key.Up || keyval == Gdk.Key.Down)) {
                    int pos = message_item_position (id);
                    if (pos < 0) return false;
                    pos += keyval == Gdk.Key.Up ? -1 : 1;
                    if (pos >= 0 && pos < message_items.get_n_items ()) {
                        changing_message_focus = true;
                        message_listview.scroll_to (pos, Gtk.ListScrollFlags.FOCUS, null);
                        changing_message_focus = false;
                    }
                    return true;
                }
                // Embedded controls keep their native Space and Enter handling.
                if (!row_focus && !photo_focus) return false;
                if (keyval == Gdk.Key.space) {
                    if (selection_mode) {
                        var msg = find_message (message_store, id);
                        if (msg == null) return false;
                        msg.selected = !msg.selected;
                        row.focus_selection (id);
                    } else {
                        begin_selection_mode (id);
                    }
                } else {
                    if ((keyval != Gdk.Key.Return && keyval != Gdk.Key.KP_Enter) ||
                            selection_mode || is_contact_request) return false;
                    Graphene.Rect bounds;
                    if (!row.message_preview (id).compute_bounds (message_listview, out bounds))
                        return false;
                    msg_actions.activate_message (id, row.is_outgoing,
                        bounds.origin.x + bounds.size.width / 2,
                        bounds.origin.y + bounds.size.height / 2, message_listview);
                }
                return true;
            }));
            message_listview.add_controller (message_keys);

            /* Pointer presses on the list are remembered so a click that
               focuses a message's text is not mistaken for keyboard entry. */
            var press_stamp = new Gtk.GestureClick ();
            press_stamp.button = 0;
            press_stamp.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            track_signal (press_stamp, press_stamp.pressed.connect ((n, x, y) => {
                on_user_scroll_input (false);
                pointer_focus = true;
                preserve_scroll_on_focus_change ();
            }));
            message_listview.add_controller (press_stamp);
            track_signal (window, window.notify["focus-widget"].connect (() => {
                on_focus_widget_changed ();
            }));

            var dc = new Gtk.GestureClick ();
            dc.button = 1;
            /* Run in the capture phase: the listview's own click handling
               claims double-click presses before they bubble up, so a
               bubble-phase gesture never sees the second press of a real
               double click. Capturing lets us observe every press first.
               Keep the row action timing separate from the standard
               multi-press text selection count. */
            dc.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            int dc_last_id = -1;
            int64 dc_last_time = 0;
            int pending_attachment_activation = -1;
            double attachment_press_x = 0;
            double attachment_press_y = 0;
            track_signal (dc, dc.pressed.connect ((n, x, y) => {
                pending_attachment_activation = -1;
                int id;
                var row = pick_message_row (x, y, out id);
                if (row == null) return;
                if (selection_mode) {
                    dc_last_id = -1;
                    dc_last_time = 0;
                    return;
                }
                /* These are real buttons, not message-row activation areas.
                   Deny the capture gesture for this pointer sequence so the
                   first click reaches the button unambiguously. */
                if (pointer_on_css (x, y, { "message-full-text-button", "profile-avatar-button",
                                            "webxdc-card", "webxdc-info", "poll-card" })) {
                    dc.set_state (Gtk.EventSequenceState.DENIED);
                    dc_last_id = -1;
                    dc_last_time = 0;
                    return;
                }
                /* Presses on interactive bits (reaction badges, task
                   checkboxes, the hover action bar) belong to them. */
                if (pointer_on_css (x, y, { "reaction-badge",
                                            "markdown-task-toggle",
                                            "message-actions-bar" })) {
                    dc_last_id = -1;
                    dc_last_time = 0;
                    return;
                }
                bool text_selection_area = pointer_on_selectable_text (x, y) ||
                    (row.has_selectable_text () &&
                        pointer_on_message_bubble (x, y));
                if (n >= 3 && text_selection_area && row.select_all_text ()) {
                    dc.set_state (Gtk.EventSequenceState.CLAIMED);
                    dc_last_id = -1;
                    dc_last_time = 0;
                    return;
                }
                /* Let selectable message text own multi-click selection. */
                if (text_selection_area || pointer_on_audio (x, y)) {
                    dc_last_id = -1;
                    dc_last_time = 0;
                    return;
                }
                int64 now = get_monotonic_time () / 1000;
                int dct = 400;
                var gs = Gtk.Settings.get_default ();
                if (gs != null) dct = gs.gtk_double_click_time;
                if (id == dc_last_id && now - dc_last_time <= dct) {
                    dc_last_id = -1;
                    dc_last_time = 0;
                    msg_actions.activate_message (id,
                        row.is_outgoing, x, y, message_listview);
                } else {
                    dc_last_id = id;
                    dc_last_time = now;
                    var msg = find_message (message_store, id);
                    if (msg != null &&
                        should_activate_message_at_pointer (
                            msg, pointer_on_css (x, y, { "message-image",
                                                         "message-video-frame" }))) {
                        // Opening on press would steal the pointer before an
                        // attachment has a chance to start a file drag.
                        pending_attachment_activation = msg.id;
                        attachment_press_x = x;
                        attachment_press_y = y;
                    }
                }
            }));
            track_signal (dc, dc.released.connect ((n, x, y) => {
                int id = pending_attachment_activation;
                pending_attachment_activation = -1;
                if (id < 0) return;
                if (Gtk.drag_check_threshold (message_listview,
                        (int) attachment_press_x, (int) attachment_press_y,
                        (int) x, (int) y)) return;
                int released_id;
                var row = pick_message_row (x, y, out released_id);
                if (row == null || released_id != id) return;
                var msg = find_message (message_store, id);
                if (msg != null) on_message_activated (msg);
            }));
            track_signal (dc, dc.cancel.connect (() => {
                pending_attachment_activation = -1;
            }));
            message_listview.add_controller (dc);

            message_scroll.child = message_listview;

            message_search_entry = new Gtk.SearchEntry ();
            message_search_entry.placeholder_text = _("Search in conversation…");
            message_search_entry.hexpand = true;
            message_search_entry.margin_start = 8;
            message_search_entry.margin_end = 8;
            message_search_entry.margin_top = 4;
            message_search_entry.margin_bottom = 4;
            message_search = new MessageSearch (rpc);
            search_position = new Gtk.Label ("");
            search_previous = new Gtk.Button.from_icon_name ("go-up-symbolic");
            search_previous.tooltip_text = _("Previous match (Shift+Enter)");
            search_next = new Gtk.Button.from_icon_name ("go-down-symbolic");
            search_next.tooltip_text = _("Next match (Enter)");
            var close_search = new Gtk.Button.from_icon_name ("window-close-symbolic");
            close_search.tooltip_text = _("Close search (Escape)");
            track_signal (close_search, close_search.clicked.connect (() => { close_search_if_active (); }));
            track_signal (search_previous, search_previous.clicked.connect (() => { navigate_search (-1); }));
            track_signal (search_next, search_next.clicked.connect (() => { navigate_search (1); }));
            track_signal (message_search_entry, message_search_entry.changed.connect (() => {
                if (!message_search_revealer.reveal_child) return;
                pending_scroll_message_id = 0;
                history_generation++;
                goal_generation++;
                if (goal == ViewportGoal.ANCHOR) goal = ViewportGoal.FREE;
                message_search.submit (message_search_entry.text, chat_id);
            }));
            track_signal (message_search, message_search.changed.connect (() => {
                search_index = -1;
                update_search_position ();
                if (!message_search.busy && message_search.ids.length > 0
                        && window.current_chat_id == chat_id) {
                    search_index = message_search.ids.length - 1;
                    open_search_match.begin ();
                }
            }));
            var search_keys = new Gtk.EventControllerKey ();
            search_keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            track_signal (search_keys, search_keys.key_pressed.connect ((key, code, state) => {
                if (key == Gdk.Key.Return || key == Gdk.Key.KP_Enter) {
                    navigate_search ((state & Gdk.ModifierType.SHIFT_MASK) != 0 ? -1 : 1);
                    return true;
                }
                return false;
            }));
            message_search_entry.add_controller (search_keys);
            var search_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            search_bar.append (message_search_entry);
            search_bar.append (search_position);
            search_bar.append (search_previous);
            search_bar.append (search_next);
            search_bar.append (close_search);
            message_search_revealer = new Gtk.Revealer ();
            message_search_revealer.child = search_bar;
            message_search_revealer.reveal_child = false;
            message_search_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_DOWN;

            append (message_search_revealer);
            append (media_bar);
            append (pinned.revealer);
            append (webxdc_bar.revealer);

            scroll_down_btn = osd_button ("go-down-symbolic", _("Scroll to the bottom"));
            scroll_down_btn.focus_on_click = false;
            scroll_down_btn.add_css_class ("scroll-down-btn");
            scroll_down_btn.halign = Gtk.Align.CENTER;
            scroll_down_btn.valign = Gtk.Align.END;
            scroll_down_btn.margin_bottom = 12;
            scroll_down_btn.visible = false;
            track_signal (scroll_down_btn, scroll_down_btn.clicked.connect (() => {
                scroll_to_bottom ();
            }));

            /* "Loading…" pill shown at the top while older messages are
               pulled from the JSON-RPC server (see load_earlier_messages).
               Reused as the floating date pill when scrolled away from
               the bottom. */
            var loading_pill = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            loading_pill.add_css_class ("osd");
            loading_pill.add_css_class ("loading-pill");
            loading_more_spinner = new Gtk.Spinner ();
            loading_pill.append (loading_more_spinner);
            loading_pill_label = new Gtk.Label (_("Loading…"));
            loading_pill.append (loading_pill_label);

            loading_more_revealer = new Gtk.Revealer ();
            loading_more_revealer.child = loading_pill;
            loading_more_revealer.reveal_child = false;
            loading_more_revealer.transition_type = Gtk.RevealerTransitionType.CROSSFADE;
            loading_more_revealer.halign = Gtk.Align.CENTER;
            loading_more_revealer.valign = Gtk.Align.START;
            loading_more_revealer.margin_top = 12;
            /* Non-interactive so it never intercepts scroll/clicks on the
               messages underneath it. */
            loading_more_revealer.can_target = false;

            var scroll_overlay = new Gtk.Overlay ();
            scroll_overlay.child = message_scroll;
            scroll_overlay.hexpand = true;
            scroll_overlay.vexpand = true;
            scroll_overlay.halign = Gtk.Align.FILL;
            scroll_overlay.valign = Gtk.Align.FILL;
            scroll_overlay.add_overlay (scroll_down_btn);
            scroll_overlay.add_overlay (loading_more_revealer);
            append (scroll_overlay);

            compose_bar = new ComposeBar ();
            compose_bar.configure_contacts (rpc, rpc.account_id);
            compose_bar.hexpand = true;
            compose_bar.halign = Gtk.Align.FILL;
            settings.bind_property ("shift-enter-sends", compose_bar,
                                    "shift-enter-sends", BindingFlags.SYNC_CREATE);
            settings.bind_property ("clean-pasted-links", compose_bar,
                                    "clean-pasted-links", BindingFlags.SYNC_CREATE);
            settings.bind_property ("link-previews", compose_bar,
                                    "link-previews", BindingFlags.SYNC_CREATE);
            track_signal (compose_bar, compose_bar.link_previews_requested.connect (
                on_link_previews_requested));
            track_signal (compose_bar, compose_bar.send_message.connect (
                on_send_message));
            track_signal (compose_bar, compose_bar.send_voice_message.connect (
                on_send_voice_message));
            track_signal (compose_bar, compose_bar.send_poll.connect (on_send_poll));
            track_signal (compose_bar, compose_bar.draft_changed.connect (
                on_draft_changed));
            track_signal (compose_bar, compose_bar.edit_message.connect (
                    (msg_id, new_text) => {
                msg_actions.edit_message.begin (msg_id, new_text);
            }));
            track_signal (compose_bar, compose_bar.edit_last_requested.connect (() => {
                msg_actions.start_editing_last ();
            }));
            append (compose_bar);

            selection_bar = build_selection_bar ();
            append (selection_bar);

            /* For contact-request chats the compose bar is hidden and this
               Accept/Block bar takes its place until the request is resolved
               (see set_contact_request / accept_request / block_request). */
            request_bar = build_request_bar ();
            append (request_bar);
            read_only_notice = new Gtk.Label (_("You cannot send messages in this chat."));
            read_only_notice.add_css_class ("dim-label");
            read_only_notice.wrap = true;
            read_only_notice.margin_top = read_only_notice.margin_bottom = 12;
            append (read_only_notice);
            sync_bottom_bars ();

            install_file_drop_target ();
        }

        private static void on_message_row_action_requested (
                MessageRow row, string action, Gtk.Widget anchor,
                ConversationView view) {
            if (view.closed) return;
            view.on_row_action (row.message_id, row.is_outgoing,
                                action, anchor);
        }

        private static void on_row_selection_toggled (
                MessageRow row, int msg_id, bool active,
                ConversationView view) {
            if (!view.closed) view.update_selection_actions ();
        }

        private static void on_row_quote_clicked (
                MessageRow row, int quote_id, ConversationView view) {
            if (!view.closed) view.scroll_to_message (quote_id);
        }

        private static void on_row_full_message_requested (
                MessageRow row, int msg_id, ConversationView view) {
            if (!view.closed) view.toggle_full_message.begin (msg_id);
        }

        private static void on_row_full_message_view_requested (
                MessageRow row, int msg_id, ConversationView view) {
            if (!view.closed) view.view_full_message.begin (msg_id);
        }

        private static void on_row_checkbox_toggle_requested (
                MessageRow row, int msg_id, string new_text,
                ConversationView view) {
            if (!view.closed)
                view.msg_actions.edit_message.begin (msg_id, new_text);
        }

        private static void on_row_contact_profile_requested (
                MessageRow row, int contact_id, string? address, ConversationView view) {
            if (!view.closed && !view.selection_mode)
                view.window.show_contact_profile (row.account_id, contact_id, address);
        }

        private static void unbind_message_list_item (Object obj) {
            var item = (Gtk.ListItem) obj;
            item.child = null;
        }

        private static void check_call_answer (RpcClient rpc, MessageRow row) {
            int account = row.account_id;
            WeakRef row_ref = WeakRef (row);
            rpc.get_call_info.begin (account, row.message_id, null, (obj, res) => {
                try {
                    var info = rpc.get_call_info.end (res);
                    if (rpc.account_id != account || VoiceCall.ringing_call_offer (info) == null)
                        return;
                    var live_row = row_ref.get () as MessageRow;
                    var container = live_row?.get_parent () as Gtk.Box;
                    if (container != null)
                        container.append (live_row.build_call_answer_button (json_bool (info, "hasVideo")));
                } catch (Error e) {
                    // Older cores can show call history without answering calls.
                }
            });
        }

        private void queue_next_voice_message (int current_msg_id) {
            var playback = AudioPlayback.shared ();
            var current_item = playback.current_item;
            if (current_item == null
                    || current_item.message_id != current_msg_id) return;
            var next = find_adjacent_voice_message (current_msg_id, 1);
            if (next == null) {
                if (has_later_messages ()) play_adjacent_voice_message.begin (1);
                return;
            }
            Idle.add (() => {
                if (!playback.playing && playback.current_item == current_item)
                    playback.play_message (next, rpc.account_id);
                return Source.REMOVE;
            });
        }

        private Message? find_adjacent_voice_message (int current_msg_id,
                                                       int direction) {
            int current = find_message_index (message_store, current_msg_id);
            int count = (int) message_store.get_n_items ();
            if (current < 0 || direction == 0) return null;
            for (int i = current + direction;
                    i >= 0 && i < count; i += direction) {
                var msg = (Message) message_store.get_item ((uint) i);
                if (msg.has_local_file && msg.is_audio_file ()) return msg;
            }
            return null;
        }

        public async void play_adjacent_voice_message (int direction) {
            var playback = AudioPlayback.shared ();
            var current_item = playback.current_item;
            if (current_item == null || current_item.account_id != rpc.account_id
                    || current_item.chat_id != chat_id) return;
            var msg = find_adjacent_voice_message (
                current_item.message_id, direction);
            if (msg != null) {
                playback.play_message (msg, rpc.account_id);
                return;
            }
            if (direction == 0 || loading_messages || loading_more || all_msg_ids == null
                    || (direction < 0 ? loaded_start_index == 0 : !has_later_messages ())) return;
            uint history = history_generation;

            int current_id = current_item.message_id;
            loading_more = true;
            set_loading_more_visible (true);
            /* Prepending batches must not trigger bottom-following. */
            if (goal == ViewportGoal.BOTTOM) goal = ViewportGoal.FREE;

            try {
                while ((direction < 0 ? loaded_start_index > 0 : has_later_messages ())
                        && playback.current_item == current_item) {
                    uint start = direction < 0
                        ? (loaded_start_index > 100 ? loaded_start_index - 100 : 0)
                        : loaded_end_index;
                    uint end = direction < 0 ? loaded_start_index
                        : uint.min (loaded_end_index + 100, all_msg_ids.get_length ());
                    Message? before = null;
                    var messages = direction < 0
                        ? yield fetch_history_batch (all_msg_ids, start, end, out before)
                        : yield fetch_messages_batch (all_msg_ids, start, end);
                    if (closed || history != history_generation) break;
                    if (direction < 0) prepend_batch (messages, start, before);
                    else {
                        message_store.splice (message_store.get_n_items (), 0, pinned_message_batch (messages));
                        loaded_end_index = end;
                    }
                    msg = find_adjacent_voice_message (current_id, direction);
                    if (msg != null) break;
                }

                if (!closed && history == history_generation
                        && msg != null && playback.current_item == current_item)
                    playback.play_message (msg, rpc.account_id);

                finish_loading_earlier ();
            } catch (Error e) {
                finish_loading_earlier ();
                if (!closed && history == history_generation)
                    window.show_toast (_("Failed to load voice message: ") + e.message);
            }
        }

        private void update_conversation_media_bar () {
            var playback = AudioPlayback.shared ();
            var item = playback.current_item;
            if (item == null || item.account_id != rpc.account_id
                    || item.chat_id != chat_id) return;
            int current_id = item.message_id;
            var msg = find_message (message_store, current_id);
            if (msg == null) return;
            playback.set_navigation (
                find_adjacent_voice_message (current_id, -1) != null
                    || loaded_start_index > 0,
                find_adjacent_voice_message (current_id, 1) != null || has_later_messages ());
        }

        /* Workspace-style hover action bar: dispatch a button press to the
           matching message action. Popovers are anchored to the long-lived
           listview (pointing at the button), not to the button itself: rows
           are rebuilt on every message reload, which would tear down an open
           popover parented to one of their children. */
        private void on_row_action (int msg_id, bool is_outgoing,
                                    string action, Gtk.Widget anchor) {
            if (selection_mode) return;
            if (action == "answer-call" || action == "answer-video-call") {
                window.answer_voice_call (rpc.account_id, chat_id, msg_id, action == "answer-video-call");
                return;
            }
            double ax = 0, ay = 0;
            Graphene.Rect bounds;
            if (anchor.compute_bounds (message_listview, out bounds)) {
                ax = bounds.origin.x + bounds.size.width / 2;
                ay = bounds.origin.y + bounds.size.height;
            }
            switch (action) {
            case "react":
                msg_actions.show_reaction_menu (msg_id, message_listview,
                                                ax, ay);
                break;
            case "reply":
                msg_actions.start_replying (msg_id);
                break;
            case "forward":
                msg_actions.start_forwarding (msg_id);
                break;
            case "pin":
                pinned.toggle_pin.begin (msg_id);
                break;
            case "webxdc":
                var msg = find_message (message_store, msg_id);
                if (msg != null)
                    window.prompt_webxdc_app.begin (window, rpc, msg);
                break;
            case "webxdc-info":
                var info = find_message (message_store, msg_id);
                if (info != null)
                    window.open_webxdc_info (rpc, info);
                break;
            case "vcard":
                var card_message = find_message (message_store, msg_id);
                if (card_message != null) on_message_activated (card_message);
                break;
            default:
                msg_actions.show_context_menu (msg_id, is_outgoing,
                                               ax, ay, message_listview);
                break;
            }
        }

        private void on_scroll_bounds_changed () {
            flush_pending_seen ();
            if (loading_chat) return;
            maybe_autoscroll ();
            scroll_down_btn.visible = !is_near_bottom ();
            update_date_pill ();
        }

        /** Wheel / scrollbar / touchpad input: the user owns the viewport
            now. Cancel an active anchor and a jump that is still loading
            history; load_until_pending_message notices the cleared ID and
            stops fetching. */
        private void on_user_scroll_input (bool release_bottom = true) {
            // Finish the preceding click before applying this input. This
            // also handles a click and wheel event delivered in one frame.
            if (focus_scroll_tick != 0) {
                message_listview.remove_tick_callback (focus_scroll_tick);
                focus_scroll_tick = 0;
                restore_scroll_after_focus ();
            }
            unread_scroll_cancelled = true;
            pending_scroll_message_id = 0;
            pending_voice_direction = 0;
            goal_generation++;
            if (release_bottom || goal == ViewportGoal.ANCHOR)
                goal = ViewportGoal.FREE;
            // At the edge there may be no value notification, e.g. after
            // landing here via a jump or if the first batch fits on screen.
            if (release_bottom && message_scroll.vadjustment.value == 0 && loaded_start_index > 0)
                load_earlier_messages.begin ();
        }

        private static bool is_mosaic_photo (Message msg) {
            return !msg.is_info && msg.is_image_file () && !msg.is_sticker_file ()
                && !msg.is_video_file () && !msg.is_audio_file () && !msg.is_webxdc ()
                && !msg.is_vcard () && msg.has_local_file;
        }

        /* A quote carries the original message ID but only a display name for
           its author. Use the original's sender, even for private replies to
           another chat. Batch any missing originals without delaying display. */
        private async void resolve_replies (uint position, uint added) {
            var replies = new GenericArray<Message> ();
            for (uint i = position; i < position + added; i++) {
                var msg = (Message) message_store.get_item (i);
                outgoing_by_id.insert (msg.id, msg.is_outgoing);
                if (!msg.is_outgoing && msg.quote_msg_id > 0) replies.add (msg);
            }
            if (replies.length == 0) return;

            var missing = new GenericSet<int> (direct_hash, direct_equal);
            var ids = new GLib.Array<int> ();
            foreach (var reply in replies) {
                int id = reply.quote_msg_id;
                if (outgoing_by_id.contains (id))
                    reply.is_reply_to_self = outgoing_by_id.lookup (id);
                else if (missing.add (id))
                    ids.append_val (id);
            }
            if (ids.length == 0) return;

            int account_id = rpc.account_id;
            try {
                var originals = yield rpc.get_parsed_messages_for (account_id, ids.data);
                if (closed || rpc.account_id != account_id) return;
                foreach (var original in originals)
                    outgoing_by_id.insert (original.id, original.is_outgoing);
                foreach (var reply in replies) {
                    if (outgoing_by_id.lookup (reply.quote_msg_id))
                        reply.is_reply_to_self = true;
                }
            } catch (Error e) {
                debug ("Could not resolve quoted messages: %s", e.message);
            }
        }

        private void rebuild_message_items (uint position, uint removed, uint added) {
            const int MAX_PHOTOS = 6;
            const int MOSAIC_SECONDS = 10;

            if (added > 0) resolve_replies.begin (position, added);
            uint old_end = message_items.get_n_items ();
            uint count = message_store.get_n_items ();
            uint start = 0;
            uint first_message = 0;
            if (old_end > 0 && removed == 0 && position == count - added) {
                /* An append can only change the last item and new items. */
                var last = (ConversationItem) message_items.get_item (old_end - 1);
                start = old_end - 1;
                first_message = position - 1 - last.trailing_photos.length;
            } else if (old_end > 0 && removed == 0 && position == 0) {
                // A prepend can regroup a run of photos across the boundary,
                // but cannot change anything beyond the first non-photo row.
                uint limit = old_end;
                old_end = 0;
                count = added;
                while (old_end < limit) {
                    var next = (ConversationItem) message_items.get_item (old_end++);
                    count += 1 + next.trailing_photos.length;
                    if (!is_mosaic_photo (next.first)) break;
                }
            }

            var items = new GenericArray<ConversationItem> ();
            ConversationItem? item = null;
            Message? previous = first_message > 0
                ? (Message) message_store.get_item (first_message - 1) : before_first_message;
            for (uint i = first_message; i < count; i++) {
                var msg = (Message) message_store.get_item (i);
                bool unread_start = msg.id == first_unread_message_id;
                if (item != null && item.trailing_photos.length < MAX_PHOTOS - 1
                        && !unread_start && !msg.has_text && msg.quote_msg_id == 0
                        && (msg.quote_text ?? "").length == 0
                        && !msg.has_full_message_action && !msg.is_edited
                        && item.first.timestamp > 0 && msg.timestamp >= previous.timestamp
                        && msg.timestamp - item.first.timestamp <= MOSAIC_SECONDS
                        && MessageRow.same_day (item.first.timestamp, msg.timestamp)
                        && MessageRow.same_sender (item.first, msg)
                        && item.first.is_forwarded == msg.is_forwarded
                        && is_mosaic_photo (msg)
                        && (item.trailing_photos.length > 0 || is_mosaic_photo (item.first))) {
                    item.trailing_photos += msg;
                } else {
                    if (item != null && !unread_start)
                        item.show_time = !MessageRow.shares_time (previous, msg);
                    item = new ConversationItem (msg, previous, unread_start);
                    items.add (item);
                }
                previous = msg;
            }

            // A partial prepend stops before the next unchanged row.
            if (item != null && count < message_store.get_n_items ()) {
                var next = (Message) message_store.get_item (count);
                item.show_time = next.id == first_unread_message_id
                    || !MessageRow.shares_time (previous, next);
            }

            /* Keep unchanged items bound so history loads and updates only
               rebuild widgets where the grouping or message content changed. */
            uint new_end = items.length;
            uint first_item = 0;
            while (start < old_end && first_item < new_end
                    && items[first_item].matches ((ConversationItem) message_items.get_item (start))) {
                start++;
                first_item++;
            }
            while (old_end > start && new_end > first_item
                    && items[new_end - 1].matches ((ConversationItem) message_items.get_item (old_end - 1))) {
                old_end--;
                new_end--;
            }
            if (start == old_end && first_item == new_end) return;
            var replacements = new Object[new_end - first_item];
            for (uint i = first_item; i < new_end; i++) replacements[i - first_item] = items[i];
            message_items.splice (start, old_end - start, replacements);
        }

        private int message_item_position (int msg_id) {
            for (uint i = 0, count = message_items.get_n_items (); i < count; i++) {
                var item = (ConversationItem) message_items.get_item (i);
                if (item.contains (msg_id)) return (int) i;
            }
            return -1;
        }

        internal int[] mosaic_message_ids (int msg_id) {
            int position = message_item_position (msg_id);
            if (position < 0) return {};
            var item = (ConversationItem) message_items.get_item (position);
            if (item.trailing_photos.length == 0) return {};
            int[] ids = { item.first.id };
            foreach (var photo in item.trailing_photos) ids += photo.id;
            return ids;
        }

        private Gtk.Box build_selection_bar () {
            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            bar.add_css_class ("selection-action-bar");
            bar.margin_start = 8;
            bar.margin_end = 8;
            bar.margin_top = 8;
            bar.margin_bottom = 8;
            bar.halign = Gtk.Align.FILL;
            bar.hexpand = true;
            bar.visible = false;

            selection_delete_btn = new Gtk.Button.with_label (_("Delete…"));
            selection_delete_btn.add_css_class ("destructive-action");
            selection_delete_btn.hexpand = true;
            track_signal (selection_delete_btn,
                selection_delete_btn.clicked.connect (() => {
                confirm_delete_messages.begin (selected_message_ids ());
            }));
            bar.append (selection_delete_btn);

            selection_forward_btn = new Gtk.Button.with_label (_("Forward"));
            selection_forward_btn.hexpand = true;
            track_signal (selection_forward_btn,
                selection_forward_btn.clicked.connect (() => {
                forward_selected_messages ();
            }));
            bar.append (selection_forward_btn);

            selection_export_btn = new Gtk.Button.with_label (_("Export…"));
            selection_export_btn.hexpand = true;
            track_signal (selection_export_btn, selection_export_btn.clicked.connect (() => {
                int[] ids = selected_message_ids ();
                if (ids.length == 0) return;
                var dialog = new ConversationExportDialog (window, rpc, rpc.account_id, chat_id, ids);
                dialog.present (window);
            }));
            bar.append (selection_export_btn);

            var cancel_btn = new Gtk.Button.with_label (_("Cancel"));
            cancel_btn.hexpand = true;
            track_signal (cancel_btn, cancel_btn.clicked.connect (() => {
                end_selection_mode ();
                focus_entry ();
            }));
            bar.append (cancel_btn);

            return bar;
        }

        /* Bottom bar shown instead of the compose box while the chat is an
           unaccepted contact request: a short notice plus Block and Accept
           actions that drive the accept_chat / block_chat JSON-RPC calls. */
        private Gtk.Box build_request_bar () {
            var bar = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            bar.add_css_class ("contact-request-bar");
            bar.margin_start = 8;
            bar.margin_end = 8;
            bar.margin_top = 8;
            bar.margin_bottom = 8;
            bar.visible = false;

            request_notice = new Gtk.Label (null);
            request_notice.add_css_class ("dim-label");
            request_notice.wrap = true;
            request_notice.justify = Gtk.Justification.CENTER;
            request_notice.halign = Gtk.Align.CENTER;
            bar.append (request_notice);

            var buttons = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            buttons.halign = Gtk.Align.CENTER;

            request_block_btn = new Gtk.Button ();
            request_block_btn.add_css_class ("destructive-action");
            request_block_btn.add_css_class ("pill");
            track_signal (request_block_btn, request_block_btn.clicked.connect (() => {
                block_request.begin ();
            }));
            buttons.append (request_block_btn);

            var accept_btn = new Gtk.Button.with_label (_("Accept"));
            accept_btn.add_css_class ("suggested-action");
            accept_btn.add_css_class ("pill");
            track_signal (accept_btn, accept_btn.clicked.connect (() => {
                accept_request.begin ();
            }));
            buttons.append (accept_btn);

            bar.append (buttons);
            return bar;
        }

        /* Swap the compose box for the Accept/Block bar (or back). Called by
           the window when a chat is opened, and by accept_request once the
           request has been accepted. */
        public void set_contact_request (bool is_request, string type = "") {
            if (type.length > 0) msg_actions.chat_type = type;
            is_contact_request = is_request;
            request_block_btn.label = ChatActions.request_action (type);
            request_notice.label = type == "Group"
                ? _("Accept this group invitation to reply, or delete the request.")
                : _("Accept this chat request, or block it and keep its history.");
            sync_bottom_bars ();
        }

        private void sync_bottom_bars () {
            selection_bar.visible = selection_mode;
            request_bar.visible = !selection_mode && is_contact_request;
            compose_bar.set_send_enabled (can_send_messages);
            compose_bar.visible = !selection_mode && can_send_messages;
            read_only_notice.visible = !selection_mode && !is_contact_request && send_permission == false;
        }

        private void update_send_permission (Json.Object? chat) {
            send_permission = chat != null && json_bool (chat, "canSend");
            if (chat != null && chat.has_member ("isContactRequest"))
                set_contact_request (json_bool (chat, "isContactRequest"), json_str (chat, "chatType") ?? "");
            else
                sync_bottom_bars ();
            if (focus_after_permission && window.current_view () == this) focus_entry ();
            focus_after_permission = false;
            flush_dropped_files ();
        }

        // Apply fn to every loaded message in order.
        private void foreach_message (MessageFunc fn) {
            uint n = message_store.get_n_items ();
            for (uint i = 0; i < n; i++) {
                fn ((Message) message_store.get_item (i));
            }
        }

        private void begin_selection_mode (int initial_msg_id) {
            selection_mode = true;
            foreach_message ((msg) => {
                msg.selection_visible = true;
                msg.notify_property ("selection-visible");
                if (msg.id == initial_msg_id) {
                    msg.selected = true;
                    msg.notify_property ("selected");
                }
            });
            sync_bottom_bars ();
            update_selection_actions ();
            double top;
            var row = find_message_row (message_listview, initial_msg_id, out top);
            if (row != null) {
                changing_message_focus = true;
                row.focus_selection (initial_msg_id);
                changing_message_focus = false;
            }
        }

        private void end_selection_mode () {
            selection_mode = false;
            foreach_message ((msg) => {
                msg.selected = false;
                msg.selection_visible = false;
                msg.notify_property ("selected");
                msg.notify_property ("selection-visible");
            });
            sync_bottom_bars ();
            update_selection_actions ();
        }

        private int selected_message_count () {
            int count = 0;
            foreach_message ((msg) => { if (msg.selected) count++; });
            return count;
        }

        private int[] selected_message_ids () {
            int[] ids = {};
            foreach_message ((msg) => { if (msg.selected) ids += msg.id; });
            return ids;
        }

        private void update_selection_actions () {
            if (selection_export_btn == null) {
                return;
            }
            bool has_selection = selected_message_count () > 0;
            selection_delete_btn.sensitive = has_selection;
            selection_forward_btn.sensitive = has_selection;
            selection_export_btn.sensitive = has_selection;
        }

        private void forward_selected_messages () {
            int[] ids = selected_message_ids ();
            if (ids.length == 0) return;
            msg_actions.start_forwarding_many (ids);
            end_selection_mode ();
        }

        internal static void remove_message_ids (GLib.ListStore store, int[] ids) {
            var removed = new GenericSet<int> (direct_hash, direct_equal);
            foreach (int id in ids) removed.add (id);
            uint count = store.get_n_items ();
            uint first = count, end = 0;
            for (uint i = 0; i < count; i++) {
                if (!removed.contains (((Message) store.get_item (i)).id)) continue;
                if (first == count) first = i;
                end = i + 1;
            }
            if (first == count) return;
            // Each items_changed regroups the timeline. Notify once, preserving
            // the original objects between non-contiguous selected messages.
            Object[] kept = {};
            for (uint i = first; i < end; i++) {
                var msg = (Message) store.get_item (i);
                if (!removed.contains (msg.id)) kept += msg;
            }
            store.splice (first, end - first, kept);
        }

        // Keep the menu or selection snapshot alive through confirmation and the RPC.
        internal async void confirm_delete_messages (owned int[] ids) {
            if (ids.length == 0) return;
            var choice = yield confirm_message_deletion (window, rpc, ids);
            if (choice == DeleteChoice.CANCEL) return;
            try {
                if (choice == DeleteChoice.FOR_EVERYONE) {
                    yield rpc.delete_messages_for_all (ids);
                } else {
                    yield rpc.delete_messages (ids);
                }
                var playback = AudioPlayback.shared ();
                if (int_array_contains (ids, playback.current_message_id))
                    playback.stop ();
                remove_message_ids (message_store, ids);
                update_conversation_media_bar ();
                if (selection_mode) end_selection_mode ();
            } catch (Error e) {
                window.show_toast (_("Delete failed: ") + e.message);
            }
        }

        public void set_chat_kind (ChatKind kind) {
            if (kind == ChatKind.UNKNOWN) return;
            chat_kind = kind;
            chat_kind_loaded = true;
        }

        private async void accept_request () {
            try {
                yield rpc.accept_chat (chat_id);
                send_permission = null;
                focus_after_permission = true;
                set_contact_request (false);
                invalidate_mention_roster (true);
                window.request_reload_chats ();
            } catch (Error e) {
                window.show_toast (_("Failed to accept request: ") + e.message);
            }
        }

        private async void block_request () {
            int account_id = rpc.account_id;
            request_block_btn.sensitive = false;
            try {
                var chat = yield rpc.get_full_chat_by_id_for (account_id, chat_id);
                if (closed || rpc.account_id != account_id || chat == null
                        || !json_bool (chat, "isContactRequest")) return;
                string type = json_str (chat, "chatType") ?? "";
                string name = json_str (chat, "name") ?? _("this chat");
                bool delete_request = type == "Group";
                bool confirmed = delete_request
                    ? yield confirm_chat_deletion (window, name)
                    : yield confirm_chat_block (window, name, type == "Single");
                if (!confirmed || closed || rpc.account_id != account_id) return;
                if (delete_request) yield rpc.delete_chat (chat_id);
                else yield rpc.block_chat (chat_id);
                if (window.current_chat_id == chat_id) {
                    window.clear_chat_view ();
                }
                window.request_reload_chats ();
            } catch (Error e) {
                window.show_toast (_("Could not dismiss request: ") + e.message);
            } finally {
                request_block_btn.sensitive = true;
            }
        }

        /* ================================================================
         *  Public API (called by Window)
         * ================================================================ */

        public void on_activated (bool focus_compose = true) {
            activation_generation++;
            if (message_search_revealer.reveal_child)
                message_search.submit (message_search_entry.text, chat_id);
            unread_snapshot_pending = true;
            unread_scroll_cancelled = false;
            load_messages.begin (messages_loaded);
            if (!draft_loaded) {
                draft_loaded = true;
                draft_loading = true;
                load_draft.begin ((obj, result) => {
                    load_draft.end (result);
                    draft_loading = false;
                    flush_dropped_files ();
                });
            }
            if (focus_compose) focus_entry ();
        }

        public void on_reselected (bool focus_compose = true) {
            scroll_to_bottom ();
            if (focus_compose) focus_entry ();
        }

        private void flush_dropped_files () {
            if (draft_loading || send_permission == null) return;
            var files = attachments_waiting_for_draft;
            attachments_waiting_for_draft = null;
            if (!closed && files != null) {
                foreach (var file in files) attach_dropped_file (file);
            }
        }

        public void attach_dropped_file_path (string path) {
            attach_dropped_file (LocalFile.from_path (path));
        }

        public void attach_dropped_file (LocalFile file) {
            if (draft_loading || send_permission == null) {
                if (attachments_waiting_for_draft == null)
                    attachments_waiting_for_draft = new GenericArray<LocalFile> ();
                attachments_waiting_for_draft.add (file);
                return;
            }
            if (!validate_local_attachment (file.path)) return;
            bool temporary = file.temporary;
            attach_local_file (file.take_path (), file.name, temporary);
        }

        public bool can_accept_dropped_file () {
            return can_accept_file_attachment ();
        }

        public void focus_entry () {
            if (selection_mode) return;
            if (send_permission == null) focus_after_permission = true;
            else if (!can_send_messages) message_listview.grab_focus ();
            else compose_bar.grab_entry_focus ();
        }

        public bool has_active_compose_mode () {
            return selection_mode || (can_send_messages && compose_bar.has_active_mode ());
        }

        public bool compose_entry_has_focus () {
            if (selection_mode) return true;
            return compose_bar.entry_has_focus ();
        }

        public void cancel_active_compose_mode () {
            if (selection_mode) {
                end_selection_mode ();
                return;
            }
            if (can_send_messages) compose_bar.cancel_active_mode ();
        }

        public void type_into_entry (string text) {
            if (!selection_mode && can_send_messages) compose_bar.type_text (text);
        }

        public async void reload_messages () {
            yield load_messages (true);
        }

        public void mark_messages_stale () {
            messages_stale = true;
        }

        internal async bool handle_incoming_msg (int msg_id, IncomingMessage? incoming = null) {
            try {
                if (has_later_messages ()) {
                    mark_messages_stale ();
                    return false;
                }
                if (find_message (message_store, msg_id) != null) {
                    flush_pending_seen ();
                    return true;
                }
                var msg = incoming != null ? yield incoming.read () : yield rpc.fetch_message (msg_id);
                if (closed) return false;
                if (msg == null) {
                    mark_messages_stale ();
                    return false;
                }
                bool is_current = (window.current_chat_id == this.chat_id);
                if (is_current) msg.highlighted = true;
                msg.selection_visible = selection_mode;
                insert_message_sorted (msg);
                flush_pending_seen ();
                return true;
            } catch (Error e) {
                warning ("handle_incoming_msg: %s", e.message);
                mark_messages_stale ();
                return false;
            }
        }

        private bool can_mark_visible_seen () {
            return !closed && !unread_snapshot_pending && !loading_messages
                && goal != ViewportGoal.ANCHOR && pending_scroll_message_id == 0
                && window.is_chat_visible (chat_id);
        }

        /* Wait for layout/scrolling to settle, then inspect actual row bounds.
           ListView also realizes rows outside the viewport: loading or binding
           a message alone must never send a read receipt. */
        public void flush_pending_seen () {
            if (!can_mark_visible_seen () || seen_timer != 0) return;
            seen_timer = Timeout.add (250, () => {
                seen_timer = 0;
                if (can_mark_visible_seen ()) {
                    var ids = new GLib.Array<int> ();
                    collect_visible_seen_ids (message_listview, ids);
                    send_seen_ids (ids.data);
                }
                return Source.REMOVE;
            });
        }

        private void collect_visible_seen_ids (Gtk.Widget widget, GLib.Array<int> ids) {
            var row = widget as MessageRow;
            if (row != null) {
                foreach (int id in row.presented_message_ids) {
                    var preview = row.message_preview (id);
                    Graphene.Point point = Graphene.Point ();
                    if (!preview.get_mapped () || preview.get_height () <= 0
                            || !preview.compute_point (message_scroll, Graphene.Point (), out point)
                            || point.y + preview.get_height () <= 0
                            || point.y >= message_scroll.get_height ()) continue;
                    var msg = find_message (message_store, id);
                    if (msg != null && should_mark_message_seen (msg)
                            && !seen_in_flight.contains (id)
                            && !int_array_contains (ids.data, id)) ids.append_val (id);
                }
                return;
            }
            for (Gtk.Widget? child = widget.get_first_child ();
                    child != null; child = child.get_next_sibling ()) {
                collect_visible_seen_ids (child, ids);
            }
        }

        private static bool should_mark_message_seen (Message msg) {
            return msg.id > 0 && !msg.is_outgoing
                && (msg.state == MessageState.IN_FRESH
                    || msg.state == MessageState.IN_NOTICED);
        }

        private static bool int_array_contains (int[] ids, int needle) {
            foreach (int id in ids) {
                if (id == needle) return true;
            }
            return false;
        }

        private void send_seen_ids (int[] ids) {
            if (ids.length == 0) return;
            /* The viewport collector owns its array only until this returns;
               keep a copy for the asynchronous completion callback. */
            int[] sent_ids = ids.copy ();
            foreach (int id in sent_ids) seen_in_flight.insert (id, true);
            rpc.mark_seen_msgs.begin (sent_ids, (o, res) => {
                try {
                    rpc.mark_seen_msgs.end (res);
                    foreach (int id in sent_ids) {
                        var msg = find_message (message_store, id);
                        if (msg != null && should_mark_message_seen (msg))
                            msg.state = MessageState.IN_SEEN;
                    }
                } catch (Error e) {
                    /* non-critical */
                } finally {
                    foreach (int id in sent_ids) seen_in_flight.remove (id);
                }
            });
        }

        public void toggle_search () {
            if (close_search_if_active ()) return;
            search_return_bottom = is_near_bottom ();
            double top;
            var row = find_message_row (message_listview, 0, out top);
            search_return_id = row != null ? row.message_id : 0;
            search_return_top = top;
            message_search_revealer.reveal_child = true;
            message_search.submit (message_search_entry.text, chat_id);
            message_search_entry.grab_focus ();
        }

        public void suspend_search () {
            message_search.cancel ();
            pending_scroll_message_id = 0;
            history_generation++;
        }

        private void update_search_position () {
            if (message_search.busy) search_position.label = _("Searching…");
            else if (message_search.error_message != null) search_position.label = _("Search failed");
            else if (message_search.query == "") search_position.label = "";
            else if (message_search.ids.length == 0) search_position.label = _("No matches");
            else search_position.label = _("%d of %d").printf (search_index + 1, message_search.ids.length);
            search_position.tooltip_text = message_search.error_message;
            search_previous.sensitive = search_next.sensitive = search_index >= 0;
        }

        private void navigate_search (int direction) {
            int count = message_search.ids.length;
            if (count == 0 || message_search.busy) return;
            search_index = (search_index + direction + count) % count;
            open_search_match.begin ();
        }

        private async void open_search_match () {
            update_search_position ();
            int id = message_search.ids[search_index];
            uint token = message_search.generation;
            uint history = ++history_generation;
            pending_scroll_message_id = 0;
            try {
                var msg = yield rpc.fetch_message_for (message_search.account_id, id);
                if (closed || !message_search.is_current (token) || history != history_generation) return;
                if (msg == null || msg.chat_id != chat_id) unavailable_search_match (id);
                else jump_to_message (id);
            } catch (Error e) {
                if (!closed && message_search.is_current (token) && history == history_generation)
                    unavailable_search_match (id);
            }
        }

        /**
         * Replace a single message in the store while keeping the visible
         * scroll position unchanged. Used by reaction/edit updates that
         * resize a row but should not jump the viewport.
         */
        public void replace_message (int msg_id, Message new_msg) {
            int idx = find_message_index (message_store, msg_id);
            if (idx < 0) return;
            var old_msg = (Message) message_store.get_item (idx);
            new_msg.selection_visible = old_msg.selection_visible;
            new_msg.selected = old_msg.selected;
            preserve_full_message_state (old_msg, new_msg);

            var focused = focused_message_row ();
            if (focused != null && focused.presents_message (msg_id))
                preserve_scroll_on_focus_change ();

            Object[] replacements = { new_msg };
            message_store.splice (idx, 1, replacements);
            update_conversation_media_bar ();
        }

        /** Rebind a row after changing transient properties on its existing
         * Message object. Gtk.ListView keeps the old widget when the same
         * instance reappears at a position, so splice a fresh copy instead. */
        private void refresh_message_row (int msg_id) {
            var msg = find_message (message_store, msg_id);
            if (msg != null) replace_message (msg_id, msg.dup ());
        }

        private async void toggle_full_message (int msg_id) {
            var msg = find_message (message_store, msg_id);
            if (msg == null) return;

            if (msg.full_message_expanded) {
                msg.full_message_expanded = false;
                refresh_message_row (msg_id);
                return;
            }

            try {
                if (msg.can_download_full_message) {
                    yield rpc.download_full_message (msg_id);
                    yield load_messages (true);
                    return;
                }

                string? full_text = msg.full_message_text;
                if (full_text == null) {
                    set_full_message_loading (msg, true);
                    full_text = yield fetch_full_message_text (msg_id);
                }

                var current = find_message (message_store, msg_id);
                if (current != null) {
                    current.full_message_loading = false;
                    if (full_text != null && full_text.length > 0) {
                        current.full_message_text = full_text;
                        current.full_message_expanded = true;
                        refresh_message_row (msg_id);
                        return;
                    }
                }

                clear_full_message_loading (msg_id);
                window.show_toast (_("Full message unavailable"));
            } catch (Error e) {
                clear_full_message_loading (msg_id);
                window.show_toast (_("Full message failed: ") + e.message);
            }
        }

        private async void view_full_message (int msg_id) {
            var msg = find_message (message_store, msg_id);
            if (msg == null) return;
            try {
                string? full_text = msg.full_message_text;
                if (full_text == null) {
                    full_text = yield fetch_full_message_text (msg_id);
                }

                var current = find_message (message_store, msg_id);
                if (current != null && full_text != null
                        && full_text.length > 0) {
                    /* Cache silently. Viewing must not rebuild or otherwise
                       alter the inline bubble; Expand/Collapse owns that. */
                    current.full_message_text = full_text;
                    show_full_message_text (msg_id, full_text);
                    return;
                }

                window.show_toast (_("Full message unavailable"));
            } catch (Error e) {
                window.show_toast (_("Full message failed: ") + e.message);
            }
        }

        private async string? fetch_full_message_text (int msg_id)
                throws Error {
            var msg = find_message (message_store, msg_id);
            if (msg == null || !msg.has_html) return null;
            string? html = yield rpc.get_message_html (msg_id);
            return html != null && html.length > 0
                ? message_html_to_text (html) : null;
        }

        private void set_full_message_loading (Message msg, bool loading) {
            msg.full_message_loading = loading;
            refresh_message_row (msg.id);
        }

        private void clear_full_message_loading (int msg_id) {
            var msg = find_message (message_store, msg_id);
            if (msg == null) return;
            msg.full_message_loading = false;
            refresh_message_row (msg_id);
        }

        private static void preserve_full_message_state (Message old_msg,
                                                         Message new_msg) {
            if (old_msg.text != new_msg.text) return;
            new_msg.full_message_text = old_msg.full_message_text;
            new_msg.full_message_expanded = old_msg.full_message_expanded;
            new_msg.full_message_loading = old_msg.full_message_loading;
        }

        private void show_full_message_text (int msg_id, string full_text) {
            var msg = find_message (message_store, msg_id);
            if (msg == null) return;
            var dialog = new FullMessageDialog (window, rpc, msg_actions, msg,
                full_text, SettingsFonts.effective_size (settings));
            dialog.present (window);
        }

        public double get_scroll_value () {
            return message_scroll.vadjustment.value;
        }

        private void restore_scroll_value (double v) {
            var a = message_scroll.vadjustment;
            v = double.min (v, max_scroll_value ());
            if (Math.fabs (a.value - v) > 0.5) a.value = v;
        }

        /* GtkListView changes its anchor when a label takes focus, even if
           the user only clicked the visible part of a clipped message.
           Re-anchor at the current viewport after focus dispatch, BEFORE
           GTK paints the next frame. This correction lasts one input dispatch;
           wheel input and explicit navigation supersede it. */
        public void preserve_scroll_on_focus_change () {
            if (focus_scroll_tick != 0 || closed || goal == ViewportGoal.ANCHOR) return;
            focus_scroll_generation = goal_generation;
            focus_scroll_value = get_scroll_value ();
            focus_scroll_tick = message_listview.add_tick_callback ((widget, clock) => {
                focus_scroll_tick = 0;
                restore_scroll_after_focus ();
                return Source.REMOVE;
            });
        }

        private void restore_scroll_after_focus () {
            pointer_focus = false;
            if (closed || focus_scroll_generation != goal_generation) return;
            restore_scroll_value (goal == ViewportGoal.BOTTOM ? max_scroll_value () : focus_scroll_value);
            // Also reset a focus anchor whose allocation is pending.
            message_scroll.vadjustment.value_changed ();
        }

        public bool close_search_if_active () {
            if (!message_search_revealer.reveal_child) return false;
            message_search_revealer.reveal_child = false;
            message_search.cancel ();
            message_search_entry.text = "";
            pending_scroll_message_id = 0;
            history_generation++;
            goal_generation++;
            goal = ViewportGoal.FREE;
            if (search_return_bottom) scroll_to_bottom ();
            else if (search_return_id > 0) {
                restore_message_id = search_return_id;
                restore_message_top = search_return_top;
                jump_to_message (search_return_id);
            }
            return true;
        }

        public void scroll_to_message (int msg_id) {
            if (msg_id <= 0) return;
            close_search_if_active ();
            restore_message_id = 0;
            jump_to_message (msg_id);
        }

        private void jump_to_message (int msg_id) {
            pending_scroll_message_id = msg_id;
            history_generation++;
            goal_generation++;
            goal = ViewportGoal.FREE;
            if (loading_messages) return;
            if (scroll_to_loaded_message (msg_id)) {
                pending_scroll_message_id = 0;
                resume_pending_voice_navigation ();
            } else if (!loading_more) load_until_pending_message.begin ();
        }

        public void request_voice_navigation (int direction) {
            var item = AudioPlayback.shared ().current_item;
            if (item == null || direction == 0 || item.account_id != rpc.account_id
                    || item.chat_id != chat_id) return;
            if (find_message (message_store, item.message_id) != null) {
                play_adjacent_voice_message.begin (direction);
                return;
            }
            pending_voice_direction = direction;
            scroll_to_message (item.message_id);
        }

        private bool scroll_to_loaded_message (int msg_id) {
            int pos = message_item_position (msg_id);
            if (pos < 0) return false;
            var msg = find_message (message_store, msg_id);
            msg.highlighted = true;
            /* FOCUS lands on the target; keep on_focus_widget_changed from
               treating that as Tab entering the list. */
            last_focus_message_id = msg_id;
            bool restoring = restore_message_id == msg_id;
            changing_message_focus = true;
            message_listview.scroll_to (pos, message_search_revealer.reveal_child || restoring
                ? Gtk.ListScrollFlags.NONE : Gtk.ListScrollFlags.FOCUS, null);
            changing_message_focus = false;
            if (restoring) {
                anchor_message (msg_id, restore_message_top);
                restore_message_id = 0;
            } else if (!has_later_messages () && msg ==
                    (Message) message_store.get_item (message_store.get_n_items () - 1)) {
                /* Jumping to the last row is just going to the bottom. */
                anchor_message (msg_id, 0, true);
                scroll_down_btn.visible = false;
            } else {
                anchor_message (msg_id);
                scroll_down_btn.visible = true;
            }
            return true;
        }

        /* Explicit jumps and full model replacements need an initial row
           position after realization. Once it settles, GTK's native anchor
           owns subsequent resizing. Ordinary splices need no correction. */
        private void anchor_message (int msg_id, double wanted_top = double.MAX,
                                     bool align_bottom = false) {
            if (anchor_tick != 0) message_listview.remove_tick_callback (anchor_tick);
            goal = ViewportGoal.ANCHOR;
            uint generation = ++goal_generation;
            double want = wanted_top;
            uint stable_frames = 0;
            uint elapsed_frames = 0;
            anchor_tick = message_listview.add_tick_callback ((w, clock) => {
                if (closed || generation != goal_generation
                        || goal != ViewportGoal.ANCHOR)
                    return end_anchor ();

                double current_top;
                var row = find_message_row (
                    message_listview, msg_id, out current_top);
                bool row_in_viewport = row != null
                    && current_top + row.get_height () > 0
                    && current_top < message_scroll.get_height ();
                var preview = row != null ? row.message_preview (msg_id) : null;
                double preview_top = current_top;
                bool preview_in_viewport = row_in_viewport;
                if (preview != null && preview != row) {
                    Graphene.Point origin;
                    if (preview.compute_point (message_scroll, Graphene.Point (), out origin)) {
                        preview_top = origin.y;
                        preview_in_viewport = preview_top + preview.get_height () > 0
                            && preview_top < message_scroll.get_height ();
                    }
                }
                if (preview_in_viewport) {
                    var msg = find_message (message_store, msg_id);
                    if (msg != null && msg.highlighted) {
                        msg.highlighted = false;
                        row.highlight (msg_id);
                    }
                }
                if (row == null) {
                    /* Not realized yet (or recycled away): re-request. */
                    int position = message_item_position (msg_id);
                    if (position < 0) return end_anchor ();
                    message_listview.scroll_to (
                        position, Gtk.ListScrollFlags.NONE, null);
                    stable_frames = 0;
                } else if (align_bottom) {
                    double target = max_scroll_value ();
                    if (Math.fabs (target - message_scroll.vadjustment.value) > 0.5) {
                        restore_scroll_value (target);
                        stable_frames = 0;
                    } else stable_frames++;
                } else if (want == double.MAX) {
                    /* Tick callbacks run BEFORE layout: right after
                       scroll_to the target can still sit realized at its
                       old off-screen offset (typical when jumping within
                       already-visited history). Capturing that offset
                       would anchor the jump to the pre-jump position and
                       snap the viewport straight back. Wait until the row
                       is actually inside the viewport. */
                    if (row_in_viewport) {
                        want = preview_in_viewport ? current_top : current_top - preview_top;
                    } else {
                        int position = message_item_position (msg_id);
                        if (position < 0) return end_anchor ();
                        message_listview.scroll_to (
                            position, Gtk.ListScrollFlags.NONE, null);
                        stable_frames = 0;
                    }
                } else {
                    double value = message_scroll.vadjustment.value;
                    /* The last unread message cannot always reach the top:
                       stop at the scroll bounds instead of fighting them. */
                    double target = double.max (0, double.min (
                        max_scroll_value (), value + current_top - want));
                    if (Math.fabs (target - value) > 0.5) {
                        restore_scroll_value (target);
                        stable_frames = 0;
                    } else {
                        stable_frames++;
                    }
                }

                elapsed_frames++;
                if (stable_frames < 3 && elapsed_frames < 60)
                    return Source.CONTINUE;

                /* Layout settled (or we give up): hand the viewport back
                   to whoever the position now implies. */
                goal = is_at_bottom ()
                    ? ViewportGoal.BOTTOM : ViewportGoal.FREE;
                maybe_autoscroll ();
                scroll_down_btn.visible = goal != ViewportGoal.BOTTOM;
                flush_pending_seen ();
                return end_anchor ();
            });
        }

        /* ================================================================
         *  Message loading
         * ================================================================ */

        private async void load_messages (bool preserve_scroll = false) {
            if (closed || rpc.account_id <= 0) return;
            if (loading_messages || loading_more) {
                reload_requested = true;
                return;
            }
            loading_messages = true;
            reload_requested = false;
            uint activation = activation_generation;
            bool snapshot_unread = unread_snapshot_pending;
            unread_snapshot_pending = false;

            try {
                if (snapshot_unread) {
                    first_unread_message_id = yield rpc.get_first_unread_message_of_chat (chat_id);
                    if (closed || activation != activation_generation) return;
                } else {
                    /* Core events can request a refresh during the initial
                       unread jump. Let that layout settle before replacing
                       the model and capturing its scroll position. */
                    while (goal == ViewportGoal.ANCHOR && get_mapped ()) {
                        Timeout.add (16, load_messages.callback);
                        yield;
                        if (closed || activation != activation_generation) return;
                    }
                }
                yield load_chat_kind_if_needed ();
                yield ensure_mention_roster ();
                if (closed || activation != activation_generation) return;

                bool had_later_messages = has_later_messages ();
                uint history = history_generation;
                var ids = yield rpc.get_message_ids_for (rpc.account_id, chat_id);
                if (closed || activation != activation_generation || ids == null) return;
                if (history != history_generation) return;
                uint start = MessageHistory.initial_batch_start (ids, first_unread_message_id);
                uint end = ids.get_length ();
                int target = MessageHistory.find_id (ids, pending_scroll_message_id);
                if (target >= 0) {
                    MessageHistory.context_range (ids, (uint) target, out start, out end);
                } else if (preserve_scroll && message_store.get_n_items () > 0) {
                    var first = (Message) message_store.get_item (0);
                    var last = (Message) message_store.get_item (message_store.get_n_items () - 1);
                    int previous_start = MessageHistory.find_id (ids, first.id);
                    int previous_end = MessageHistory.find_id (ids, last.id);
                    if (previous_start >= 0) start = had_later_messages
                        ? (uint) previous_start : uint.min (start, (uint) previous_start);
                    if (had_later_messages && previous_end >= 0)
                        end = (uint) previous_end + 1;
                }
                Message? before;
                var messages = yield fetch_history_batch (ids, start, end, out before);
                if (closed || activation != activation_generation || history != history_generation) return;
                yield pinned.load_for_chat (chat_id);
                if (closed || activation != activation_generation || history != history_generation) return;
                webxdc_bar.load_for_chat.begin (chat_id);

                // Capture after the RPC work: the user may have scrolled
                // while it was in flight. Pixel offsets are estimates in a
                // virtualized list, so preserve the visible message instead.
                bool was_near_bottom = goal == ViewportGoal.BOTTOM;
                double previous_top;
                var previous_row = find_message_row (message_listview, 0, out previous_top);
                int previous_id = previous_row != null ? previous_row.message_id : 0;
                loading_chat = true;
                all_msg_ids = ids;
                before_first_message = before;
                loaded_start_index = start;
                loaded_end_index = end;
                goal_generation++;
                goal = !preserve_scroll || was_near_bottom
                    ? ViewportGoal.BOTTOM : ViewportGoal.FREE;

                message_store.splice (0, message_store.get_n_items (),
                    pinned_message_batch (messages, true));
                update_conversation_media_bar ();
                messages_loaded = true;
                messages_stale = false;
                loading_chat = false;
                if (messages.length > 0) {
                    int unread_pos = message_item_position (first_unread_message_id);
                    if (pending_scroll_message_id != 0) {
                        goal = ViewportGoal.FREE;
                    } else if (snapshot_unread && !unread_scroll_cancelled && unread_pos >= 0) {
                        /* Enter the list at the unread boundary without
                           taking focus from the composer or sidebar. IDs
                           survive GtkListView's recycling of item widgets. */
                        last_focus_message_id = first_unread_message_id;
                        message_listview.scroll_to ((uint) unread_pos, Gtk.ListScrollFlags.NONE, null);
                        /* Leave room above the message for its separator. */
                        anchor_message (first_unread_message_id, 48);
                    } else if (!preserve_scroll || was_near_bottom) {
                        scroll_to_bottom ();
                    } else {
                        if (message_item_position (previous_id) >= 0)
                            anchor_message (previous_id, previous_top);
                    }
                }

                pinned.update_bar.begin ();
                resume_pending_message_scroll ();
            } catch (Error e) {
                messages_loaded = false;
                messages_stale = true;
                if (!closed) window.show_toast (_("Failed to load messages: ") + e.message);
            } finally {
                loading_messages = false;
                if (!closed) {
                    if (reload_requested || unread_snapshot_pending)
                        load_messages.begin (messages_loaded);
                    else {
                        resume_pending_message_scroll ();
                        flush_pending_seen ();
                    }
                }
            }
        }

        private async void ensure_mention_roster () {
            if (closed || !roster_dirty || roster_loading) return;
            roster_loading = true;
            int account_id = rpc.account_id;

            /* A change received during a fetch needs a fresh snapshot. */
            while (roster_dirty && !closed && rpc.account_id == account_id) {
                roster_dirty = false;
                try {
                    yield load_mention_roster (account_id);
                } catch (Error e) {
                    if (roster_dirty) continue;
                    if (!closed && rpc.account_id == account_id && send_permission == null)
                        update_send_permission (null);
                    roster_dirty = true; // Retry on the next refresh.
                    break;
                }
            }
            roster_loading = false;
        }

        private async void load_mention_roster (int account_id) throws Error {
            var roster = new MentionRoster ();
            foreach (string key in window.self_mention_keys ()) {
                roster.add_self_key (key);
            }

            var chat = yield rpc.get_full_chat_by_id_for (account_id, chat_id);
            if (roster_dirty || closed || rpc.account_id != account_id) return;
            update_send_permission (chat);
            if (chat != null && chat.has_member ("contactIds")) {
                var ids = chat.get_array_member ("contactIds");
                for (uint i = 0; i < ids.get_length (); i++) {
                    int cid = (int) ids.get_int_element (i);
                    var cobj = yield rpc.get_contact_for (account_id, cid);
                    if (roster_dirty || closed || rpc.account_id != account_id) return;
                    if (cobj == null) continue;
                    var c = RpcParsers.parse_contact (cid, cobj);
                    /* Core names the self contact "Me"; mentions must show
                       (and resolve by) the account's configured display
                       name, which is what other clients write. */
                    string name = cid == 1
                        && MessageRow.self_display_name != null
                        && MessageRow.self_display_name.strip ().length > 0
                        ? MessageRow.self_display_name.strip ()
                        : c.display_name;
                    roster.add_member (new MentionMember (
                        cid, name, c.address, cid == 1,
                        c.profile_image));
                }
            }

            reaction_roster = roster;
            if (chat != null)
                msg_actions.chat_type = json_str (chat, "chatType") ?? "";
            msg_actions.set_reaction_roster (reaction_roster);
            /* Message text resolves mentions in every chat kind. The
               composer uses the roster to offer suggestions in groups. */
            mention_roster = roster;
            compose_bar.set_mention_roster (
                chat_kind == ChatKind.DIRECT ? null : roster);
        }

        /* Refresh the open chat independently of message loads. Inactive
           chats and chats still opening can pick it up on their next load. */
        public void invalidate_mention_roster (bool refresh = false) {
            roster_dirty = true;
            if (refresh && (mention_roster != null || messages_loaded))
                ensure_mention_roster.begin ();
        }

        private async void load_chat_kind_if_needed () {
            if (chat_kind_loaded || chat_kind != ChatKind.UNKNOWN) return;
            chat_kind_loaded = true;
            try {
                var chat = yield rpc.get_full_chat_by_id_for (
                    rpc.account_id, chat_id);
                if (chat != null) chat_kind = RpcParsers.parse_chat_kind (chat);
            } catch (Error e) {
                /* Non-critical: unknown chats simply do not match scoped
                   avatar settings until metadata is available. */
            }
        }

        private bool bubble_avatars_apply_to_this_chat () {
            switch (chat_kind) {
            case ChatKind.DIRECT:
                return settings.bubble_avatars_in_direct_chats;
            case ChatKind.GROUP:
                return true;
            default:
                return false;
            }
        }

        /* Fetch one extra message for the date separator and workspace
           header. Keeping it outside the store lets the first visible item
           keep its identity and height when GTK inserts older rows. */
        private async GLib.GenericArray<Message> fetch_history_batch (
                Json.Array history_ids, uint start, uint end, out Message? before) throws Error {
            int before_id = start > 0 ? (int) history_ids.get_int_element (start - 1) : 0;
            before = null;
            var messages = yield fetch_messages_batch (history_ids, start > 0 ? start - 1 : 0, end);
            if (messages.length > 0 && messages[0].id == before_id) {
                before = messages[0];
                messages.remove_index (0);
            }
            return messages;
        }

        private async GLib.GenericArray<Message> fetch_messages_batch (
                Json.Array history_ids, uint start, uint end) throws Error {
            uint count = end - start;
            int[] ids = new int[count];
            for (uint i = 0; i < count; i++) {
                ids[i] = (int) history_ids.get_int_element (start + i);
            }
            var result = new GLib.GenericArray<Message> ();
            foreach (var msg in yield rpc.get_parsed_messages_for (rpc.account_id, ids)) {
                if (msg.state != MessageState.OUT_DRAFT) result.add (msg);
            }
            return result;
        }

        private GLib.Object[] pinned_message_batch (GLib.GenericArray<Message> messages,
                                                     bool replacing = false) {
            var batch = new GLib.Object[messages.length];
            for (uint i = 0; i < messages.length; i++) {
                messages[i].is_pinned = pinned.is_pinned (messages[i].id);
                messages[i].selection_visible = selection_mode;
                var old_msg = replacing ? find_message (message_store, messages[i].id) : null;
                if (old_msg != null) {
                    preserve_full_message_state (old_msg, messages[i]);
                }
                batch[i] = messages[i];
            }
            return batch;
        }

        /* Prepend a batch above the loaded window in one splice (a per-row
           relayout storm otherwise), flushing pending seen state and syncing
           the media bar. */
        private void prepend_batch (GLib.GenericArray<Message> messages,
                                    uint new_start, Message? before) {
            before_first_message = before;
            loaded_start_index = new_start;
            message_store.splice (0, 0, pinned_message_batch (messages));
            flush_pending_seen ();
            update_conversation_media_bar ();
        }

        private async void load_earlier_messages () {
            if (closed || loading_messages || loading_more || all_msg_ids == null || loaded_start_index == 0) return;
            uint history = history_generation;
            loading_more = true;
            if (message_scroll.vadjustment.value == 0) set_loading_more_visible (true);

            try {
                // GtkListView can bind and measure every new row in one frame.
                const uint BATCH_SIZE = 8;
                while (loaded_start_index > 0) {
                    uint new_start = loaded_start_index > BATCH_SIZE
                        ? loaded_start_index - BATCH_SIZE : 0;
                    Message? before;
                    var messages = yield fetch_history_batch (all_msg_ids, new_start, loaded_start_index, out before);
                    if (closed || history != history_generation) break;
                    prepend_batch (messages, new_start, before);
                    // Skipped drafts and unavailable messages cannot move
                    // the adjustment to trigger another request.
                    if (messages.length > 0 || !is_near_top ()) break;
                }
            } catch (Error e) {
                if (!closed && history == history_generation)
                    window.show_toast (_("Failed to load earlier messages: ") + e.message);
            } finally {
                finish_loading_earlier ();
            }
        }

        private async void load_later_messages () {
            if (closed || loading_messages || loading_more || !has_later_messages ()) return;
            uint history = history_generation;
            loading_more = true;
            uint end = uint.min (loaded_end_index + 100, all_msg_ids.get_length ());
            try {
                var messages = yield fetch_messages_batch (all_msg_ids, loaded_end_index, end);
                if (!closed && history == history_generation) {
                    message_store.splice (message_store.get_n_items (), 0, pinned_message_batch (messages));
                    loaded_end_index = end;
                }
            } catch (Error e) {
                if (!closed && history == history_generation)
                    window.show_toast (_("Failed to load messages: ") + e.message);
            }
            finish_loading_earlier ();
        }

        /* Fetch only the context around a distant target. This keeps jumps
           constant-sized even in conversations with years of history. */
        private async void load_until_pending_message () {
            if (closed || loading_messages || loading_more || pending_scroll_message_id == 0) return;
            loading_more = true;
            set_loading_more_visible (true);
            uint history = history_generation;
            try {
                while (!closed && pending_scroll_message_id != 0) {
                    int target_id = pending_scroll_message_id;
                    history = history_generation;
                    if (find_message (message_store, target_id) != null) break;
                    var ids = yield rpc.get_message_ids_for (rpc.account_id, chat_id);
                    if (closed) break;
                    if (history != history_generation || target_id != pending_scroll_message_id) continue;
                    int target = ids != null ? MessageHistory.find_id (ids, target_id) : -1;
                    if (target < 0) {
                        unavailable_search_match (target_id);
                        break;
                    }
                    uint start, end;
                    MessageHistory.context_range (ids, (uint) target, out start, out end);
                    Message? before;
                    var messages = yield fetch_history_batch (ids, start, end, out before);
                    if (closed) break;
                    if (history != history_generation || target_id != pending_scroll_message_id) continue;
                    bool found = false;
                    foreach (var msg in messages) if (msg.id == target_id) found = true;
                    if (!found) {
                        unavailable_search_match (target_id);
                        break;
                    }
                    loading_chat = true;
                    goal_generation++;
                    goal = ViewportGoal.FREE;
                    all_msg_ids = ids;
                    before_first_message = before;
                    loaded_start_index = start;
                    loaded_end_index = end;
                    message_store.splice (0, message_store.get_n_items (), pinned_message_batch (messages, true));
                    loading_chat = false;
                    update_conversation_media_bar ();
                    break;
                }
            } catch (Error e) {
                if (!closed && history == history_generation) {
                    pending_scroll_message_id = 0;
                    window.show_toast (_("Failed to load message: ") + e.message);
                }
            }
            finish_loading_earlier ();
        }

        private void unavailable_search_match (int id) {
            pending_scroll_message_id = 0;
            pending_voice_direction = 0;
            if (message_search_revealer.reveal_child) {
                int[] remaining = {};
                foreach (int match in message_search.ids) if (match != id) remaining += match;
                message_search.ids = remaining;
                search_index = int.min (search_index, remaining.length - 1);
                update_search_position ();
            }
            window.show_toast (_("Message is no longer available"));
        }

        /* Find a row by ID, or the top visible row when message_id is zero. */
        private MessageRow? find_message_row (Gtk.Widget widget,
                                              int message_id,
                                              out double top) {
            top = double.MAX;
            var row = widget as MessageRow;
            if (row != null) {
                /* ListView keeps unmapped rows in its recycling pool. Their
                   old coordinates cannot confirm that a jump reached its
                   target, nor serve as a viewport-restoration anchor. */
                if (!row.get_mapped () || row.get_height () <= 0) return null;
                Graphene.Point point = Graphene.Point ();
                if ((message_id != 0 && !row.presents_message (message_id))
                        || !row.compute_point (message_scroll,
                            Graphene.Point () { x = 0, y = 0 }, out point))
                    return null;
                top = point.y;
                bool visible = top + row.get_height () > 0
                    && top < message_scroll.get_height ();
                return (message_id != 0 || visible) ? row : null;
            }

            MessageRow? result = null;
            for (Gtk.Widget? child = widget.get_first_child ();
                    child != null; child = child.get_next_sibling ()) {
                double child_top;
                var found = find_message_row (child, message_id, out child_top);
                if (found != null && child_top < top) {
                    result = found;
                    top = child_top;
                    if (message_id != 0) break;
                }
            }
            return result;
        }

        private void finish_loading_earlier (bool resume_pending = true) {
            loading_more = false;
            if (closed) return;
            if (loading_more_spinner.spinning) set_loading_more_visible (false);
            if (goal == ViewportGoal.FREE) {
                goal = is_at_bottom ()
                    ? ViewportGoal.BOTTOM : ViewportGoal.FREE;
            }
            scroll_down_btn.visible = !is_near_bottom ();
            update_date_pill ();
            if (resume_pending) resume_pending_message_scroll ();
            if (reload_requested && !loading_more) load_messages.begin (true);
        }

        private void resume_pending_message_scroll () {
            if (closed || loading_messages || pending_scroll_message_id == 0) return;
            if (scroll_to_loaded_message (pending_scroll_message_id)) {
                pending_scroll_message_id = 0;
                resume_pending_voice_navigation ();
            } else if (!loading_more && all_msg_ids != null) {
                load_until_pending_message.begin ();
            }
        }

        private void resume_pending_voice_navigation () {
            if (pending_voice_direction == 0) return;
            int direction = pending_voice_direction;
            pending_voice_direction = 0;
            var item = AudioPlayback.shared ().current_item;
            if (item != null && item.account_id == rpc.account_id
                    && item.chat_id == chat_id)
                play_adjacent_voice_message.begin (direction);
        }

        /* Toggle the top "Loading…" pill while older messages are fetched.
           Spinning is tied to visibility so the animation only runs when shown. */
        private void set_loading_more_visible (bool visible) {
            loading_more_spinner.visible = visible;
            loading_more_spinner.spinning = visible;
            if (visible) {
                loading_pill_label.label = _("Loading…");
            }
            loading_more_revealer.reveal_child = visible;
        }

        /* ================================================================
         *  Scroll helpers
         * ================================================================ */

        /** Update the floating date pill to show the date of the first
            visible message, or hide it when at the bottom. */
        private void update_date_pill () {
            if (goal == ViewportGoal.BOTTOM
                    || message_store.get_n_items () == 0) {
                loading_more_revealer.reveal_child = false;
                return;
            }

            // Prefetch quietly. Only replace the date if the user catches
            // up to the beginning of the loaded history.
            if (loading_more && message_scroll.vadjustment.value == 0) {
                set_loading_more_visible (true);
                return;
            }

            // Include the row's padding and separators. Keep the date
            // steady if the pointer falls in a gap during layout.
            var w = message_listview.pick (
                message_listview.get_width () / 2, 5, Gtk.PickFlags.DEFAULT);
            var item = message_list_item_of (w);
            var row = item != null ? find_message_row_in (item) : null;
            if (row == null) return;

            loading_more_spinner.spinning = false;
            loading_more_spinner.visible = false;
            loading_pill_label.label = format_date_label (row.timestamp);
            loading_more_revealer.reveal_child = true;
        }

        private bool has_later_messages () {
            return all_msg_ids != null && loaded_end_index < all_msg_ids.get_length ();
        }

        private bool is_near_bottom () {
            return !has_later_messages () && at_loaded_bottom ();
        }

        private bool is_at_bottom () {
            return !has_later_messages ()
                && max_scroll_value () - message_scroll.vadjustment.value <= 1;
        }

        private bool at_loaded_bottom () {
            var adj = message_scroll.vadjustment;
            if (adj.upper <= adj.page_size) return true;
            return (adj.upper - adj.value - adj.page_size) < 80;
        }

        private bool is_near_top () {
            var adj = message_scroll.vadjustment;
            // Leave room for scrolling while the next batch is in flight.
            return adj.value < adj.page_size * 1.5;
        }

        private double max_scroll_value () {
            var adj = message_scroll.vadjustment;
            double value = adj.upper - adj.page_size;
            return value > 0 ? value : 0;
        }

        private void maybe_autoscroll () {
            if (goal != ViewportGoal.BOTTOM || bottom_scroll_idle != 0) return;
            /* Bounds notifications run inside ListView allocation while its
               adjustment handler is blocked. Set the bottom outside allocation
               so GTK records the new anchor, including for a tall last row. */
            bottom_scroll_idle = Idle.add (() => {
                bottom_scroll_idle = 0;
                if (!closed && goal == ViewportGoal.BOTTOM)
                    restore_scroll_value (max_scroll_value ());
                return Source.REMOVE;
            });
        }

        public void scroll_to_bottom () {
            if (has_later_messages ()) {
                jump_to_message ((int) all_msg_ids.get_int_element (all_msg_ids.get_length () - 1));
                return;
            }
            goal_generation++;
            goal = ViewportGoal.BOTTOM;
            uint n = message_items.get_n_items ();
            if (n > 0) {
                message_listview.scroll_to (n - 1, Gtk.ListScrollFlags.NONE, null);
            }
            maybe_autoscroll ();
        }

        private void insert_message_sorted (Message msg) {
            // A reload can install this ID while the individual fetch yields.
            // Keep the bound object and its selection and playback state.
            if (find_message (message_store, msg.id) != null) return;
            int count = (int) message_store.get_n_items ();
            if (count > 0) {
                var last = (Message) message_store.get_item (count - 1);
                if (msg.timestamp > last.timestamp ||
                    (msg.timestamp == last.timestamp && msg.id >= last.id)) {
                    message_store.append (msg);
                    update_conversation_media_bar ();
                    return;
                }
            }
            for (uint i = 0; i < message_store.get_n_items (); i++) {
                var m = (Message) message_store.get_item (i);
                if (m.timestamp > msg.timestamp ||
                    (m.timestamp == msg.timestamp && m.id > msg.id)) {
                    message_store.insert ((int) i, msg);
                    update_conversation_media_bar ();
                    return;
                }
            }
            message_store.append (msg);
            update_conversation_media_bar ();
        }

        /** "Save to disk" from the apps bar context menu. */
        private async void save_webxdc_from_bar (int msg_id) {
            var msg = find_message (message_store, msg_id);
            if (msg == null) {
                try {
                    msg = yield rpc.fetch_message (msg_id);
                } catch (Error e) {
                    window.show_toast (_("Failed to load app: ") + e.message);
                    return;
                }
            }
            if (msg == null || msg.file_path == null
                || msg.file_path.length == 0) {
                window.show_toast (_("The app file is not downloaded"));
                return;
            }
            yield window.save_attachment (msg.file_path, msg.file_name);
        }

        /* ================================================================
         *  Sending & attachments
         * ================================================================ */

        /* One preview per pasted link, fetched concurrently; each lands
           in the composer as its own image attachment as soon as it is
           ready, or is dropped if the composer moved on meanwhile. */
        private void on_link_previews_requested (string[] urls, uint generation) {
            foreach (string url in urls)
                fetch_link_preview (url, generation);
        }

        /* Keep each URL in its own async call frame so its completion cannot
           accidentally be associated with another concurrent preview. */
        private void fetch_link_preview (string url, uint generation) {
            Link.thumbnail.begin (rpc, url, settings.clean_pasted_links,
                (obj, res) => {
                    var preview = Link.thumbnail.end (res);
                    if (preview == null) return;
                    if (!compose_bar.add_link_preview (generation, url, preview.image_path,
                            preview.file_name, preview.title, preview.description))
                        GLib.FileUtils.unlink (preview.image_path);
                });
        }

        private void on_send_message (string text, string? file_path,
                                      string? file_name, int quote_msg_id,
                                      string? view_type, bool temporary) {
            queue_composed_message (new PendingSend (
                text, file_path, file_name, quote_msg_id, view_type, temporary));
        }

        /* `text` carries the transcription when the composer attached one to
           the recording; the message still goes out as a Voice message. */
        private void on_send_voice_message (string file_path, string text,
                                            int quote_msg_id, bool temporary) {
            queue_composed_message (new PendingSend (text, file_path,
                ComposeBar.VOICE_FILE_NAME, quote_msg_id, "Voice", temporary));
        }

        /* Polls and apps are sent separately and leave the draft intact. */
        private void queue_composed_message (PendingSend job) {
            if (!can_send_messages) return;
            discard_pending_draft_save ();
            job.draft_revision = ++draft_revision;
            queue_send (job);
        }

        internal void post_webxdc (Message app) {
            queue_send (new PendingSend ("", app.file_path, app.file_name, 0, "Webxdc"));
        }

        private void on_send_poll (PollDraft draft, int quote_msg_id) {
            var job = new PendingSend ("", null, null, quote_msg_id);
            job.poll = draft;
            queue_send (job);
        }

        private void queue_send (PendingSend job) {
            if (!can_send_messages) return;
            job.account_id = rpc.account_id;
            send_queue.push_tail (job);
            process_send_queue.begin ();
        }

        private async void process_send_queue () {
            if (sending_queue) return;
            sending_queue = true;
            while (!send_queue.is_empty ()) {
                yield do_send (send_queue.pop_head ());
            }
            sending_queue = false;
        }

        private async void do_send (PendingSend job) {
            int msg_id;
            while (true) {
                try {
                    if (job.poll != null) {
                        msg_id = yield PollSession.send_new (rpc, job.account_id, chat_id,
                            job.poll, job.quote_msg_id);
                    } else {
                        msg_id = yield rpc.send_msg_for (job.account_id, chat_id,
                            job.text.length > 0 ? job.text : null, job.file_path,
                            job.file_name, job.quote_msg_id, job.view_type);
                    }
                    if (msg_id <= 0) throw new IOError.FAILED (_("No message ID returned"));
                    break;
                } catch (Error e) {
                    // Poll creation can fail after posting the app. Never retry it here.
                    if (job.draft_revision == 0) {
                        window.show_toast (_("Send failed: ") + e.message);
                        return;
                    }
                    var dialog = new Adw.AlertDialog (_("Send failed"),
                        (job.file_name ?? Markdown.preview (job.text, 3, 240)) + "\n\n" + e.message);
                    dialog.can_close = false;
                    dialog.add_response ("discard", _("Discard"));
                    dialog.set_response_appearance ("discard", Adw.ResponseAppearance.DESTRUCTIVE);
                    dialog.add_response ("retry", _("Retry"));
                    string response = yield dialog.choose (window, null);
                    dialog.force_close ();
                    if (response == "retry") continue;
                    if (response != "discard") return;
                    msg_id = 0;
                    break;
                }
            }

            if (job.owns_file && job.file_path != null)
                FileUtils.unlink (job.file_path);
            if (closed || job.account_id != rpc.account_id) return;
            // Another edit or attachment may already own the chat draft.
            if (job.draft_revision != 0 && job.draft_revision == draft_revision)
                remove_draft.begin ();
            if (msg_id == 0) return;

            // Core already accepted the send. A readback failure must not resend it.
            try {
                var msg = yield rpc.fetch_message_for (job.account_id, msg_id);
                if (closed || job.account_id != rpc.account_id) return;
                if (msg == null) {
                    reload_messages.begin ();
                    return;
                }
                msg.selection_visible = selection_mode;
                if (has_later_messages ()) jump_to_message (msg_id);
                else {
                    insert_message_sorted (msg);
                    scroll_to_bottom ();
                }
            } catch (Error e) {
                if (!closed && job.account_id == rpc.account_id) reload_messages.begin ();
            }
        }

        private void on_draft_changed (string text, string? file_path,
                                       string? file_name, int quote_msg_id,
                                       bool voice) {
            draft_revision++;
            if (closed || !draft_rpc_available || rpc.account_id <= 0) return;
            cancel_pending_draft_timer ();
            draft_save_pending = true;
            pending_draft_text = text;
            pending_draft_file_path = file_path;
            pending_draft_file_name = file_name;
            pending_draft_quote_msg_id = quote_msg_id;
            pending_draft_voice = voice;
            draft_save_timer = Timeout.add (600, () => {
                draft_save_timer = 0;
                flush_pending_draft_save ();
                return Source.REMOVE;
            });
        }

        private void cancel_pending_draft_timer () {
            if (draft_save_timer == 0) return;
            Source.remove (draft_save_timer);
            draft_save_timer = 0;
        }

        private void clear_pending_draft_snapshot () {
            draft_save_pending = false;
            pending_draft_text = "";
            pending_draft_file_path = null;
            pending_draft_file_name = null;
            pending_draft_quote_msg_id = 0;
            pending_draft_voice = false;
        }

        private void discard_pending_draft_save () {
            cancel_pending_draft_timer ();
            clear_pending_draft_snapshot ();
        }

        private void flush_pending_draft_save () {
            cancel_pending_draft_timer ();
            if (!draft_save_pending) return;

            // Keep the snapshot until Core confirms this revision. The RPC
            // holds a weak view reference so eviction never waits on the server.
            draft_save_pending = false;
            draft_saves_in_flight++;
            start_detached_draft_save (this, draft_revision, pending_draft_text,
                pending_draft_file_path, pending_draft_file_name,
                pending_draft_quote_msg_id, pending_draft_voice);
        }

        public async void prepare_for_backup () throws Error {
            while (true) {
                cancel_pending_draft_timer ();
                if (draft_saves_in_flight > 0) {
                    ulong handler = draft_saves_finished.connect (() => {
                        prepare_for_backup.callback ();
                    });
                    yield;
                    disconnect (handler);
                    continue;
                }
                if (!draft_rpc_available && compose_bar.has_unsent_content ())
                    throw new IOError.NOT_SUPPORTED (_("Save or send your draft before backing up with this Chatmail Core version"));
                if (!draft_save_pending) return;
                uint revision = draft_revision;
                var result = yield save_draft_snapshot (rpc, chat_id, pending_draft_text,
                    pending_draft_file_path, pending_draft_file_name,
                    pending_draft_quote_msg_id, pending_draft_voice);
                if (revision != draft_revision) continue;
                if (result != DraftSaveResult.SAVED)
                    throw new IOError.FAILED (_("Could not save a draft. Your conversation has been kept open; try again before backing up."));
                clear_pending_draft_snapshot ();
                return;
            }
        }

        private async void load_draft () {
            if (!draft_rpc_available || rpc.account_id <= 0) return;
            try {
                var draft = yield rpc.get_draft (chat_id);
                if (draft == null || compose_bar.has_unsent_content ()) return;
                compose_bar.restore_draft (draft);
            } catch (Error e) {
                draft_rpc_available = !is_missing_draft_rpc (e);
                if (draft_rpc_available) warning ("load_draft: %s", e.message);
            }
        }

        private static void start_detached_draft_save (
                ConversationView target, uint revision, string text, string? file_path,
                string? file_name, int quote_msg_id, bool voice) {
            WeakRef view_ref = WeakRef (target);
            save_draft_snapshot.begin (target.rpc, target.chat_id,
                text, file_path, file_name, quote_msg_id,
                voice, (obj, result) => {
                    var outcome = save_draft_snapshot.end (result);
                    var view = view_ref.get () as ConversationView;
                    if (view == null) return;
                    if (!view.closed && view.draft_revision == revision) {
                        view.draft_rpc_available = outcome != DraftSaveResult.UNAVAILABLE;
                        if (outcome == DraftSaveResult.SAVED) {
                            view.clear_pending_draft_snapshot ();
                            view.window.request_reload_chats ();
                        } else {
                            view.draft_save_pending = true;
                        }
                    }
                    if (--view.draft_saves_in_flight == 0) view.draft_saves_finished ();
                });
        }

        private static async DraftSaveResult save_draft_snapshot (
                RpcClient rpc, int chat_id, string text,
                string? file_path, string? file_name, int quote_msg_id,
                bool voice) {
            if (rpc.account_id <= 0) return DraftSaveResult.FAILED;
            try {
                bool has_text = text.length > 0;
                bool has_file = file_path != null && file_path.length > 0;
                bool has_quote = quote_msg_id > 0;
                if (!has_text && !has_file && !has_quote) {
                    yield rpc.remove_draft (chat_id);
                } else {
                    // Own the inferred type through the call. With a nested
                    // conditional valac frees it before set_draft copies it.
                    string? view_type = null;
                    if (has_file) {
                        if (voice) view_type = "Voice";
                        else view_type = AttachmentTypes.infer_outgoing_view_type (file_path, file_name);
                    }
                    yield rpc.set_draft (chat_id,
                        has_text ? text : null,
                        has_file ? file_path : null,
                        has_file ? file_name : null,
                        quote_msg_id, view_type);
                }
                return DraftSaveResult.SAVED;
            } catch (Error e) {
                bool available = !is_missing_draft_rpc (e);
                if (available) warning ("save_draft: %s", e.message);
                return available
                    ? DraftSaveResult.FAILED
                    : DraftSaveResult.UNAVAILABLE;
            }
        }

        private async void remove_draft () {
            if (!draft_rpc_available || rpc.account_id <= 0) return;
            try {
                yield rpc.remove_draft (chat_id);
                window.request_reload_chats ();
            } catch (Error e) {
                draft_rpc_available = !is_missing_draft_rpc (e);
                if (draft_rpc_available) warning ("remove_draft: %s", e.message);
            }
        }

        private static bool is_missing_draft_rpc (Error e) {
            string msg = e.message.down ();
            return "method not found" in msg
                || "procedure not found" in msg
                || "unknown method" in msg;
        }

        internal bool can_accept_file_attachment () {
            return can_send_messages && !selection_mode &&
                compose_bar.can_accept_attachment ();
        }

        private bool validate_local_attachment (string path) {
            if (!can_accept_file_attachment ()) {
                window.show_toast (_("Attach failed: cannot attach here"));
                return false;
            }
            if (path.strip ().length == 0 ||
                !GLib.FileUtils.test (path, GLib.FileTest.EXISTS)) {
                window.show_toast (_("Attach failed: file not found"));
                return false;
            }
            return true;
        }

        private void attach_local_file (string path, string name, bool temporary) {
            compose_bar.set_pending_attachment (path, name, temporary);
            compose_bar.grab_entry_focus ();
        }

        private void install_file_drop_target () {
            file_drop_target = new FileDropTarget (this);
            track_signal (file_drop_target, file_drop_target.accept.connect (
                can_accept_file_attachment));
            track_signal (file_drop_target, file_drop_target.dropped.connect (
                attach_dropped_file));
            track_signal (file_drop_target, file_drop_target.failed.connect ((message) => {
                window.show_toast (_("Attach failed: ") + message);
            }));
        }

        /* GTK moves the focus into the list on its first item (or, tabbing
           backwards, into the last row's text). In a conversation the first
           item is the oldest loaded message, so the view jumped to the top:
           the bug that once made the rows non-focusable. When the focus
           enters the list, land on the unread boundary or the row the user
           subsequently focused if still on screen, else on the bottom-most
           visible row. A pointer press (clicking a message's text to select
           it) and a programmatic
           jump (scroll_to with FOCUS) keep their own target. Moves inside
           the list are never touched: Up/Down must be free to focus a row
           GTK has not mapped yet. */
        private void on_focus_widget_changed () {
            if (closed) return;
            var focus = window.focus_widget;
            var item = message_list_item_of (focus);
            bool entering = item != null && !focus_in_message_list;
            focus_in_message_list = item != null;
            if (item == null) return;
            if (entering && !pointer_focus && !changing_message_focus) {
                var target = entry_item ();
                if (target != null && target != focus) {
                    /* The nested notification records the new row. */
                    target.grab_focus ();
                    return;
                }
            }
            var focused_row = find_message_row_in (item);
            if (focused_row != null) last_focus_message_id = focused_row.message_id_at (focus);
            if (selection_mode && focus == item) {
                var row = find_message_row_in (item);
                if (row != null) row.focus_selection ();
            }
        }

        /* The list item (direct child of the list view) on the ancestry of
           `w`, or null when `w` is outside the list. Popovers are parented
           to the list view but count as outside. */
        private Gtk.Widget? message_list_item_of (Gtk.Widget? w) {
            Gtk.Widget? item = null;
            for (var a = w; a != null; a = a.get_parent ()) {
                if (a is Gtk.Popover) return null;
                if (a == message_listview) return item;
                item = a;
            }
            return null;
        }

        /* Item widgets GTK keeps pooled for reuse are unmapped and carry
           stale bounds, so mapped-and-visible is checked first. */
        private bool item_on_screen (Gtk.Widget item, out float y) {
            y = 0;
            if (!item.get_mapped () || !item.get_child_visible ()) return false;
            Graphene.Rect bounds;
            if (!item.compute_bounds (message_listview, out bounds)) return false;
            if (bounds.size.height <= 0) return false;
            y = bounds.origin.y;
            return bounds.origin.y + bounds.size.height > 0 &&
                   bounds.origin.y < message_listview.get_height ();
        }

        /* Where the keyboard focus should land when it enters the list. */
        private Gtk.Widget? entry_item () {
            float y;
            Gtk.Widget? best = null;
            float best_y = -1;
            for (var c = message_listview.get_first_child (); c != null;
                 c = c.get_next_sibling ()) {
                if (!item_on_screen (c, out y)) continue;
                var row = find_message_row_in (c);
                if (row != null && row.presents_message (last_focus_message_id)) return c;
                if (y > best_y) {
                    best = c;
                    best_y = y;
                }
            }
            return best;
        }

        /* A reload replaces every row and a deletion drops one, and GTK
           then parks the keyboard focus on the first (oldest) row. Runs
           while the focused row is still bound to its message and the
           row tree still holds the old order: remember the message
           and its neighbour above, then, once the list view has reacted,
           put the focus back on whichever of the two survived (#57). */
        private void keep_focus_after_removal () {
            var row = focused_message_row ();
            if (row == null) return;
            int id = row.message_id_at (window.focus_widget);
            /* The models are mid-update, so the neighbour comes from the
               widget tree, whose children keep the item order. */
            var above = message_list_item_of (row)?.get_prev_sibling ();
            var above_row = above != null ? find_message_row_in (above) : null;
            int neighbour_id = above_row != null ? above_row.message_id : 0;
            uint generation = goal_generation;
            Idle.add (() => {
                if (closed || generation != goal_generation) return Source.REMOVE;
                int pos = message_item_position (id);
                if (pos < 0) pos = message_item_position (neighbour_id);
                var current = focused_message_row ();
                var target = pos >= 0 ? (ConversationItem) message_items.get_item (pos) : null;
                if (target == null || (current != null && target.contains (current.message_id))) {
                    return Source.REMOVE;
                }
                changing_message_focus = true;
                message_listview.scroll_to (pos, Gtk.ListScrollFlags.FOCUS, null);
                changing_message_focus = false;
                return Source.REMOVE;
            }, Priority.HIGH);
        }

        /* The message row holding the keyboard focus, whether the focus
           sits on the row's list item or on one of its children. */
        private MessageRow? focused_message_row () {
            var root = get_root ();
            var f = root != null ? root.get_focus () : null;
            if (f == null || !f.is_ancestor (message_listview)) return null;
            for (var w = f; w != null && w != message_listview; w = w.get_parent ()) {
                if (w is MessageRow) return (MessageRow) w;
            }
            return find_message_row_in (f);
        }

        private static MessageRow? find_message_row_in (Gtk.Widget w) {
            for (var c = w.get_first_child (); c != null; c = c.get_next_sibling ()) {
                if (c is MessageRow) return (MessageRow) c;
                var inner = find_message_row_in (c);
                if (inner != null) return inner;
            }
            return null;
        }

        private MessageRow? pick_message_row (double x, double y, out int id) {
            var picked = message_listview.pick (x, y, Gtk.PickFlags.DEFAULT);
            var w = picked;
            while (w != null && !(w is MessageRow)) {
                w = w.get_parent ();
            }
            var row = w as MessageRow;
            id = row != null ? row.message_id_at (picked) : 0;
            return row;
        }

        /* True when any widget between the picked one and its MessageRow
           ancestor (exclusive) satisfies test. */
        private bool pick_ancestor_matches (double x, double y, WidgetTest test) {
            var w = message_listview.pick (x, y, Gtk.PickFlags.DEFAULT);
            while (w != null && !(w is MessageRow)) {
                if (test (w)) return true;
                w = w.get_parent ();
            }
            return false;
        }

        /* True when the pointer sits over a selectable text label (the
           message body). There the I-beam cursor invites text selection,
           so a double click should select a word rather than fire the
           reply/react action. */
        private bool pointer_on_selectable_text (double x, double y) {
            return pick_ancestor_matches (x, y, (w) => {
                var lbl = w as Gtk.Label;
                return lbl != null && lbl.selectable;
            });
        }

        private bool pointer_on_message_bubble (double x, double y) {
            var w = message_listview.pick (x, y, Gtk.PickFlags.DEFAULT);
            return w != null && w.has_css_class ("message-bubble");
        }

        /* True when the pointer sits over the inline audio player. Its own
           play/pause button drives playback, so the press must reach it rather
           than triggering the row action or arming a double-click reaction. */
        private bool pointer_on_audio (double x, double y) {
            return pick_ancestor_matches (x, y, (w) => w is AudioPlayer);
        }

        /* True when the picked widget or an ancestor inside the row carries
           one of the given CSS classes. */
        private bool pointer_on_css (double x, double y, string[] classes) {
            return pick_ancestor_matches (x, y, (w) => {
                foreach (unowned string cls in classes) {
                    if (w.has_css_class (cls)) return true;
                }
                return false;
            });
        }

        private bool should_activate_message_at_pointer (
                Message msg, bool pointer_on_media) {
            if (msg.is_image_file () || msg.is_video_file ()) {
                return pointer_on_media;
            }
            return true;
        }

        private void on_message_activated (Message msg) {
            if (!msg.has_file) return;
            if (msg.is_webxdc ()) {
                window.prompt_webxdc_app.begin (window, rpc, msg);
                return;
            }
            if (!msg.has_local_file) {
                if ((msg.is_video_file () || msg.is_vcard ()) && msg.can_download_full_message) {
                    toggle_full_message.begin (msg.id);
                    return;
                }
                if (msg.is_downloading_full_message) return;
                window.show_toast (_("File not available"));
                return;
            }
            if (msg.is_vcard ()) {
                VcardDialog.open_file.begin (window, rpc, rpc.account_id,
                    File.new_for_path (msg.file_path));
            } else if (msg.is_video_sticker_file ()) {
                window.show_video (msg.file_path, msg.file_name);
            } else if (msg.is_image_file ()) {
                string[] paths;
                int start;
                collect_image_paths (msg.file_path, out paths, out start);
                window.show_image_list (paths, start, msg.is_tgs_sticker_file ());
                extend_image_list.begin (msg.file_path);
            } else if (msg.is_video_file ()) {
                window.show_video (msg.file_path, msg.file_name);
            } else if (msg.is_audio_file ()) {
                /* Audio plays inline via its own play/pause button. */
            } else if (msg.is_text_preview_file ()) {
                preview_text_attachment (msg);
            } else {
                window.save_attachment.begin (msg.file_path, msg.file_name);
            }
        }

        /* A Gtk.Label renders the whole buffer at once, so cap inline
           previews and fall back to the save flow for anything larger. */
        private const size_t TEXT_PREVIEW_MAX_BYTES = 1024 * 1024;

        private void preview_text_attachment (Message msg) {
            string path = msg.file_path;
            string content;
            size_t length;
            try {
                FileUtils.get_contents (path, out content, out length);
            } catch (Error e) {
                window.show_toast (_("Preview failed: ") + e.message);
                return;
            }
            if (length > TEXT_PREVIEW_MAX_BYTES) {
                window.save_attachment.begin (path, msg.file_name);
                return;
            }
            if (!content.validate ()) content = content.make_valid ();
            if (msg.is_html_file ()) content = message_html_to_text (content);
            if (content.strip ().length == 0) {
                window.show_toast (_("File is empty"));
                return;
            }
            var dialog = new FullMessageDialog.for_file (window,
                msg.display_file_name (), content,
                SettingsFonts.effective_size (settings), msg.is_markdown_file ());
            dialog.present (window);
        }

        private void collect_image_paths (string current_path,
                                          out string[] paths,
                                          out int start_index) {
            var list = new GLib.GenericArray<string> ();
            int found = -1;
            uint n = message_store.get_n_items ();
            for (uint i = 0; i < n; i++) {
                var m = (Message) message_store.get_item (i);
                if (m == null) continue;
                if (!m.has_local_file || !m.is_image_file ()) continue;
                if (m.file_path == current_path) found = (int) list.length;
                list.add (m.file_path);
            }
            paths = list.steal ();
            start_index = found >= 0 ? found : 0;
        }

        /* Types matching the gallery's Images tab; the client-side filter
           below matches collect_image_paths so both lists agree. */
        private const string[] CHAT_IMAGE_TYPES = { "Sticker", "Gif", "Image" };
        private const int IMAGE_LIST_CHUNK = 50;

        /**
         * The viewer opens instantly on the rows the conversation has
         * loaded so far, which stops at the oldest fetched message. Fetch
         * the chat's whole image list (a metadata-only core query, like the
         * gallery does) and hand it to the viewer so prev/next reach every
         * picture in the chat, not just the loaded window.
         */
        private async void extend_image_list (string current_path) {
            Message[] all = {};
            try {
                var ids = yield rpc.get_chat_media (chat_id, CHAT_IMAGE_TYPES);
                if (closed || window.image_viewer_path () != current_path) return;
                for (int off = 0; off < ids.length; off += IMAGE_LIST_CHUNK) {
                    int len = int.min (IMAGE_LIST_CHUNK, ids.length - off);
                    var msgs = yield rpc.get_parsed_messages (ids[off : off + len]);
                    if (closed || window.image_viewer_path () != current_path) return;
                    foreach (var m in msgs) all += m;
                }
            } catch (Error e) {
                debug ("chat image list: %s", e.message);
                return;
            }
            var list = new GLib.GenericArray<string> ();
            foreach (var m in all) {
                if (!m.has_local_file || !m.is_image_file ()) continue;
                list.add (m.file_path);
            }
            if (list.length == 0) return;
            window.replace_image_list (list.steal (), current_path);
        }

        /**
         * End every relationship that can outlive the GtkStack entry. This is
         * intentionally explicit: waiting for dispose would deadlock on the
         * signal cycles that close() is responsible for breaking.
         */
        public void close () {
            if (closed) return;
            closed = true;
            if (focus_scroll_tick != 0) message_listview.remove_tick_callback (focus_scroll_tick);
            if (bottom_scroll_idle != 0) Source.remove (bottom_scroll_idle);
            focus_scroll_tick = bottom_scroll_idle = 0;
            message_search.cancel ();
            history_generation++;
            activation_generation++;
            if (seen_timer != 0) {
                Source.remove (seen_timer);
                seen_timer = 0;
            }

            flush_pending_draft_save ();
            goal_generation++;
            pending_scroll_message_id = 0;
            pending_voice_direction = 0;
            loading_more = false;

            if (anchor_tick != 0) message_listview.remove_tick_callback (anchor_tick);
            anchor_tick = 0;

            for (uint i = 0; i < signal_handlers.length; i++) {
                signal_handlers[i].disconnect_handler ();
            }
            if (signal_handlers.length > 0)
                signal_handlers.remove_range (0, signal_handlers.length);

            var playback = AudioPlayback.shared ();
            if (playback_message_handler != 0) {
                playback.disconnect (playback_message_handler);
                playback_message_handler = 0;
            }
            if (playback_finished_handler != 0) {
                playback.disconnect (playback_finished_handler);
                playback_finished_handler = 0;
            }

            webxdc_bar.close ();
            compose_bar.close ();

            /* Detach the virtualized rows before clearing the store. This
               immediately releases row widgets, textures, and messages even
               if an already-running async RPC briefly keeps this view alive. */
            message_listview.set_model (null);
            message_listview.set_factory (null);
            message_items.remove_all ();
            message_store.remove_all ();
            all_msg_ids = null;
            before_first_message = null;
            mention_roster = null;
            reaction_roster = null;
            msg_actions.set_reaction_roster (null);
            compose_bar.set_mention_roster (null);
        }

        public override void dispose () {
            close ();
            base.dispose ();
        }
    }
}
