namespace Dc {

    // Keep anchor ranges in the same UTF-8 byte coordinates as Pango.
    // The displayed text can differ from the URI (mentions, escaped '&').
    internal class MessageLinks : Object {
        private struct Anchor {
            int start;
            int end;
            string uri;
        }

        private Anchor[] anchors = {};
        private int offset;

        private MessageLinks (string markup) throws MarkupError {
            MarkupParser parser = {};
            parser.start_element = (ctx, name, keys, values) => {
                if (name != "a") return;
                unowned var links = (MessageLinks) ctx.get_user_data ();
                for (int i = 0; keys[i] != null; i++) {
                    if (keys[i] == "href") {
                        links.anchors += Anchor () { start = links.offset, uri = values[i] };
                        break;
                    }
                }
            };
            parser.text = (ctx, text, length) => {
                ((MessageLinks) ctx.get_user_data ()).offset += (int) length;
            };
            parser.end_element = (ctx, name) => {
                if (name != "a") return;
                unowned var links = (MessageLinks) ctx.get_user_data ();
                if (links.anchors.length > 0)
                    links.anchors[links.anchors.length - 1].end = links.offset;
            };
            var ctx = new MarkupParseContext (parser, 0, this, null);
            ctx.parse ("<markup>", -1);
            ctx.parse (markup, -1);
            ctx.parse ("</markup>", -1);
            ctx.end_parse ();
        }

        private static string? at_point (Gtk.Label label, double x, double y) {
            unowned var links = label.get_data<MessageLinks> ("message-links");
            if (links == null) return null;
            int left, top, index, trailing;
            label.get_layout_offsets (out left, out top);
            if (!label.get_layout ().xy_to_index ((int) ((x - left) * Pango.SCALE),
                    (int) ((y - top) * Pango.SCALE), out index, out trailing))
                return null;
            foreach (var anchor in links.anchors) {
                if (index >= anchor.start && index < anchor.end) return anchor.uri;
            }
            return null;
        }

        public static void attach (Gtk.Label label) throws MarkupError {
            label.set_data ("message-links", new MessageLinks (label.label));
            var motion = new Gtk.EventControllerMotion ();
            motion.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            motion.enter.connect (hover);
            motion.motion.connect (hover);
            motion.leave.connect (leave);
            label.add_controller (motion);
        }

        private static void hover (Gtk.EventControllerMotion motion, double x, double y) {
            var label = (Gtk.Label) motion.get_widget ();
            int start, end;
            bool link = !label.get_selection_bounds (out start, out end)
                && at_point (label, x, y) != null;
            string name = link ? "pointer" : "text";
            if (label.cursor == null || label.cursor.get_name () != name)
                label.set_cursor_from_name (name);
#if MACOS
            // AppKit can reset the visible cursor while GTK still reports "pointer".
            if (link && label.get_mapped ()) Platform.show_link_cursor ();
#endif
        }

        private static void leave (Gtk.EventControllerMotion motion) {
            motion.get_widget ().set_cursor_from_name ("text");
        }

        public static bool show_menu_at (Gtk.Widget parent, Gtk.Label label,
                                         double x, double y) {
            Graphene.Point point;
            if (!parent.compute_point (label, { (float) x, (float) y }, out point))
                return false;
            var uri = at_point (label, point.x, point.y);
            if (uri == null) return false;

            Gtk.Box box;
            var popover = popover_menu (parent, x, y, out box);
            var open = new PopoverButton (popover, _("Open Link"));
            open.selected.connect (() => label.activate_link (uri));
            box.append (open);
            var copy = new PopoverButton (popover, _("Copy Link"));
            copy.selected.connect (() => label.get_clipboard ().set_text (uri));
            box.append (copy);
            popover.popup ();
            return true;
        }
    }

    internal class ScaledPreviewFrame : Gtk.Widget {
        private int natural_width;
        private int natural_height;
        private Gtk.Widget? _child = null;

        public Gtk.Widget? child {
            get { return _child; }
            set {
                if (_child != null) _child.unparent ();
                _child = value;
                if (_child != null) _child.set_parent (this);
                queue_resize ();
            }
        }

        public ScaledPreviewFrame (int natural_width, int natural_height,
                                   string? css_class = null) {
            Object ();
            this.natural_width = int.max (1, natural_width);
            this.natural_height = int.max (1, natural_height);
            overflow = Gtk.Overflow.HIDDEN;
            if (css_class != null) add_css_class (css_class);
        }

        public void set_natural_size (int width, int height) {
            natural_width = int.max (1, width);
            natural_height = int.max (1, height);
            queue_resize ();
        }

        public override void dispose () {
            if (_child != null) {
                _child.unparent ();
                _child = null;
            }
            base.dispose ();
        }

        public override Gtk.SizeRequestMode get_request_mode () {
            return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH;
        }

        public override void measure (Gtk.Orientation orientation, int for_size,
                                      out int minimum, out int natural,
                                      out int minimum_baseline,
                                      out int natural_baseline) {
            minimum_baseline = natural_baseline = -1;
            /* Font zoom is text-only: previews retain their pixel budget. */
            int width = natural_width;
            int height = natural_height;
            if (orientation == Gtk.Orientation.HORIZONTAL) {
                minimum = 1;
                natural = width;
                return;
            }

            if (for_size > 0) {
                int allocated_width = int.min (for_size, width);
                int h = int.max (1,
                    (int) (((int64) height * allocated_width + width / 2) / width));
                minimum = natural = h;
            } else {
                /* The unconstrained minimum must cover the largest
                   width-constrained minimum.  GtkBox still asks again with
                   the actual width, allowing narrow previews to shrink. */
                minimum = natural = height;
            }
        }

        public override void size_allocate (int width, int height, int baseline) {
            if (_child != null) _child.allocate (width, height, baseline, null);
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
            if (_child != null) snapshot_child (_child, snapshot);
        }
    }

    /**
     * Holds the current frame of an image animation. Gtk.Picture reacts to
     * set_paintable (and to invalidate-size) with queue_resize, which would
     * relayout the whole window once per frame — breaking clicks and
     * popovers while an animated image is visible — so frames must be
     * swapped behind one long-lived paintable that only invalidates its
     * contents. All frames of a PixbufAnimation share the animation's size,
     * so the intrinsic size never changes.
     */
    internal class ImageFramePaintable : Object, Gdk.Paintable {
        private Gdk.Texture texture;

        public ImageFramePaintable (Gdk.Texture texture) {
            this.texture = texture;
        }

        public void set_texture (Gdk.Texture texture) {
            this.texture = texture;
            invalidate_contents ();
        }

        public void snapshot (Gdk.Snapshot snapshot, double width, double height) {
            texture.snapshot (snapshot, width, height);
        }

        public Gdk.Paintable get_current_image () {
            return texture;
        }

        public Gdk.PaintableFlags get_flags () {
            return Gdk.PaintableFlags.STATIC_SIZE;
        }

        public int get_intrinsic_width () {
            return texture.width;
        }

        public int get_intrinsic_height () {
            return texture.height;
        }
    }

    /**
     * Steps a Gtk.Picture through a Gdk.PixbufAnimation while the picture is
     * mapped. Frame delays come from the animation itself; the timer stops
     * whenever the widget leaves the visible tree. Owned by the picture via
     * object data, which keeps it alive exactly as long as the widget.
     */
    internal class ImageAnimation : Object {
        private Gdk.PixbufAnimation animation;
        private Gdk.PixbufAnimationIter? iter = null;
        private uint timeout_id = 0;
        private ImageFramePaintable paintable;
        private bool playing;
        private bool mapped = false;

        public ImageAnimation (Gtk.Picture picture,
                               Gdk.PixbufAnimation animation,
                               bool playing) {
            this.animation = animation;
            this.playing = playing;
            paintable = new ImageFramePaintable (texture_from_pixbuf (
                PixbufAnimationCompat.get_static_image (animation)));
            picture.paintable = paintable;
            picture.map.connect (on_map);
            picture.unmap.connect (on_unmap);
        }

        public void toggle_playing () {
            playing = !playing;
            if (playing && mapped) start ();
            else stop ();
        }

        private void on_map () {
            mapped = true;
            if (playing) start ();
        }

        private void on_unmap () {
            mapped = false;
            stop ();
        }

        private void start () {
            if (timeout_id != 0) return;
            if (iter == null)
                iter = PixbufAnimationCompat.get_iter (animation);
            show_current_frame ();
            schedule_next_frame ();
        }

        private void stop () {
            if (timeout_id != 0) {
                Source.remove (timeout_id);
                timeout_id = 0;
            }
        }

        private void show_current_frame () {
            paintable.set_texture (texture_from_pixbuf (
                PixbufAnimationCompat.iter_get_pixbuf (iter)));
        }

        private void schedule_next_frame () {
            int delay = PixbufAnimationCompat.iter_get_delay_time (iter);
            if (delay < 0) return; /* single frame or end of animation */
            timeout_id = Timeout.add (int.max (delay, 20), () => {
                timeout_id = 0;
                PixbufAnimationCompat.iter_advance (iter);
                show_current_frame ();
                schedule_next_frame ();
                return Source.REMOVE;
            });
        }
    }

    /**
     * Presents a WebM sticker as a muted, looping media paintable. Playback
     * follows the picture's mapped state so stickers outside the viewport do
     * not consume decoding resources.
     */
    internal class StickerVideoAnimation : Object {
        private Gtk.MediaFile media;
        private unowned Gtk.Picture picture;
        private unowned ScaledPreviewFrame frame;
        private bool playing;
        private int max_size;

        public StickerVideoAnimation (Gtk.Picture picture,
                                      ScaledPreviewFrame frame,
                                      string path,
                                      bool playing,
                                      int max_size) {
            this.picture = picture;
            this.frame = frame;
            this.playing = playing;
            this.max_size = max_size;

            media = Gtk.MediaFile.for_filename (path);
            media.set_loop (true);
            media.set_muted (true);
            picture.paintable = media;

            media.notify["prepared"].connect (update_size);
            update_size ();
            picture.map.connect (on_map);
            picture.unmap.connect (on_unmap);
        }

        private void update_size () {
            int width = media.get_intrinsic_width ();
            int height = media.get_intrinsic_height ();
            if (width <= 0 || height <= 0) return;

            double scale = double.min (1.0, double.min (
                (double) max_size / width,
                (double) max_size / height));
            width = int.max (1, (int) (width * scale + 0.5));
            height = int.max (1, (int) (height * scale + 0.5));
            frame.set_natural_size (width, height);
        }

        public void toggle_playing () {
            playing = !playing;
            if (playing && picture.get_mapped ()) media.play ();
            else media.pause ();
        }

        private void on_map () {
            if (playing) media.play ();
        }

        private void on_unmap () {
            media.pause ();
        }
    }

    /**
     * A single message bubble in the conversation view.
     * Incoming messages are left-aligned, outgoing messages right-aligned.
     */
    public class MessageRow : Gtk.Box {
        private string? action_text;
        private Gtk.CheckButton[] selection_checks = {};
        private Gtk.Widget[] photo_previews = {};

        public static MessageAvatarSize avatar_size = MessageAvatarSize.DEFAULT;
        public static MessageStyle style = MessageStyle.BUBBLES;
        public static bool animate_stickers = true;
        public static string? self_display_name = null;
        public static string? self_avatar_path = null;
        private const int ALIGN_LEFT = 0;
        private const int ALIGN_RIGHT = 1;
        private const int ALIGN_CENTER = 2;
        private const string ACTION_DATA = "parla-message-row-action";
        private const string MESSAGE_DATA = "parla-message-row-message";
        private const string PHOTO_ID = "parla-mosaic-photo-id";
        private const string TASK_RAW_DATA = "parla-message-row-task-raw";
        private const string TASK_INDEX_DATA = "parla-message-row-task-index";
        private const string PROFILE_CONTACT_ID = "parla-profile-contact-id";
        private const string PROFILE_ADDRESS = "parla-profile-address";
        private const string REACTION_POPOVER_DATA =
            "parla-message-row-reaction-popover";
        private const string REACTION_HIDE_DATA =
            "parla-message-row-reaction-hide-source";

        private class MarkdownTableRow {
            public string[] cells;
            public bool header;

            public MarkdownTableRow (string[] cells, bool header = false) {
                this.cells = cells;
                this.header = header;
            }
        }

        private class MarkdownTableBlock {
            public GenericArray<MarkdownTableRow> rows =
                new GenericArray<MarkdownTableRow> ();
            public int[] aligns;

            public MarkdownTableBlock (int columns) {
                aligns = new int[columns];
            }
        }

        public int message_id { get; private set; }
        internal int64 timestamp { get; private set; }
        public int[] presented_message_ids = {};
        public bool is_outgoing { get; private set; }
        public AudioPlayer? audio_player { get; private set; default = null; }

        /* Roster used to turn @name / @address tokens in the body into
           clickable mention links; null in direct chats and when unavailable. */
        private MentionRoster? mention_roster = null;
        private MentionRoster? reaction_roster = null;
        public int account_id { get; private set; }

        public signal void quote_clicked (int quoted_msg_id);
        public signal void action_requested (string action, Gtk.Widget anchor);
        public signal void full_message_requested (int msg_id);
        public signal void full_message_view_requested (int msg_id);
        public signal void selection_toggled (int msg_id, bool selected);
        public signal void checkbox_toggle_requested (int msg_id, string new_text);
        public signal void contact_profile_requested (int contact_id, string? address);

        public void highlight (int id = 0) {
            this.add_css_class ("message-new");
            clear_highlight_later (this);
            var preview = message_preview (id);
            if (preview != this) {
                preview.add_css_class ("message-new");
                clear_highlight_later (preview);
            }
        }

        private static void clear_highlight_later (Gtk.Widget widget) {
            WeakRef widget_ref = WeakRef (widget);
            Timeout.add (2000, () => {
                var live_widget = widget_ref.get () as Gtk.Widget;
                if (live_widget != null) {
                    live_widget.remove_css_class ("message-new");
                }
                return Source.REMOVE;
            });
        }

        public bool has_selectable_text () {
            return has_selectable_text_in (this);
        }

        public bool select_all_text () {
            bool selected = false;
            bool focused = false;
            select_all_text_in (this, ref selected, ref focused);
            return selected;
        }

        private static bool has_selectable_text_in (Gtk.Widget? widget) {
            if (widget == null) return false;
            var label = widget as Gtk.Label;
            if (label != null && label.selectable &&
                    label.get_text ().length > 0) {
                return true;
            }

            for (Gtk.Widget? child = widget.get_first_child ();
                    child != null;
                    child = child.get_next_sibling ()) {
                if (has_selectable_text_in (child)) return true;
            }
            return false;
        }

        private static void select_all_text_in (Gtk.Widget? widget,
                                                ref bool selected,
                                                ref bool focused) {
            if (widget == null) return;
            var label = widget as Gtk.Label;
            if (label != null && label.selectable &&
                    label.get_text ().length > 0) {
                if (!focused) {
                    label.grab_focus ();
                    focused = true;
                }
                label.select_region (0, -1);
                selected = true;
            }

            for (Gtk.Widget? child = widget.get_first_child ();
                    child != null;
                    child = child.get_next_sibling ()) {
                select_all_text_in (child, ref selected, ref focused);
            }
        }

        public MessageRow (Message msg, Message? prev = null,
                           Message[]? trailing_photos = null,
                           BubbleAvatarDisplay avatar_display =
                               BubbleAvatarDisplay.NONE,
                           bool avatar_scope_enabled = false,
                           bool show_sender_name = true,
                           MentionRoster? mention_roster = null,
                           MentionRoster? reaction_roster = null,
                           int account_id = 0, bool show_time = true) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 0);
            this.message_id = msg.id;
            this.timestamp = msg.timestamp;
            this.is_outgoing = msg.is_outgoing;
            int[] presented_ids = { msg.id };
            if (trailing_photos != null) {
                foreach (var photo in trailing_photos) presented_ids += photo.id;
            }
            presented_message_ids = presented_ids;
            this.mention_roster = mention_roster;
            this.reaction_roster = reaction_roster;
            this.account_id = account_id;
            action_text = msg.get_action_text (
                msg.full_message_expanded ? msg.full_message_text : null);
            hexpand = true;
            halign = Gtk.Align.FILL;

            if (presented_message_ids.length == 1) {
                var check = build_selection_checkbox (msg);
                check.valign = Gtk.Align.CENTER;
                check.margin_end = 6;
                this.append (check);
            }

            if (msg.is_info_row) {
                build_info_row (msg);
                return;
            }

            var last = trailing_photos != null && trailing_photos.length > 0
                ? trailing_photos[trailing_photos.length - 1] : msg;
            string time_str = show_time ? format_timestamp (last.timestamp) : "";
            switch (style) {
            case MessageStyle.IRC:
                build_irc_row (msg, trailing_photos, time_str);
                break;
            case MessageStyle.WORKSPACE:
                build_workspace_row (msg, prev, trailing_photos, time_str);
                break;
            default:
                build_bubble_row (msg, avatar_display, avatar_scope_enabled,
                                  show_sender_name, trailing_photos, time_str);
                break;
            }
        }

        /**
         * Forwarded marker, quote block, attachment and body text — the
         * shared middle of every message style. The forwarded indicator
         * replaces the plain sender line in bubbles: it already names the
         * forwarder (incoming) or just reads "Forwarded".
         */
        private void append_content (Gtk.Box box, Message msg,
                                     int quote_width, int quote_lines,
                                     bool irc,
                                     Message[]? trailing,
                                     int text_width) {
            if (msg.is_forwarded) {
                box.append (build_forwarded_indicator (msg));
            }
            if (msg.quote_text != null && msg.quote_text.length > 0) {
                box.append (build_quote_block (msg, quote_width, quote_lines));
            }
            if (trailing != null && trailing.length > 0)
                box.append (build_photo_mosaic (msg, trailing));
            else
                append_attachment (box, msg, irc);
            if (action_text != null || (msg.text != null && msg.text.length > 0)) {
                box.append (build_text_widget (msg, text_width));
            }
        }

        /** Edited marker, delivery tick and pin icon, laid inline at the end
            of a compact (IRC / Workspace) row. Bubbles keep them in their own
            footer under the text instead. Workspace bottom-aligns them so the
            hover action bar (top-right) does not cover them. */
        private void append_meta_indicators (Gtk.Box box, Message msg,
                                             Gtk.Align align = Gtk.Align.START) {
            if (msg.is_edited) {
                var edited = build_edited_indicator (_("(edited)"));
                edited.valign = align;
                box.append (edited);
            }
            if (msg.is_outgoing) {
                var tick = build_tick_indicator (msg);
                if (tick != null) {
                    tick.valign = align;
                    box.append (tick);
                }
            }
            var pin = build_pin_indicator (msg);
            pin.valign = align;
            box.append (pin);
        }

        private void flag_reply_or_mention (Message msg, Gtk.Widget target) {
            if (msg.is_outgoing) return;
            if (msg.is_reply_to_self || Mentions.has_self_mention (msg.text, mention_roster)) {
                target.add_css_class ("mentions-me");
            } else if (msg.quote_msg_id > 0) {
                // Older quoted messages may still be loading when the row binds.
                Signal.connect_object (msg, "notify::is-reply-to-self",
                    (Callback) on_reply_resolved, target, (ConnectFlags) 0);
            }
        }

        private static void on_reply_resolved (Message msg, ParamSpec spec, Gtk.Widget target) {
            if (msg.is_reply_to_self) target.add_css_class ("mentions-me");
        }

        private void build_bubble_row (Message msg,
                                       BubbleAvatarDisplay avatar_display,
                                       bool avatar_scope_enabled,
                                       bool show_sender_name, Message[]? trailing_photos, string time_str) {
            bool outgoing = msg.is_outgoing;
            bool show_avatar = should_show_bubble_avatar (
                msg, avatar_display, avatar_scope_enabled);

            /* Margins (applied to this box directly) */
            this.margin_start = 8;
            this.margin_end = 8;
            this.margin_top = 2;
            this.margin_bottom = 2;

            /* Bubble */
            var bubble = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            bubble.add_css_class ("message-bubble");
            bubble.add_css_class (outgoing ? "outgoing" : "incoming");
            if (action_text != null) bubble.add_css_class ("action");
            flag_reply_or_mention (msg, bubble);
            bubble.valign = Gtk.Align.START;

            /* Sticker-only messages drop the bubble chrome so the sticker
               stands on its own; a caption or quote keeps the bubble. */
            if (msg.is_image_only && msg.has_local_file
                && msg.is_sticker_file ()
                && (msg.quote_text == null || msg.quote_text.length == 0)) {
                bubble.add_css_class ("sticker");
            }

            if (action_text == null && !msg.is_forwarded && !outgoing && show_sender_name) {
                string? author = effective_author_name (msg);
                if (author != null) {
                    var sender = make_label (author, "message-sender");
                    if (msg.sender_address != null && msg.sender_address.length > 0)
                        sender.tooltip_text = msg.sender_address;
                    bubble.append (sender);
                }
            }

            append_content (bubble, msg, 40, 2, false, trailing_photos, 50);

            /* Timestamp + delivery/read tick + pin indicator */
            var footer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            footer.halign = Gtk.Align.END;
            if (msg.is_edited && photo_previews.length == 0) {
                footer.append (build_edited_indicator (_("Edited")));
            }
            if (time_str.length > 0) {
                var time_lbl = new Gtk.Label (time_str);
                time_lbl.add_css_class ("message-time");
                footer.append (time_lbl);
            }

            if (outgoing && photo_previews.length == 0) {
                var tick = build_tick_indicator (msg);
                if (tick != null) footer.append (tick);
            }
            if (photo_previews.length == 0) {
                var pin = build_pin_indicator (msg);
                if (footer.get_first_child () == null)
                    pin.bind_property ("visible", footer, "visible", BindingFlags.SYNC_CREATE);
                footer.append (pin);
            }
            if (footer.get_first_child () != null) bubble.append (footer);

            /* Reactions */
            if (photo_previews.length == 0) {
                var reactions_box = build_reactions_box (msg);
                if (reactions_box != null) bubble.append (reactions_box);
            }

            /* Alignment: outgoing right, incoming left */
            if (outgoing) {
                var spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
                spacer.hexpand = true;
                this.append (spacer);
            }
            if (!outgoing && show_avatar) {
                this.append (build_bubble_avatar (msg));
            }
            this.append (bubble);
            if (outgoing && show_avatar) {
                this.append (build_bubble_avatar (msg));
            }
            if (!outgoing) {
                var spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
                spacer.hexpand = true;
                this.append (spacer);
            }
        }

        private void build_irc_row (Message msg, Message[]? trailing_photos, string time_str) {
            this.margin_start = 8;
            this.margin_end = 8;
            this.spacing = 6;
            this.add_css_class ("message-irc");
            flag_reply_or_mention (msg, this);

            var time_lbl = new Gtk.Label (time_str);
            time_lbl.add_css_class ("message-time");
            time_lbl.add_css_class ("irc-time");
            time_lbl.valign = Gtk.Align.START;
            time_lbl.xalign = 1;
            // Keep the IRC time column aligned even on rows without a time.
            this.append (time_lbl);

            if (action_text == null) {
                var sender_lbl = new Gtk.Label ("<" + effective_sender_name (msg) + ">");
                sender_lbl.add_css_class ("message-sender");
                sender_lbl.add_css_class (msg.is_outgoing
                    ? "message-sender-self" : "message-sender-other");
                sender_lbl.valign = Gtk.Align.START;
                sender_lbl.xalign = 0;
                /* Keep the full IRC nick visible even when the body wraps. */
                sender_lbl.ellipsize = Pango.EllipsizeMode.NONE;
                this.append (sender_lbl);
            }

            var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
            body.hexpand = true;
            append_content (body, msg, 60, 1, true, trailing_photos, -1);
            this.append (body);
            if (photo_previews.length == 0) {
                var reactions_box = build_reactions_box (msg);
                if (reactions_box != null) body.append (reactions_box);
                append_meta_indicators (this, msg);
            }
        }

        /* Workspace style: avatar on the left, bold sender name with a small
           timestamp on top, the message below. Consecutive messages from the
           same sender within five minutes drop the avatar and header. */
        private void build_workspace_row (Message msg, Message? prev, Message[]? trailing_photos, string time_str) {
            this.add_css_class ("message-workspace");
            flag_reply_or_mention (msg, this);
            this.margin_start = 4;
            this.margin_end = 4;

            bool grouped = prev != null && same_sender (prev, msg)
                && msg.timestamp - prev.timestamp < 300
                && same_day (msg.timestamp, prev.timestamp);

            string sender = effective_sender_name (msg);
            var content = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            if (grouped) {
                var gutter = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
                gutter.width_request = avatar_size.pixels (style);
                content.append (gutter);
            } else {
                var avatar = build_sender_avatar (msg, sender);
                avatar.valign = Gtk.Align.START;
                content.append (avatar);
            }

            var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
            body.hexpand = true;
            if (!grouped) {
                var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                if (action_text == null) {
                    var sender_lbl = new Gtk.Label (sender);
                    sender_lbl.add_css_class ("message-sender");
                    sender_lbl.xalign = 0;
                    sender_lbl.ellipsize = Pango.EllipsizeMode.END;
                    header.append (sender_lbl);
                }
                if (time_str.length > 0) {
                    var time_lbl = new Gtk.Label (time_str);
                    time_lbl.add_css_class ("message-time");
                    time_lbl.valign = Gtk.Align.END;
                    header.append (time_lbl);
                }
                if (header.get_first_child () != null) body.append (header);
            }
            append_content (body, msg, 60, 1, false, trailing_photos, -1);
            content.append (body);
            if (grouped && time_str.length > 0) {
                var time_lbl = new Gtk.Label (time_str);
                time_lbl.add_css_class ("message-time");
                time_lbl.valign = Gtk.Align.END;
                content.append (time_lbl);
            }
            if (photo_previews.length == 0) {
                var reactions_box = build_reactions_box (msg);
                if (reactions_box != null) body.append (reactions_box);
                append_meta_indicators (content, msg, Gtk.Align.END);
            }

            /* The hover action bar floats over the top-right corner: it only
               occupies space in the overlay, never in the row layout. Real
               `visible` toggling (not CSS opacity) gates it, so touch taps
               and keyboard focus can never reach hidden buttons. */
            var bar = build_hover_actions ();
            bar.visible = false;
            var motion = new Gtk.EventControllerMotion ();
            connect_hover_visibility (motion, bar);
            this.add_controller (motion);

            var overlay = new Gtk.Overlay ();
            overlay.hexpand = true;
            overlay.child = content;
            overlay.add_overlay (bar);
            this.append (overlay);
        }

        private static void connect_hover_visibility (
                Gtk.EventControllerMotion motion, Gtk.Widget bar) {
            Signal.connect_object (motion, "enter",
                (Callback) on_hover_enter, bar, (ConnectFlags) 0);
            Signal.connect_object (motion, "leave",
                (Callback) on_hover_leave, bar, (ConnectFlags) 0);
        }

        private static void on_hover_enter (Gtk.EventControllerMotion motion,
                                            double x, double y,
                                            Gtk.Widget bar) {
            bar.visible = true;
        }

        private static void on_hover_leave (Gtk.EventControllerMotion motion,
                                            Gtk.Widget bar) {
            bar.visible = false;
        }

        /** Quick-action buttons shown while the pointer is over a Workspace
            row. */
        private Gtk.Widget build_hover_actions () {
            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            bar.add_css_class ("message-actions-bar");
            bar.halign = Gtk.Align.END;
            bar.valign = Gtk.Align.START;
            string[,] actions = {
                { "react", "face-smile-symbolic", _("React") },
                { "reply", "mail-reply-sender-symbolic", _("Reply") },
                { "forward", "mail-forward-symbolic", _("Forward") },
                { "pin", "view-pin-symbolic", _("Pin / Unpin") },
                { "more", "view-more-symbolic", _("More actions") }
            };
            for (int i = 0; i < actions.length[0]; i++) {
                string action = actions[i, 0];
                var btn = new Gtk.Button.from_icon_name (actions[i, 1]);
                btn.add_css_class ("flat");
                btn.tooltip_text = actions[i, 2];
                connect_action_button (btn, action);
                bar.append (btn);
            }
            return bar;
        }

        private void connect_action_button (Gtk.Button button, string action) {
            button.set_data<string> (ACTION_DATA, action.dup ());
            Signal.connect_object (button, "clicked",
                (Callback) on_action_button_clicked, this, (ConnectFlags) 0);
        }

        private static void on_action_button_clicked (Gtk.Button button,
                                                      MessageRow row) {
            string? action = button.get_data<string> (ACTION_DATA);
            if (action != null) row.action_requested (action, button);
        }

        private Gtk.CheckButton build_selection_checkbox (Message msg) {
            var check = new Gtk.CheckButton ();
            selection_checks += check;
            check.add_css_class ("message-select-check");
            msg.bind_property ("selection-visible", check, "visible",
                               BindingFlags.SYNC_CREATE);
            msg.bind_property ("selected", check, "active",
                               BindingFlags.SYNC_CREATE);
            check.set_data<Message> (MESSAGE_DATA, msg);
#if A11Y
            /* Name the checkbox so a screen reader says which message it
               selects, not just "checkbox" (#57). */
            check.update_property (Gtk.AccessibleProperty.LABEL,
                _("Select message, ") + accessible_summary (msg), -1);
#endif
            Signal.connect_object (check, "toggled",
                (Callback) on_selection_toggled, this, (ConnectFlags) 0);
            return check;
        }

        public void focus_selection (int id = 0) {
            int index = id == 0 ? 0 : presented_message_index (id);
            if (index >= 0 && index < selection_checks.length)
                selection_checks[index].grab_focus ();
        }

        private int presented_message_index (int id) {
            for (int i = 0; i < presented_message_ids.length; i++) {
                if (presented_message_ids[i] == id) return i;
            }
            return -1;
        }

        internal bool presents_message (int id) {
            return presented_message_index (id) >= 0;
        }

        internal Gtk.Widget message_preview (int id) {
            int index = presented_message_index (id);
            return index >= 0 && index < photo_previews.length ? photo_previews[index] : this;
        }

        internal int message_id_at (Gtk.Widget? widget) {
            for (var w = widget; w != null && w != this; w = w.get_parent ()) {
                int id = w.get_data<int> (PHOTO_ID);
                if (id > 0) return id;
            }
            return message_id;
        }

        private static void on_selection_toggled (Gtk.CheckButton check,
                                                  MessageRow row) {
            Message? msg = check.get_data<Message> (MESSAGE_DATA);
            if (msg == null) return;
            if (msg.selected != check.active) msg.selected = check.active;
            row.selection_toggled (msg.id, check.active);
        }

        private void append_attachment (Gtk.Box box, Message msg, bool irc) {
            if (!msg.has_file) return;
            if (msg.is_vcard ()) {
                var preview = new VcardPreview (msg.vcard_contact, msg.display_file_name ());
                preview.add_css_class ("message-attachment");
                var button = new Gtk.Button ();
                button.child = preview;
                button.tooltip_text = _("View contact card");
                connect_action_button (button, "vcard");
                FileDragSource.attach (button, msg, account_id);
                box.append (button);
                var app = GLib.Application.get_default () as Application;
                if (msg.vcard_contact == null && msg.has_local_file && app != null)
                    preview.load.begin (app.rpc, msg.file_path);
                return;
            }
            if (msg.has_local_file
                && (msg.is_sticker_file () || msg.is_image_file ())) {
                append_image (box, msg, irc);
                return;
            }
            if (msg.is_video_file ()) {
                var video = build_video_preview (msg);
                FileDragSource.attach (video, msg, account_id);
                box.append (video);
                return;
            }
            if (msg.is_audio_file ()) {
                var widget = build_audio_player (msg);
                audio_player = widget as AudioPlayer;
                box.append (widget);
                return;
            }
            /* Keep Webxdc attachments recognizable even when this build
               cannot run them. The shared options dialog explains the
               available actions for the current build and settings. */
            if (msg.is_webxdc ()) {
                var card = build_webxdc_card (msg);
                FileDragSource.attach (card, msg, account_id);
                card.halign = Gtk.Align.START;
                box.append (card);
                return;
            }
            var fi = build_file_indicator (msg);
            FileDragSource.attach (fi, msg, account_id);
            if (irc) fi.halign = Gtk.Align.START;
            box.append (fi);
        }

        /** A downloaded poll replaces the ordinary app button once its
            create update arrives. Both cards retain the app options dialog. */
        private Gtk.Widget build_webxdc_card (Message msg) {
            bool ready = msg.has_local_file && msg.download_state == "Done";
            var btn = new Gtk.Button ();
            btn.add_css_class ("webxdc-card");
            btn.focus_on_click = false;
            btn.tooltip_text = _("Webxdc app options");

            var inner = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            var icon = new Gtk.Image.from_icon_name (
                "application-x-executable-symbolic");
            icon.pixel_size = 48;
            icon.add_css_class ("webxdc-card-icon");
            inner.append (icon);

            var text = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            text.valign = Gtk.Align.CENTER;
            string fallback = msg.display_file_name ("app");
            if (fallback.down ().has_suffix (".xdc")) {
                fallback = fallback.substring (0, fallback.length - 4);
            }
            var name = make_label (fallback, "webxdc-card-title");
            name.max_width_chars = 24;
            text.append (name);
            string status = !Webxdc.AVAILABLE
                ? _("Webxdc app · download only")
                : !Webxdc.enabled ()
                ? _("Webxdc app · disabled in Settings")
                : _("Webxdc app · choose an action");
            var subtitle = make_label (status, "webxdc-card-subtitle");
            subtitle.max_width_chars = 30;
            text.append (subtitle);
            inner.append (text);
            btn.child = inner;

            /* Icon and real name only exist inside the archive, so this
               stays generic until the app is downloaded. */
            connect_action_button (btn, "webxdc");
            if (!ready) return btn;
            var holder = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            holder.append (btn);
            var app = flat_icon_button ("view-more-symbolic", _("Webxdc app options"));
            connect_action_button (app, "webxdc");
            load_webxdc_card_info (account_id, msg, holder, name, icon, app);
            return holder;
        }

        private static void load_webxdc_card_info (int account_id, Message msg, Gtk.Box holder,
                                                   Gtk.Label name, Gtk.Image icon, Gtk.Button app) {
            WeakRef holder_ref = WeakRef (holder);
            WeakRef name_ref = WeakRef (name);
            WeakRef icon_ref = WeakRef (icon);
            Webxdc.card_info.begin (account_id, msg.id, (obj, res) => {
                var info = Webxdc.card_info.end (res);
                var live_name = name_ref.get () as Gtk.Label;
                var live_icon = icon_ref.get () as Gtk.Image;
                if (live_name != null && info.name != null) {
                    live_name.label = info.name;
                }
                if (live_icon != null && info.icon != null) {
                    live_icon.paintable = info.icon;
                }
                var box = holder_ref.get () as Gtk.Box;
                if (box != null && info.poll != null) {
                    var fallback = (Gtk.Button) box.get_first_child ();
                    var poll = new PollCard (info.poll, app);
                    poll.bind_property ("visible", fallback, "visible",
                        BindingFlags.SYNC_CREATE | BindingFlags.INVERT_BOOLEAN);
                    msg.bind_property ("selection-visible", box, "sensitive",
                        BindingFlags.SYNC_CREATE | BindingFlags.INVERT_BOOLEAN);
                    box.append (poll);
                }
            });
        }

        private static bool should_show_bubble_avatar (
                Message msg, BubbleAvatarDisplay display, bool scope_enabled) {
            if (!scope_enabled || msg.is_info) return false;
            switch (display) {
            case BubbleAvatarDisplay.NONE:
                return false;
            case BubbleAvatarDisplay.OTHER:
                return !msg.is_outgoing;
            case BubbleAvatarDisplay.BOTH:
                return true;
            default:
                return false;
            }
        }

        private Gtk.Widget build_bubble_avatar (Message msg) {
            string text = msg.is_outgoing
                ? ((self_display_name != null && self_display_name.length > 0)
                    ? self_display_name : "me")
                : (msg.sender_name ?? msg.sender_address ?? "?");
            var avatar = build_sender_avatar (msg, text);
            avatar.valign = Gtk.Align.END;
            if (msg.is_outgoing) {
                avatar.margin_start = 4;
            } else {
                avatar.margin_end = 4;
            }
            return avatar;
        }

        private Gtk.Widget build_sender_avatar (Message msg, string name) {
            var avatar = presence_avatar (avatar_size.pixels (style), name,
                msg.is_outgoing ? self_avatar_path : msg.sender_avatar_path,
                false, "message-avatar");
            return profile_avatar (avatar, name,
                msg.is_outgoing ? 1 : msg.sender_contact_id, msg.sender_address);
        }

        private Gtk.Widget profile_avatar (Gtk.Widget avatar, string name, int contact_id,
                                           string? address = null) {
            if (contact_id <= 0 && (address == null || address == "")) {
                avatar.tooltip_text = name;
                return avatar;
            }

            var button = new Gtk.Button ();
            button.child = avatar;
            button.add_css_class ("flat");
            button.add_css_class ("circular");
            button.add_css_class ("profile-avatar-button");
            button.set_cursor_from_name ("pointer");
            button.tooltip_text = _("View profile for %s").printf (name);
#if A11Y
            button.update_property (Gtk.AccessibleProperty.LABEL, button.tooltip_text, -1);
#endif
            button.set_data<int> (PROFILE_CONTACT_ID, contact_id);
            button.set_data<string?> (PROFILE_ADDRESS, address);
            Signal.connect_object (button, "clicked", (Callback) on_profile_avatar_clicked,
                this, (ConnectFlags) 0);
            return button;
        }

        private static void on_profile_avatar_clicked (Gtk.Button button, MessageRow row) {
            int contact_id = button.get_data<int> (PROFILE_CONTACT_ID);
            string? address = button.get_data<string?> (PROFILE_ADDRESS);
            var popover = button.get_ancestor (typeof (Gtk.Popover)) as Gtk.Popover;
            if (popover != null) popover.popdown ();
            row.contact_profile_requested (contact_id, address);
        }

        private void append_image (Gtk.Box box, Message msg, bool irc) {
            Gtk.Widget? image;
#if GLOTTIE
            if (msg.is_tgs_sticker_file ())
                image = load_tgs_sticker (msg.file_path);
            else
#endif
            if (msg.is_sticker_file ())
                image = load_sticker (msg.file_path, msg.is_video_sticker_file ());
            else
                image = irc ? load_picture (msg.file_path, 260, 200, 0, 180)
                            : load_picture (msg.file_path, 400, 400, 260, 0);
            if (image == null) image = build_file_indicator (msg);
            FileDragSource.attach (image, msg, account_id);
            if (irc) image.add_css_class ("message-image-irc");
            box.append (image);
        }

        private Gtk.Widget build_photo_mosaic (Message first, Message[] trailing) {
            const int WIDTH = 420;
            const int GAP = 4;
            int count = 1 + trailing.length;
            int columns = count == 4 ? 2 : int.min (count, 3);
            var mosaic = new Gtk.Box (Gtk.Orientation.VERTICAL, GAP);
            mosaic.add_css_class ("photo-mosaic");
            mosaic.halign = Gtk.Align.START;
            for (int i = 0; i < count;) {
                int row_columns = int.min (columns, count - i);
                int width = (WIDTH - GAP * (row_columns - 1)) / row_columns;
                var line = new Gtk.Box (Gtk.Orientation.HORIZONTAL, GAP);
                line.homogeneous = true;
                mosaic.append (line);
                for (int j = 0; j < row_columns; j++, i++) {
                    var msg = i == 0 ? first : trailing[i - 1];
                    line.append (build_mosaic_tile (msg, width, count == 2 ? 156 : 132));
                }
            }
            return mosaic;
        }

        private Gtk.Widget build_mosaic_tile (Message msg, int width, int height) {
            var tile = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            tile.set_data<int> (PHOTO_ID, msg.id);
            var preview = load_picture (msg.file_path, width, height, 0, 0,
                                        "message-image", Gtk.ContentFit.COVER);
            if (preview == null) {
                var fallback = new ScaledPreviewFrame (width, height, "message-image");
                var label = new Gtk.Label (msg.display_file_name (_("Photo")));
                label.ellipsize = Pango.EllipsizeMode.MIDDLE;
                label.add_css_class ("dim-label");
                fallback.child = label;
                preview = fallback;
            }
            preview.halign = Gtk.Align.FILL;
            preview.valign = Gtk.Align.FILL;
            preview.focusable = true;
            preview.add_css_class ("photo-mosaic-preview");
#if A11Y
            preview.update_property (Gtk.AccessibleProperty.LABEL, accessible_summary (msg), -1);
#endif
            photo_previews += preview;
            FileDragSource.attach (preview, msg, account_id);

            var check = build_selection_checkbox (msg);
            check.add_css_class ("photo-mosaic-check");
            check.valign = Gtk.Align.START;
            check.halign = Gtk.Align.START;
            var overlay = new Gtk.Overlay ();
            overlay.child = preview;
            overlay.add_overlay (check);
            tile.append (overlay);

            var meta = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            var reactions = build_reactions_box (msg);
            if (reactions != null) {
                reactions.hexpand = true;
                meta.append (reactions);
            }
            append_meta_indicators (meta, msg);
            tile.append (meta);
            return tile;
        }

        private const int STICKER_MAX = 200;

        /**
         * Load an attachment tagged as a sticker: natural size capped at
         * STICKER_MAX in both dimensions, never upscaled. Animated raster
         * stickers start playing (or paused on their first frame) according
         * to the "animate stickers" setting, and a click toggles playback.
         * WebM uses a muted looping media paintable; raster files with a
         * single frame (or that cannot be decoded as an animation) fall back
         * to a static sticker.
         */
        private static Gtk.Widget? load_sticker (string path,
                                                bool video = false) {
            if (video) return load_video_sticker (path);

            try {
                var anim = PixbufAnimationCompat.load (path);
                if (!PixbufAnimationCompat.is_static_image (anim)) {
                    int dw = PixbufAnimationCompat.get_width (anim);
                    int dh = PixbufAnimationCompat.get_height (anim);
                    if (dw > 0 && dh > 0) {
                        double scale = double.min (1.0, double.min (
                            (double) STICKER_MAX / dw,
                            (double) STICKER_MAX / dh));
                        dw = int.max (1, (int) (dw * scale + 0.5));
                        dh = int.max (1, (int) (dh * scale + 0.5));

                        var picture = new Gtk.Picture ();
                        var sticker = new ImageAnimation (
                            picture, anim, animate_stickers);
                        picture.set_data<ImageAnimation> (
                            "parla-image-animation", sticker);
                        var frame = framed_preview (picture, dw, dh,
                            "message-sticker");
                        var click = add_play_toggle (frame);
                        click.released.connect (() => sticker.toggle_playing ());
                        return frame;
                    }
                }
            } catch (Error e) {
                stderr.printf ("  -> Sticker load failed: %s\n", e.message);
            }
            return load_picture (path, STICKER_MAX, STICKER_MAX, 0, 0,
                                 "message-sticker");
        }

        private static Gtk.Widget load_video_sticker (string path) {
            var picture = new Gtk.Picture ();
            var frame = framed_preview (picture, STICKER_MAX, STICKER_MAX,
                "message-sticker");

            var sticker = new StickerVideoAnimation (
                picture, frame, path, animate_stickers, STICKER_MAX);
            picture.set_data<StickerVideoAnimation> (
                "parla-sticker-video-animation", sticker);
            var click = add_play_toggle (frame);
            click.released.connect (() => sticker.toggle_playing ());
            return frame;
        }

#if GLOTTIE
        private static Gtk.Widget? load_tgs_sticker (string path) {
            try {
                var sticker = new TgsSticker (path, STICKER_MAX);
                var picture = new Gtk.Picture ();
                var playback = new TgsPlayback (picture, sticker, animate_stickers);
                int size = picture.paintable.get_intrinsic_width ();
                var frame = framed_preview (picture, size, size, "message-sticker");
                var click = add_play_toggle (frame);
                click.released.connect (() => playback.toggle_playing ());
                return frame;
            } catch (Error e) {
                debug ("TGS sticker: %s", e.message);
                return null;
            }
        }

#endif
        /** Start-aligned, single-line label that ellipsizes on overflow. */
        private static Gtk.Label make_label (string text, string css) {
            var lbl = new Gtk.Label (text);
            lbl.add_css_class (css);
            lbl.halign = Gtk.Align.START;
            lbl.xalign = 0;
            lbl.ellipsize = Pango.EllipsizeMode.END;
            return lbl;
        }

        /** Configure a preview picture to fill its frame and wrap it in a
            top-left-aligned ScaledPreviewFrame of the given natural size. */
        private static ScaledPreviewFrame framed_preview (Gtk.Picture picture,
                                                          int w, int h, string css,
                                                          Gtk.ContentFit fit = Gtk.ContentFit.CONTAIN) {
            picture.content_fit = fit;
            picture.can_shrink = true;
            picture.halign = Gtk.Align.FILL;
            picture.valign = Gtk.Align.FILL;

            var frame = new ScaledPreviewFrame (w, h, css);
            frame.child = picture;
            frame.halign = Gtk.Align.START;
            frame.valign = Gtk.Align.START;
            return frame;
        }

        /** Primary-click on a sticker toggles its animation playback. */
        private static Gtk.GestureClick add_play_toggle (Gtk.Widget widget) {
            var click = new Gtk.GestureClick ();
            click.set_button (Gdk.BUTTON_PRIMARY);
            widget.add_controller (click);
            return click;
        }

        /** Fit within the maximum bounds, preserving aspect ratio and
            upscaling toward the minimum bounds when possible. */
        private static Gtk.Widget? load_picture (string path,
                                                  int max_w, int max_h,
                                                  int min_w, int min_h,
                                                  string css_class = "message-image",
                                                  Gtk.ContentFit fit = Gtk.ContentFit.CONTAIN) {
            try {
                var anim = PixbufAnimationCompat.load (path);
                int dw = PixbufAnimationCompat.get_width (anim);
                int dh = PixbufAnimationCompat.get_height (anim);
                if (dw <= 0 || dh <= 0) {
                    return null;
                }
                if (fit == Gtk.ContentFit.COVER) {
                    dw = max_w;
                    dh = max_h;
                } else {
                    fit_size (ref dw, ref dh, max_w, max_h, min_w, min_h);
                }

                var picture = new Gtk.Picture ();
                if (PixbufAnimationCompat.is_static_image (anim)) {
                    int max_px = int.max (dw, dh);
                    if (fit == Gtk.ContentFit.COVER) max_px *= 2;
                    picture.paintable = texture_from_pixbuf (
                        scaled_frame_from_animation (anim, max_px));
                } else {
                    var animation = new ImageAnimation (picture, anim, true);
                    picture.set_data<ImageAnimation> (
                        "parla-image-animation", animation);
                }
                return framed_preview (picture, dw, dh, css_class, fit);
            } catch (Error e) {
                stderr.printf ("  -> Image load failed: %s\n", e.message);
                return null;
            }
        }

        private static void fit_size (ref int dw, ref int dh,
                                      int max_w, int max_h,
                                      int min_w, int min_h) {
            double min_scale = double.max (1.0, double.max (
                scale_ratio (min_w, dw, 1.0), scale_ratio (min_h, dh, 1.0)));
            double max_scale = double.min (
                scale_ratio (max_w, dw, double.MAX),
                scale_ratio (max_h, dh, double.MAX));
            double scale = double.min (min_scale, max_scale);
            dw = int.max (1, (int) (dw * scale + 0.5));
            dh = int.max (1, (int) (dh * scale + 0.5));
        }

        private static double scale_ratio (int limit, int size,
                                           double fallback) {
            return limit > 0 ? (double) limit / size : fallback;
        }

        // Compare adjacent messages so a quick exchange can span a minute boundary.
        internal static bool shares_time (Message a, Message b) {
            return a.timestamp > 0 && b.timestamp >= a.timestamp
                && b.timestamp - a.timestamp < 60 && same_sender (a, b)
                && same_day (a.timestamp, b.timestamp);
        }

        public static bool same_sender (Message a, Message b) {
            if (a.is_info_row || b.is_info_row) return false;
            if (a.is_outgoing != b.is_outgoing) return false;
            if (a.is_outgoing) return true;
            if (a.sender_contact_id != b.sender_contact_id) return false;
            /* Same contact can still relay distinct authors (mailing lists,
               bots) via the override name — never merge across those. */
            return (a.override_sender_name ?? "") == (b.override_sender_name ?? "")
                && (a.sender_name ?? "") == (b.sender_name ?? "");
        }

        internal static string effective_sender_name (Message msg) {
            if (msg.is_outgoing) {
                if (self_display_name != null && self_display_name.length > 0)
                    return self_display_name;
                return "me";
            }
            string? author = effective_author_name (msg);
            return author ?? "?";
        }

        /**
         * Display name for an incoming message's author. Prefers the overridden
         * sender name (mailing lists, bots, senders not in the group), shown
         * with a leading "~" per Delta Chat convention; otherwise the contact's
         * display name. Returns null when neither is known.
         */
        private static string? effective_author_name (Message msg) {
            if (msg.override_sender_name != null
                && msg.override_sender_name.length > 0) {
                return "~" + msg.override_sender_name;
            }
            if (msg.sender_name != null && msg.sender_name.length > 0) {
                return msg.sender_name;
            }
            return null;
        }

        /**
         * "Forwarded by <author>" for incoming messages where the forwarder is
         * known, otherwise a plain "Forwarded" marker. Delta Chat does not
         * preserve the original author of forwarded content, so the recoverable
         * identity is the forwarder (sender), exposed as the tooltip address.
         */
        private static Gtk.Label build_forwarded_indicator (Message msg) {
            string? author = msg.is_outgoing ? null : effective_author_name (msg);
            var lbl = new Gtk.Label (author != null
                ? _("↪ Forwarded by ") + author
                : _("↪ Forwarded"));
            lbl.add_css_class ("message-forwarded");
            lbl.halign = Gtk.Align.START;
            lbl.xalign = 0;
            lbl.ellipsize = Pango.EllipsizeMode.END;
            if (!msg.is_outgoing && msg.sender_address != null
                && msg.sender_address.length > 0) {
                lbl.tooltip_text = msg.sender_address;
            }
            return lbl;
        }

        private static Gtk.Label build_edited_indicator (string text) {
            var lbl = new Gtk.Label (text);
            lbl.add_css_class ("message-edited");
            lbl.tooltip_text = _("This message was edited");
            return lbl;
        }

        private void build_info_row (Message msg) {
            var label = new Gtk.Label (msg.text ?? "");
            label.add_css_class ("dim-label");
            label.add_css_class ("caption");
            label.hexpand = true;
            label.halign = Gtk.Align.CENTER;
            label.justify = Gtk.Justification.CENTER;
            label.margin_top = 4;
            label.margin_bottom = 4;
            label.wrap = true;
            /* WORD wrapping alone cannot break a long token (an address, a
               fingerprint), so it would widen the list past a narrow screen. */
            label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            if (Webxdc.AVAILABLE && msg.webxdc_parent_id > 0) {
                label.remove_css_class ("dim-label");
                label.add_css_class ("accent");
                var button = new Gtk.Button ();
                button.add_css_class ("flat");
                button.add_css_class ("webxdc-info");
                button.hexpand = true;
                button.halign = Gtk.Align.CENTER;
                button.child = label;
                connect_action_button (button, "webxdc-info");
                append (button);
            } else {
                append (label);
            }
        }

        internal Gtk.Button build_call_answer_button (bool video) {
            var button = new Gtk.Button.with_label (_("Answer call"));
            button.add_css_class ("suggested-action");
            button.add_css_class ("pill");
            button.halign = Gtk.Align.CENTER;
            button.margin_bottom = 4;
            connect_action_button (button, video ? "answer-video-call" : "answer-call");
            return button;
        }

        private static Gtk.Widget build_video_preview (Message msg) {
            var overlay = new Gtk.Overlay ();

            overlay.child = build_video_paintable (msg);

            var play_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            play_box.add_css_class ("message-video-play");
            play_box.halign = Gtk.Align.CENTER;
            play_box.valign = Gtk.Align.CENTER;
            play_box.tooltip_text = msg.has_local_file ? _("Play video")
                : _("Download attachment");

            if (msg.is_downloading_full_message) {
                var spinner = new Gtk.Spinner ();
                spinner.start ();
                play_box.append (spinner);
            } else {
                var play = new Gtk.Image.from_icon_name (msg.has_local_file
                    ? "media-playback-start-symbolic" : "folder-download-symbolic");
                play.pixel_size = 20;
                play_box.append (play);
            }
            overlay.add_overlay (play_box);

            if (msg.file_name != null && msg.file_name.length > 0) {
                var name = new Gtk.Label (msg.file_name);
                name.add_css_class ("message-video-name");
                name.ellipsize = Pango.EllipsizeMode.MIDDLE;
                name.max_width_chars = 30;
                name.halign = Gtk.Align.START;
                name.valign = Gtk.Align.END;
                name.xalign = 0;
                name.margin_start = 8;
                name.margin_end = 8;
                name.margin_bottom = 6;
                overlay.add_overlay (name);
            }

            int width = 260, height = 150;
            if (msg.dimensions_width > 0 && msg.dimensions_height > 0) {
                double scale = double.min (1.0, double.min (
                    260.0 / msg.dimensions_width, 200.0 / msg.dimensions_height));
                width = int.max (1, (int) (msg.dimensions_width * scale));
                height = int.max (1, (int) (msg.dimensions_height * scale));
            }
            var frame = new ScaledPreviewFrame (width, height, "message-video-frame");
            // Captions and download controls may be wider than the video.
            // Keep the frame bounded and let the overlay fill it completely.
            frame.halign = Gtk.Align.START;
            frame.valign = Gtk.Align.START;
            frame.child = overlay;
            return frame;
        }

        private static Gtk.Widget build_video_paintable (Message msg) {
            Gtk.Picture preview;
            if (msg.has_local_file) {
#if WINDOWS || ANDROID || SAILFISHOS
                var media = Gtk.MediaFile.for_filename (msg.file_path);
                media.set_muted (true);
                media.pause ();
                preview = new Gtk.Picture.for_paintable (media);
#else
                preview = new Gtk.Picture ();
                VideoThumbnail.bind (preview, msg.file_path);
#endif
            } else {
                preview = new Gtk.Picture.for_paintable (
                    Gdk.Paintable.empty (260, 150));
            }
            preview.alternative_text = msg.display_file_name ("video");
            preview.can_shrink = true;
            preview.content_fit = Gtk.ContentFit.COVER;
            preview.add_css_class ("message-video-bg");
            return preview;
        }

        private Gtk.Widget build_audio_player (Message msg) {
            if (!msg.has_local_file)
                return build_file_indicator (msg);
            return new AudioPlayer (msg, account_id);
        }

        private static Gtk.Box build_file_indicator (Message msg) {
            var file_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            file_box.add_css_class ("message-attachment");

            var icon = new Gtk.Image.from_icon_name ("mail-attachment-symbolic");
            icon.pixel_size = 16;
            file_box.append (icon);

            var fname = new Gtk.Label (msg.display_file_name ());
            fname.add_css_class ("dim-label");
            fname.ellipsize = Pango.EllipsizeMode.MIDDLE;
            fname.max_width_chars = 28;
            file_box.append (fname);

            return file_box;
        }

        private static Gtk.Widget? build_tick_indicator (Message msg) {
            Gtk.Widget indicator;
            string extra_class;
            string tooltip;

            if (msg.is_failed) {
                indicator = new Gtk.Label ("⚠");
                extra_class = "message-tick-failed";
                tooltip = _("Sending failed");
            } else if (msg.is_read) {
                indicator = build_status_icon ("parla-message-read-symbolic");
                extra_class = "message-tick-read";
                tooltip = _("Read");
            } else if (msg.is_delivered) {
                indicator = build_status_icon ("parla-message-delivered-symbolic");
                extra_class = "message-tick";
                tooltip = _("Delivered");
            } else if (msg.is_pending) {
                indicator = build_status_icon ("parla-message-sending-symbolic");
                extra_class = "message-tick";
                tooltip = _("Sending…");
            } else {
                return null;
            }

            indicator.add_css_class ("message-time");
            indicator.add_css_class (extra_class);
            indicator.tooltip_text = tooltip;
            return indicator;
        }

        private static Gtk.Image build_status_icon (string icon_name) {
            var icon = new Gtk.Image.from_icon_name (icon_name);
            icon.pixel_size = 16;
            return icon;
        }

        private static Gtk.Label build_pin_indicator (Message msg) {
            var pin = new Gtk.Label ("📌");
            pin.add_css_class ("message-pin");
            pin.tooltip_text = _("Pinned");
            msg.bind_property ("is-pinned", pin, "visible",
                               BindingFlags.SYNC_CREATE);
            return pin;
        }

        private Gtk.Button build_quote_block (Message msg,
                                               int max_width_chars, int lines) {
            var btn = new Gtk.Button ();
            btn.add_css_class ("flat");
            btn.add_css_class ("quote-block");
            if (msg.quote_msg_id > 0) {
                btn.set_data<int> ("parla-message-row-quote-id",
                                   msg.quote_msg_id);
                Signal.connect_object (btn, "clicked",
                    (Callback) on_quote_clicked, this, (ConnectFlags) 0);
            }
            bool stacked = lines > 1
                && msg.quote_sender_name != null && msg.quote_sender_name.length > 0;
            if (stacked) {
                var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
                var s = new Gtk.Label (msg.quote_sender_name);
                s.add_css_class ("quote-sender");
                s.halign = Gtk.Align.START; s.xalign = 0;
                box.append (s);
                var t = new Gtk.Label (msg.quote_text);
                t.add_css_class ("quote-text");
                t.halign = Gtk.Align.START; t.xalign = 0;
                t.ellipsize = Pango.EllipsizeMode.END;
                t.max_width_chars = max_width_chars; t.lines = lines;
                box.append (t);
                btn.child = box;
            } else {
                string prefix = msg.quote_sender_name != null
                    && msg.quote_sender_name.length > 0
                    ? msg.quote_sender_name + ": " : "";
                var t = new Gtk.Label (prefix + msg.quote_text);
                t.add_css_class ("quote-text");
                t.halign = Gtk.Align.START; t.xalign = 0;
                t.ellipsize = Pango.EllipsizeMode.END;
                t.max_width_chars = max_width_chars; t.lines = lines;
                btn.child = t;
            }
            return btn;
        }

        private static void on_quote_clicked (Gtk.Button button,
                                              MessageRow row) {
            int quoted_id = button.get_data<int> (
                "parla-message-row-quote-id");
            if (quoted_id > 0) row.quote_clicked (quoted_id);
        }

        /** Message body widget with markdown + link markup. Shared by both row styles. */
        /* Half of the daemon's DC_DESIRED_TEXT_LEN (38 lines x 100 chars).
           Parla owns the collapsed-preview length; the core constant is baked
           into the prebuilt deltachat-rpc-server and can't be tuned at runtime. */
        private const long PREVIEW_MAX_CHARS = 1000;

        /** Trim a long body for the collapsed preview, cutting at the last line
         * break before the cap when there is one so markup stays balanced. */
        private static string collapsed_preview (string text) {
            if (text.char_count () <= PREVIEW_MAX_CHARS) return text;
            string head = text.substring (0, text.index_of_nth_char (
                PREVIEW_MAX_CHARS));
            int nl = head.last_index_of_char ('\n');
            if (nl > head.length / 2) head = head.substring (0, nl);
            return head + "…";
        }

        private Gtk.Widget build_text_widget (Message msg, int max_width_chars) {
            string? action_sender = action_text != null
                ? effective_sender_name (msg).replace ("\n", " ").replace ("\r", " ")
                : null;
            Gtk.Widget body;
            if (msg.full_message_expanded && msg.full_message_text != null) {
                /* The full body has different line offsets than the preview,
                   so its rendered task glyphs intentionally are read-only. */
                body = build_markup_label (action_text ?? msg.full_message_text,
                    max_width_chars, 0, mention_roster, action_sender);
            } else if (!msg.full_message_expanded && msg.has_full_message_action
                    && (msg.text ?? "").char_count () > PREVIEW_MAX_CHARS) {
                /* Collapsed preview of a long/rich message: cap it so the
                   bubble stays small — the rest is behind Expand / View. */
                body = build_markup_label (collapsed_preview (action_text ?? msg.text ?? ""),
                    max_width_chars, 0, mention_roster, action_sender);
            } else {
                string text = action_text ?? msg.text ?? "";
                var blocks = Markdown.mode == MarkdownMode.ENABLED
                    ? build_text_with_markdown_blocks (msg, text, max_width_chars,
                        action_sender) : null;
                body = blocks ?? build_markup_label (text, max_width_chars,
                    action_sender == null ? emoji_only_count (text) : 0,
                    mention_roster, action_sender);
            }

            if (!msg.has_full_message_action && !msg.is_downloading_full_message) return body;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            box.halign = Gtk.Align.FILL;
            box.append (body);

            if (msg.is_downloading_full_message || msg.full_message_loading) {
                string status_text = msg.full_message_loading
                    ? _("Loading full message…")
                    : (msg.has_file
                        ? _("Downloading attachment...")
                        : _("Downloading full message..."));
                var status = new Gtk.Label (status_text);
                status.add_css_class ("message-full-text-status");
                status.halign = Gtk.Align.START;
                status.xalign = 0;
                box.append (status);
            } else {
                var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
                actions.halign = Gtk.Align.FILL;
                actions.hexpand = true;

                var toggle_btn = new Gtk.Button.with_label (
                    msg.can_download_full_message
                        ? (msg.has_file
                            ? _("Download attachment")
                            : _("Download full message"))
                        : (msg.full_message_expanded
                            ? _("Collapse")
                            : _("Expand")));
                toggle_btn.add_css_class ("flat");
                toggle_btn.add_css_class ("message-full-text-button");
                toggle_btn.set_cursor_from_name ("pointer");
                toggle_btn.halign = Gtk.Align.START;
                /* Don't grab focus on click: inside the ListView that scrolls
                   the button into view mid-press and eats the first click. */
                toggle_btn.focus_on_click = false;
                Signal.connect_object (toggle_btn, "clicked",
                    (Callback) on_full_message_clicked,
                    this, (ConnectFlags) 0);
                actions.append (toggle_btn);

                if (!msg.can_download_full_message) {
                    var view_btn = new Gtk.Button.with_label (
                        _("View full message"));
                    view_btn.add_css_class ("flat");
                    view_btn.add_css_class ("message-full-text-button");
                    view_btn.set_cursor_from_name ("pointer");
                    view_btn.hexpand = true;
                    view_btn.halign = Gtk.Align.END;
                    view_btn.focus_on_click = false;
                    Signal.connect_object (view_btn, "clicked",
                        (Callback) on_full_message_view_clicked,
                        this, (ConnectFlags) 0);
                    actions.append (view_btn);
                }
                box.append (actions);
            }
            return box;
        }

        private static void on_full_message_clicked (Gtk.Button button,
                                                     MessageRow row) {
            row.full_message_requested (row.message_id);
        }

        private static void on_full_message_view_clicked (Gtk.Button button,
                                                          MessageRow row) {
            row.full_message_view_requested (row.message_id);
        }

        private static Gtk.Label build_markup_label (string raw,
                                                     int max_width_chars,
                                                     int emoji_count = 0,
                                                     MentionRoster? roster = null,
                                                     string? action_sender = null) {
            bool enlarged = emoji_count == 1 || emoji_count == 2;
            string spread = spread_adjacent_emoji (raw, enlarged);
            string separator = spread.length > 0 ? " " : "";
            var text = new Gtk.Label (action_sender == null ? spread
                : "* " + action_sender + separator + spread);
            try {
                string markup = roster != null
                    ? Mentions.render_markup (spread, roster)
                    : Markdown.format (spread);
                if (action_sender != null) {
                    markup = "* <b>" + Markup.escape_text (action_sender)
                        + "</b>" + separator + markup;
                }
                var probe = /<\/?a(\s[^>]*)?>/.replace (markup, -1, 0, "");
                Pango.AttrList attrs;
                string parsed;
                unichar accel;
                Pango.parse_markup (probe, -1, 0, out attrs, out parsed, out accel);
                text.set_markup (markup);
                if (markup.contains ("<a ")) MessageLinks.attach (text);
            } catch {
                /* fallback: plain text already in label */
	    }
            text.wrap = !enlarged;
            text.wrap_mode = Pango.WrapMode.WORD_CHAR;
            text.halign = Gtk.Align.START; text.xalign = 0;
            make_label_selectable (text);
            if (action_sender != null) text.add_css_class ("message-action");
            if (emoji_count == 1) text.add_css_class ("message-big-emoji");
            else if (emoji_count == 2) text.add_css_class ("message-medium-emoji");
            if (max_width_chars > 0) text.max_width_chars = max_width_chars;
            connect_label_links (text);
            return text;
        }

        private static void connect_label_links (Gtk.Label text) {
            /* Delta Chat invite links join in-app instead of bouncing through a
               browser; everything else falls through to the default handler. */
            Signal.connect_object (text, "activate-link",
                (Callback) on_label_activate_link,
                text, (ConnectFlags) 0);
        }

        private static bool on_label_activate_link (Gtk.Label sender,
                                                    string uri,
                                                    Gtk.Label text) {
            if (uri.has_prefix ("parla-mention:") &&
                    text.get_root () is Dc.Window) {
                ((Dc.Window) text.get_root ()).open_mention (uri);
                return true;
            }
            if (is_delta_invite_uri (uri) &&
                    text.get_root () is Dc.Window) {
                ((Dc.Window) text.get_root ()).handle_invite_uri (uri);
                return true;
            }
            return false;
        }

        private Gtk.Widget? build_text_with_markdown_blocks (Message msg,
                                                             string raw,
                                                             int max_width_chars,
                                                             string? action_sender) {
            var lines = raw.split ("\n");
            var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            body.halign = Gtk.Align.FILL;
            body.hexpand = true;

            bool found_block = false;
            string? open_fence = null;
            int text_start = 0;
            for (int i = 0; i < lines.length;) {
                string? fence = code_fence_marker (lines[i]);
                if (open_fence != null) {
                    if (fence == open_fence) open_fence = null;
                    i++;
                    continue;
                }
                if (fence != null) {
                    open_fence = fence;
                    i++;
                    continue;
                }

                int end;
                MarkdownTableBlock? table = parse_table_at (lines, i, out end);
                if (table != null) {
                    append_text_block (body, lines, text_start, i, max_width_chars,
                                       action_sender);
                    body.append (build_table_grid (table, max_width_chars));
                    found_block = true;
                    i = end;
                    text_start = i;
                    continue;
                }

                bool checked;
                int marker_start;
                int content_start;
                if (Markdown.parse_task_checkbox (lines[i], out checked,
                                                  out marker_start,
                                                  out content_start)
                    && (i > 0 || action_sender == null)) {
                    append_text_block (body, lines, text_start, i, max_width_chars,
                                       action_sender);
                    body.append (build_task_line (msg, lines[i], i, checked,
                                                  content_start, max_width_chars));
                    found_block = true;
                    i++;
                    text_start = i;
                    continue;
                }

                i++;
            }

            if (!found_block) return null;
            append_text_block (body, lines, text_start, lines.length,
                               max_width_chars, action_sender);
            return body;
        }

        private static string? code_fence_marker (string line) {
            string s = line.strip ();
            if (s.has_prefix ("```")) return "```";
            if (s.has_prefix ("~~~")) return "~~~";
            return null;
        }

        private void append_text_block (Gtk.Box body, string[] lines,
                                        int start, int end,
                                        int max_width_chars,
                                        string? action_sender) {
            string text = join_lines (lines, start, end).strip ();
            string? sender = start == 0 ? action_sender : null;
            if (text.length == 0 && sender == null) return;
            body.append (build_markup_label (text, max_width_chars, 0,
                                             mention_roster, sender));
        }

        private static string join_lines (string[] lines, int start, int end) {
            var sb = new StringBuilder ();
            for (int i = start; i < end; i++) {
                if (i > start) sb.append_c ('\n');
                sb.append (lines[i]);
            }
            return sb.str;
        }

        private Gtk.Widget build_task_line (Message msg, string line, int line_index,
                                            bool checked, int content_start,
                                            int max_width_chars) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            row.add_css_class ("markdown-task-line");
            row.halign = Gtk.Align.FILL;
            row.hexpand = true;

            string glyph = checked ? "✅" : "⬜";
            if (msg.can_edit_text) {
                var toggle = new Gtk.Button.with_label (glyph);
                toggle.add_css_class ("flat");
                toggle.add_css_class ("markdown-task-toggle");
                toggle.valign = Gtk.Align.START;
                toggle.tooltip_text = checked
                    ? _("Mark unchecked")
                    : _("Mark checked");
                string raw = msg.text ?? "";
                int idx = line_index;
                toggle.set_data<string> (TASK_RAW_DATA, raw.dup ());
                toggle.set_data<int> (TASK_INDEX_DATA, idx);
                Signal.connect_object (toggle, "clicked",
                    (Callback) on_task_toggle_clicked,
                    this, (ConnectFlags) 0);
                row.append (toggle);
            } else {
                var mark = new Gtk.Label (glyph);
                mark.add_css_class ("markdown-task-glyph");
                mark.valign = Gtk.Align.START;
                row.append (mark);
            }

            string content = content_start < line.length
                ? line.substring (content_start)
                : "";
            int label_width = max_width_chars > 0
                ? int.max (1, max_width_chars - 4)
                : max_width_chars;
            var label = build_markup_label (content, label_width, 0,
                                            mention_roster);
            label.valign = Gtk.Align.START;
            label.hexpand = true;
            row.append (label);
            return row;
        }

        private static void on_task_toggle_clicked (Gtk.Button button,
                                                    MessageRow row) {
            string? raw = button.get_data<string> (TASK_RAW_DATA);
            int index = button.get_data<int> (TASK_INDEX_DATA);
            if (raw == null) return;
            string? new_text = toggled_task_text (raw, index);
            if (new_text == null) return;
            button.sensitive = false;
            row.checkbox_toggle_requested (row.message_id, new_text);
        }

        private static string? toggled_task_text (string raw, int line_index) {
            var lines = raw.split ("\n");
            if (line_index < 0 || line_index >= lines.length) return null;

            bool checked;
            int marker_start;
            int content_start;
            if (!Markdown.parse_task_checkbox (lines[line_index], out checked,
                                               out marker_start,
                                               out content_start)) {
                return null;
            }

            string line = lines[line_index];
            string replacement = checked ? "[ ]" : "[x]";
            lines[line_index] = line.substring (0, marker_start) +
                replacement + line.substring (marker_start + 3);
            return join_lines (lines, 0, lines.length);
        }

        private static MarkdownTableBlock? parse_table_at (string[] lines,
                                                           int start,
                                                           out int end) {
            end = start;
            if (start + 1 >= lines.length) return null;

            string[]? header = parse_table_row (lines[start]);
            string[]? separator = parse_table_row (lines[start + 1]);
            if (header == null || separator == null) return null;
            if (header.length < 2 || header.length != separator.length) return null;
            if (!is_table_separator (separator)) return null;

            var table = new MarkdownTableBlock (header.length);
            for (int c = 0; c < header.length; c++) {
                table.aligns[c] = table_separator_align (separator[c]);
            }
            table.rows.add (new MarkdownTableRow (header, true));

            end = start + 2;
            while (end < lines.length) {
                string line = lines[end];
                if (line.strip ().length == 0) break;

                string[]? cells = parse_table_row (line);
                if (cells == null || cells.length != header.length) break;
                table.rows.add (new MarkdownTableRow (cells));
                end++;
            }

            return table;
        }

        private static string[]? parse_table_row (string line) {
            string trimmed = line.strip ();
            if (!trimmed.contains ("|")) return null;

            string inner = trimmed;
            if (inner.has_prefix ("|")) {
                inner = inner.substring (1);
            }
            if (inner.has_suffix ("|") && inner.length > 0) {
                inner = inner.substring (0, inner.length - 1);
            }

            var raw = inner.split ("|");
            if (raw.length < 2) return null;

            string[] cells = new string[raw.length];
            for (int i = 0; i < raw.length; i++) {
                cells[i] = raw[i].strip ();
            }
            return cells;
        }

        private static bool is_table_separator (string[] cells) {
            foreach (string cell in cells) {
                string s = cell.strip ();
                int start = s.has_prefix (":") ? 1 : 0;
                int end = s.has_suffix (":") ? s.length - 1 : s.length;
                if (end - start < 3) return false;
                for (int i = start; i < end; i++) {
                    if (s[i] != '-') return false;
                }
            }
            return true;
        }

        private static int table_separator_align (string cell) {
            string s = cell.strip ();
            bool left = s.has_prefix (":");
            bool right = s.has_suffix (":");
            if (left && right) return ALIGN_CENTER;
            if (right) return ALIGN_RIGHT;
            return ALIGN_LEFT;
        }

        private static Gtk.Widget build_table_grid (MarkdownTableBlock table,
                                                    int max_width_chars) {
            var grid = new Gtk.Grid ();
            grid.add_css_class ("markdown-table");
            grid.halign = Gtk.Align.FILL;
            grid.hexpand = true;
            grid.column_spacing = 0;
            grid.row_spacing = 0;

            int columns = table.aligns.length;
            int cell_width = table_cell_width_chars (columns, max_width_chars);

            for (int r = 0; r < table.rows.length; r++) {
                var row = table.rows[r];
                for (int c = 0; c < columns; c++) {
                    var cell = build_table_cell (row.cells[c], cell_width,
                                                 table.aligns[c], row.header);
                    grid.attach (cell, c, r, 1, 1);
                }
            }

            return grid;
        }

        private static int table_cell_width_chars (int columns,
                                                   int max_width_chars) {
            int total = max_width_chars > 0 ? max_width_chars : 84;
            int width = (total - ((columns - 1) * 3)) / columns;
            return int.max (6, int.min (28, width));
        }

        private static Gtk.Widget build_table_cell (string raw, int width_chars,
                                                    int align, bool header) {
            var label = build_markup_label (raw, width_chars);
            label.add_css_class ("markdown-table-cell");
            if (header) label.add_css_class ("markdown-table-header");
            label.valign = Gtk.Align.START;
            label.hexpand = true;
            label.width_chars = int.min (width_chars, 18);
            label.max_width_chars = width_chars;
            label.xalign = align == ALIGN_RIGHT ? 1.0f
                : align == ALIGN_CENTER ? 0.5f : 0.0f;
            label.justify = align == ALIGN_RIGHT ? Gtk.Justification.RIGHT
                : align == ALIGN_CENTER ? Gtk.Justification.CENTER
                : Gtk.Justification.LEFT;
            return label;
        }

        /** Number of emoji when the message is emoji-only (whitespace allowed
            between them), 0 otherwise. */
        private static int emoji_only_count (string? raw) {
            if (raw == null) return 0;
            string text = raw.strip ();
            if (text.length == 0) return 0;

            int index = 0;
            int count = 0;
            while (index < text.length) {
                if (!consume_emoji_sequence (text, ref index)) return 0;
                count++;
                consume_whitespace (text, ref index);
            }
            return count;
        }

        /** Separate enlarged emoji with an en space on every platform.
            Normal-size macOS emoji need a thin space because their glyphs
            draw wider than the advance width Pango measures. */
        public static string spread_adjacent_emoji (string? raw,
                                                   bool enlarged = false) {
            if (raw == null) return "";
            if (!enlarged && !Platform.is_macos ()) return raw;
            var sb = new StringBuilder ();
            int index = 0;
            bool prev_emoji = false;
            while (index < raw.length) {
                int start = index;
                if (consume_emoji_sequence (raw, ref index)) {
                    if (prev_emoji) sb.append_unichar (enlarged ? 0x2002 : 0x2009);
                    sb.append (raw.substring (start, index - start));
                    prev_emoji = true;
                } else {
                    index = start;
                    unichar c;
                    if (!raw.get_next_char (ref index, out c)) break;
                    sb.append_unichar (c);
                    prev_emoji = false;
                }
            }
            return sb.str;
        }

        private static void consume_whitespace (string text, ref int index) {
            while (true) {
                int next = index;
                unichar c;
                if (!text.get_next_char (ref next, out c)) return;
                if (!c.isspace ()) return;
                index = next;
            }
        }

        private static bool consume_emoji_sequence (string text, ref int index) {
            unichar c;
            if (!text.get_next_char (ref index, out c)) return false;

            if (is_keycap_base (c)) {
                consume_variation_selectors (text, ref index);
                return consume_char (text, ref index, 0x20e3);
            }

            if (is_regional_indicator (c)) {
                if (!text.get_next_char (ref index, out c)) return false;
                return is_regional_indicator (c);
            }

            if (!is_emoji_base (c)) return false;
            consume_emoji_modifiers (text, ref index);

            while (consume_char (text, ref index, 0x200d)) {
                if (!text.get_next_char (ref index, out c)) return false;
                if (!is_emoji_base (c)) return false;
                consume_emoji_modifiers (text, ref index);
            }

            return true;
        }

        private static bool consume_char (string text, ref int index, unichar expected) {
            int next = index;
            unichar c;
            if (!text.get_next_char (ref next, out c)) return false;
            if (c != expected) return false;
            index = next;
            return true;
        }

        private static void consume_emoji_modifiers (string text, ref int index) {
            while (consume_variation_selectors (text, ref index)
                   || consume_emoji_modifier (text, ref index)) {
            }
            consume_tag_sequence (text, ref index);
        }

        private static bool consume_variation_selectors (string text, ref int index) {
            bool consumed = false;
            while (true) {
                int next = index;
                unichar c;
                if (!text.get_next_char (ref next, out c)) return consumed;
                if (c != 0xfe0e && c != 0xfe0f) return consumed;
                index = next;
                consumed = true;
            }
        }

        private static bool consume_emoji_modifier (string text, ref int index) {
            int next = index;
            unichar c;
            if (!text.get_next_char (ref next, out c)) return false;
            if (c < 0x1f3fb || c > 0x1f3ff) return false;
            index = next;
            return true;
        }

        private static void consume_tag_sequence (string text, ref int index) {
            int before = index;
            int next = index;
            unichar c;
            bool has_tag = false;
            while (text.get_next_char (ref next, out c)) {
                if (c < 0xe0020 || c > 0xe007e) break;
                index = next;
                has_tag = true;
            }
            if (has_tag && consume_char (text, ref index, 0xe007f)) return;
            index = before;
        }

        private static bool is_keycap_base (unichar c) {
            return c == 0x23 || c == 0x2a || (c >= 0x30 && c <= 0x39);
        }

        private static bool is_regional_indicator (unichar c) {
            return c >= 0x1f1e6 && c <= 0x1f1ff;
        }

        private static bool is_emoji_base (unichar c) {
            return c == 0x00a9 || c == 0x00ae
                || c == 0x203c || c == 0x2049
                || c == 0x2122 || c == 0x2139
                || (c >= 0x2194 && c <= 0x21aa)
                || c == 0x231a || c == 0x231b || c == 0x2328 || c == 0x23cf
                || (c >= 0x23e9 && c <= 0x23f3)
                || (c >= 0x23f8 && c <= 0x23fa)
                || c == 0x24c2
                || c == 0x25aa || c == 0x25ab || c == 0x25b6 || c == 0x25c0
                || (c >= 0x25fb && c <= 0x25fe)
                || (c >= 0x2600 && c <= 0x27bf)
                || c == 0x2934 || c == 0x2935
                || (c >= 0x2b05 && c <= 0x2b55)
                || c == 0x3030 || c == 0x303d || c == 0x3297 || c == 0x3299
                || (c >= 0x1f000 && c <= 0x1faff);
        }

        /** Reaction badge bar, or null when the message has no reactions. */
        private Gtk.Box? build_reactions_box (Message msg) {
            bool has_details = msg.reaction_details != null
                && msg.reaction_details.length > 0;
            if (!has_details &&
                (msg.reactions == null || msg.reactions.length == 0)) {
                return null;
            }

            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            box.add_css_class ("reaction-bar");
            box.halign = Gtk.Align.START;

            if (has_details) {
                for (int i = 0; i < msg.reaction_details.length; i++) {
                    box.append (build_reaction_badge (msg, msg.reaction_details[i]));
                }
                return box;
            }

            foreach (string part in msg.reactions.split (",")) {
                var kv = part.split (":", 2);
                if (kv.length < 2) continue;
                var reaction = new MessageReaction (kv[0]);
                reaction.count = int.parse (kv[1]);
                box.append (build_reaction_badge (msg, reaction));
            }
            return box;
        }

        private Gtk.Widget build_reaction_badge (Message msg,
                                                 MessageReaction reaction) {
            string count = reaction.count.to_string ();
            var badge = new Gtk.Button.with_label (
                reaction.count == 1 ? reaction.emoji
                                    : "%s %s".printf (reaction.emoji, count));
            badge.add_css_class ("flat");
            badge.add_css_class ("reaction-badge");
            badge.tooltip_text = _("Show reactions");

            var popover = build_reaction_popover (msg, reaction);
            badge.set_data<Gtk.Popover> (REACTION_POPOVER_DATA, popover);
            var motion = new Gtk.EventControllerMotion ();
            connect_reaction_popover (badge, motion, popover);
            badge.add_controller (motion);

            return badge;
        }

        private static void connect_reaction_popover (
                Gtk.Button badge, Gtk.EventControllerMotion motion,
                Gtk.Popover popover) {
            Signal.connect_object (badge, "clicked",
                (Callback) on_reaction_clicked,
                popover, (ConnectFlags) 0);
            Signal.connect_object (motion, "enter",
                (Callback) on_reaction_enter,
                popover, (ConnectFlags) 0);
            Signal.connect_object (motion, "leave",
                (Callback) on_reaction_leave,
                popover, (ConnectFlags) 0);
            Signal.connect_object (badge, "destroy",
                (Callback) on_reaction_badge_destroy,
                popover, (ConnectFlags) 0);
            Signal.connect_object (popover, "closed",
                (Callback) on_reaction_popover_closed,
                badge, (ConnectFlags) 0);
        }

        private static void on_reaction_clicked (Gtk.Button badge,
                                                 Gtk.Popover popover) {
            cancel_reaction_popdown (popover);
            show_reaction_popover (badge, popover);
        }

        private static void on_reaction_enter (
                Gtk.EventControllerMotion motion, double x, double y,
                Gtk.Popover popover) {
            cancel_reaction_popdown (popover);
            var badge = motion.widget as Gtk.Button;
            if (badge != null) show_reaction_popover (badge, popover);
        }

        private static void on_reaction_leave (
                Gtk.EventControllerMotion motion, Gtk.Popover popover) {
            cancel_reaction_popdown (popover);
            schedule_reaction_popdown (popover);
        }

        private static void show_reaction_popover (Gtk.Button badge,
                                                    Gtk.Popover popover) {
            if (popover.get_parent () == null) popover.set_parent (badge);
            popover.popup ();
        }

        private static void on_reaction_badge_destroy (Gtk.Button badge,
                                                        Gtk.Popover popover) {
            cancel_reaction_popdown (popover);
            popover.popdown ();
            if (popover.get_parent () == badge) popover.unparent ();
        }

        private static void on_reaction_popover_closed (Gtk.Popover popover,
                                                        Gtk.Button badge) {
            if (popover.get_parent () == badge) popover.unparent ();
        }

        private static void cancel_reaction_popdown (Gtk.Popover popover) {
            uint source_id = popover.get_data<uint> (REACTION_HIDE_DATA);
            if (source_id == 0) return;
            Source.remove (source_id);
            popover.set_data<uint> (REACTION_HIDE_DATA, 0);
        }

        private static void schedule_reaction_popdown (Gtk.Popover popover) {
            WeakRef popover_ref = WeakRef (popover);
            uint source_id = Timeout.add (180, () => {
                var live_popover = popover_ref.get () as Gtk.Popover;
                if (live_popover != null) {
                    live_popover.set_data<uint> (REACTION_HIDE_DATA, 0);
                    live_popover.popdown ();
                }
                return Source.REMOVE;
            });
            popover.set_data<uint> (REACTION_HIDE_DATA, source_id);
        }

        private Gtk.Popover build_reaction_popover (Message msg,
                                                    MessageReaction reaction) {
            var popover = new Gtk.Popover ();
            popover.has_arrow = false;
            popover.autohide = true;
            popover.position = Gtk.PositionType.TOP;

            var pill = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            pill.add_css_class ("reaction-users-pill");

            if (reaction.count > reaction.users.length) {
                var label = new Gtk.Label (ngettext ("%d reaction",
                    "%d reactions", reaction.count).printf (reaction.count));
                label.add_css_class ("reaction-user-name");
                pill.append (label);
            }
            for (int i = 0; i < reaction.users.length; i++) {
                pill.append (build_reaction_user_row (
                    msg, reaction.users[i].contact_id));
            }

            popover.child = pill;
            return popover;
        }

        private Gtk.Widget build_reaction_user_row (Message msg,
                                                    int contact_id) {
            string name;
            string? avatar_path;
            reaction_user_identity (msg, contact_id, out name, out avatar_path);

            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            row.add_css_class ("reaction-user-row");
            var avatar = presence_avatar (22, name, avatar_path, false);
            row.append (profile_avatar (avatar, name, contact_id));

            var label = new Gtk.Label (name);
            label.add_css_class ("reaction-user-name");
            label.ellipsize = Pango.EllipsizeMode.END;
            label.max_width_chars = 26;
            label.xalign = 0;
            row.append (label);
            return row;
        }

        private void reaction_user_identity (Message msg, int contact_id,
                                             out string name,
                                             out string? avatar_path) {
            avatar_path = null;

            if (contact_id == 1) {
                name = self_display_name != null && self_display_name.length > 0
                    ? self_display_name : _("You");
                avatar_path = self_avatar_path;
                return;
            }

            MentionMember? member = reaction_roster != null
                ? reaction_roster.lookup_contact (contact_id) : null;
            if (member != null) {
                name = member.display_name.length > 0
                    ? member.display_name
                    : (member.address.length > 0
                        ? member.address
                        : _("Contact %d").printf (contact_id));
                avatar_path = member.avatar_path;
                return;
            }

            if (!msg.is_outgoing && contact_id > 0 &&
                contact_id == msg.sender_contact_id) {
                string? author = effective_author_name (msg);
                name = author ?? msg.sender_address ?? _("Contact");
                avatar_path = msg.sender_avatar_path;
                return;
            }

            name = contact_id > 0 ? _("Contact %d").printf (contact_id)
                                  : _("Unknown user");
        }

        private static string format_timestamp (int64 ts) {
            if (ts <= 0) return "";
            var dt = new DateTime.from_unix_local (ts);
            return dt.format ("%H:%M");
        }

#if A11Y
        /**
         * One-line description of a message for the accessible name of its
         * list row: sender, date and time, delivery state, flags and the
         * content. Screen readers announce it when the row takes focus.
         */
        internal static string accessible_summary (Message msg, int photo_count = 1) {
            var sb = new StringBuilder ();
            sb.append (msg.is_info_row ? _("Info") : effective_sender_name (msg));
            string? action = msg.get_action_text (
                msg.full_message_expanded ? msg.full_message_text : null);
            if (action != null) {
                sb.append_c (' ').append (action.strip ().replace ("\n", " "));
            }
            if (msg.timestamp > 0) {
                sb.append (", ").append (format_date_label (msg.timestamp))
                  .append (" ").append (format_timestamp (msg.timestamp));
            }
            if (msg.is_outgoing && !msg.is_info_row) {
                if (msg.is_failed) sb.append (_(", sending failed"));
                else if (msg.is_read) sb.append (_(", read"));
                else if (msg.is_delivered) sb.append (_(", delivered"));
                else if (msg.is_pending) sb.append (_(", sending"));
                else sb.append (_(", sent"));
            }
            if (msg.is_forwarded) sb.append (_(", forwarded"));
            if (msg.is_edited) sb.append (_(", edited"));
            if (msg.is_pinned) sb.append (_(", pinned"));
            if (msg.quote_msg_id > 0 || msg.quote_text != null) {
                sb.append (_(", replying to "))
                  .append (msg.quote_sender_name ?? _("a message"));
            }
            string? attachment = photo_count > 1
                ? ngettext ("%d photo", "%d photos", photo_count).printf (photo_count)
                : attachment_summary (msg);
            if (attachment != null) sb.append (": ").append (attachment);
            if (action == null) {
                if (msg.has_text) {
                    sb.append (attachment != null ? ", " : ": ");
                    sb.append (msg.text.strip ().replace ("\n", " "));
                } else if (attachment == null) {
                    sb.append (": ").append (_("empty message"));
                }
            }
            if (msg.reactions != null && msg.reactions.length > 0) {
                sb.append (_(", reactions: ")).append (msg.reactions);
            }
            return sb.str;
        }

        private static string? attachment_summary (Message msg) {
            if (msg.is_vcard ()) return _("contact %s").printf (
                msg.vcard_contact != null ? msg.vcard_contact.name : msg.display_file_name ());
            if (msg.is_webxdc ()) return _("app %s").printf (msg.file_name ?? "");
            if (!msg.has_file) return null;
            if (msg.is_sticker_file () || msg.is_video_sticker_file ()) {
                return _("sticker");
            }
            if (msg.is_image_file ()) return _("photo");
            if (msg.is_video_file ()) return _("video");
            if ((msg.view_type ?? "").down () == "voice") return _("voice message");
            if (msg.is_audio_file ()) return _("audio");
            return _("file %s").printf (msg.file_name ?? "");
        }
#endif

        /** Separate the unread messages captured when this chat was opened. */
        internal static Gtk.Widget build_unread_separator () {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            box.add_css_class ("unread-separator");
            box.margin_top = box.margin_bottom = 8;
            var before = new Gtk.Separator (Gtk.Orientation.HORIZONTAL);
            before.hexpand = true;
            before.valign = Gtk.Align.CENTER;
            var after = new Gtk.Separator (Gtk.Orientation.HORIZONTAL);
            after.hexpand = true;
            after.valign = Gtk.Align.CENTER;
            var label = new Gtk.Label (_("Unread messages"));
            label.add_css_class ("accent");
            label.add_css_class ("heading");
            label.add_css_class ("caption");
            box.append (before);
            box.append (label);
            box.append (after);
            return box;
        }

        /** Build a centered date-separator label, styled like info rows. */
        internal static Gtk.Widget build_date_separator (int64 ts) {
            var label = new Gtk.Label (format_date_label (ts));
            label.add_css_class ("dim-label");
            label.add_css_class ("caption");
            label.hexpand = true;
            label.halign = Gtk.Align.CENTER;
            label.justify = Gtk.Justification.CENTER;
            label.margin_top = 8;
            label.margin_bottom = 4;
            return label;
        }

        /** True when two unix timestamps fall on the same calendar day. */
        internal static bool same_day (int64 ts1, int64 ts2) {
            if (ts1 <= 0 || ts2 <= 0) return false;
            return Dc.same_day (new DateTime.from_unix_local (ts1), new DateTime.from_unix_local (ts2));
        }

    }

}
