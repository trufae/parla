namespace Dc {

    /**
     * Image viewer shared by conversations, the gallery and chat info.
     * Arrow keys, hjkl and the floating buttons navigate. Escape, q or
     * a click outside the buttons closes the viewer.
     */
    public class ImageViewer : Object {

        public Gtk.Widget widget { get; private set; }

        private unowned Window? window = null;
        private Gtk.Window? fullscreen_window;
        private Gtk.Overlay? inline_parent;
        private Gtk.Picture picture;
        private Gtk.Button prev_btn;
        private Gtk.Button next_btn;

        private string[] paths = {};
        private int index = -1;
        private string? tgs_path;

        public bool visible {
            get { return widget.visible; }
        }

        public ImageViewer () {
            picture = new Gtk.Picture ();
            picture.content_fit = Gtk.ContentFit.CONTAIN;
            picture.hexpand = true;
            picture.vexpand = true;

            var overlay = new Gtk.Overlay ();
            overlay.add_css_class ("image-viewer-overlay");
            overlay.hexpand = true;
            overlay.vexpand = true;
            overlay.child = picture;
            overlay.focusable = true;
            overlay.can_focus = true;
            overlay.visible = false;

            prev_btn = new Gtk.Button ();
            prev_btn.icon_name = "go-previous-symbolic";
            prev_btn.add_css_class ("circular");
            prev_btn.add_css_class ("osd");
            prev_btn.halign = Gtk.Align.START;
            prev_btn.valign = Gtk.Align.CENTER;
            prev_btn.margin_start = 12;
            prev_btn.visible = false;
            prev_btn.clicked.connect (() => { go_prev (); });
            overlay.add_overlay (prev_btn);

            next_btn = new Gtk.Button ();
            next_btn.icon_name = "go-next-symbolic";
            next_btn.add_css_class ("circular");
            next_btn.add_css_class ("osd");
            next_btn.halign = Gtk.Align.END;
            next_btn.valign = Gtk.Align.CENTER;
            next_btn.margin_end = 12;
            next_btn.visible = false;
            next_btn.clicked.connect (() => { go_next (); });
            overlay.add_overlay (next_btn);

            widget = overlay;

            /* Left click anywhere (outside the buttons) closes. */
            var click = new Gtk.GestureClick ();
            click.button = 1;
            click.released.connect ((n, x, y) => {
                /* Don't close if the click landed on a navigation button. */
                var picked = widget.pick (x, y, Gtk.PickFlags.DEFAULT);
                for (var w = picked; w != null; w = w.get_parent ()) {
                    if (w == prev_btn || w == next_btn) return;
                }
                hide ();
            });
            widget.add_controller (click);
        }

        public void set_window (Window w) {
            this.window = w;
            var context_menu = new ContextMenuGestures (widget, w.settings);
            context_menu.requested.connect ((x, y, long_press) => show_menu (x, y));
        }

        private void toast (string text) {
            if (window != null) window.show_toast (text, fullscreen_window);
        }

        public void show_list (string[] image_paths, int start_index,
                               bool selected_is_tgs = false) {
            if (image_paths.length == 0) return;
            if (start_index < 0 || start_index >= image_paths.length) start_index = 0;
            this.paths = image_paths;
            this.index = start_index;
            tgs_path = selected_is_tgs ? paths[index] : null;
            if (!load_current ()) return;
            if (!visible && window != null && window.settings.fullscreen_images)
                open_fullscreen ();
            widget.visible = true;
            if (fullscreen_window != null) fullscreen_window.present ();
            widget.grab_focus ();
        }

        /* A dialog constrains its overlay even if the main window fills
           the screen. Move the same viewer into a temporary toplevel so
           the original window and dialog keep their size and state. */
        private void open_fullscreen () {
            inline_parent = widget.get_parent () as Gtk.Overlay;
            if (inline_parent != null) inline_parent.remove_overlay (widget);

            fullscreen_window = new Gtk.Window ();
            fullscreen_window.title = _("View image");
            fullscreen_window.transient_for = window;
            fullscreen_window.destroy_with_parent = true;
            fullscreen_window.modal = true;
            fullscreen_window.decorated = false;
            fullscreen_window.child = new Adw.ToastOverlay () { child = widget };
            fullscreen_window.close_request.connect (() => {
                hide ();
                return true;
            });
            var keys = new Gtk.EventControllerKey ();
            keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            keys.key_pressed.connect ((keyval, code, state) => handle_key (keyval, state));
            ((Gtk.Widget) fullscreen_window).add_controller (keys);
            var surface = window.get_surface ();
            var monitor = surface != null
                ? window.get_display ().get_monitor_at_surface (surface) : null;
            if (monitor != null) fullscreen_window.fullscreen_on_monitor (monitor);
            else fullscreen_window.fullscreen ();
        }

        /**
         * Swaps the navigation list without disturbing what is on screen:
         * the entry matching the currently shown path becomes the new
         * position. Used once the full chat media list arrives after the
         * viewer was opened from the (partially loaded) conversation.
         */
        public void replace_list (string[] image_paths) {
            if (!widget.visible || index < 0 || index >= paths.length) return;
            string current = paths[index];
            int found = -1;
            for (int i = 0; i < image_paths.length; i++) {
                if (image_paths[i] == current) { found = i; break; }
            }
            if (found < 0) return;
            paths = image_paths;
            index = found;
            update_nav_buttons ();
        }

        /** Path of the image currently on screen, or null when hidden. */
        public string? current_path {
            get {
                if (!widget.visible || index < 0 || index >= paths.length)
                    return null;
                return paths[index];
            }
        }

        private static void close_fullscreen (Gtk.Window viewer) {
#if MACOS
            /* AppKit can ignore an exit request during the entry animation.
               Hide immediately and retry for up to a second so it can
               restore the native frame before we destroy the GDK surface. */
            viewer.unfullscreen ();
            if (viewer.is_fullscreen ()) {
                viewer.modal = false;
                MacosTray.set_native_window_alpha (viewer, 0);
                int retries = 10;
                Timeout.add (100, () => {
                    if (!viewer.get_mapped ()) return Source.REMOVE;
                    if (viewer.is_fullscreen ()) viewer.unfullscreen ();
                    if (viewer.is_fullscreen () && --retries > 0) return Source.CONTINUE;
                    viewer.destroy ();
                    return Source.REMOVE;
                });
                return;
            }
#endif
            viewer.destroy ();
        }

        public void hide () {
            widget.visible = false;
            if (fullscreen_window != null) {
                ((Adw.ToastOverlay) fullscreen_window.child).child = null;
                fullscreen_window.child = null;
                close_fullscreen (fullscreen_window);
                fullscreen_window = null;
                if (inline_parent != null) inline_parent.add_overlay (widget);
                inline_parent = null;
            }
            picture.paintable = null;
            paths = {};
            index = -1;
            tgs_path = null;
            update_nav_buttons ();
        }

        /* Consume unrelated keys too, so they cannot reach the composer. */
        public bool handle_key (uint keyval, Gdk.ModifierType state = 0) {
            switch (keyval) {
            case Gdk.Key.Escape:
            case Gdk.Key.q:
                if ((state & Gtk.accelerator_get_default_mod_mask ()) == 0)
                    hide ();
                break;
            case Gdk.Key.Left:
            case Gdk.Key.h:
            case Gdk.Key.H:
            case Gdk.Key.k:
            case Gdk.Key.K:
            case Gdk.Key.Up:
                go_prev ();
                break;
            case Gdk.Key.Right:
            case Gdk.Key.l:
            case Gdk.Key.L:
            case Gdk.Key.j:
            case Gdk.Key.J:
            case Gdk.Key.Down:
                go_next ();
                break;
            }
            return true;
        }

        private void go_prev () {
            if (index <= 0) return;
            index--;
            load_current ();
        }

        private void go_next () {
            if (index < 0 || index >= paths.length - 1) return;
            index++;
            load_current ();
        }

        private bool load_current () {
            if (index < 0 || index >= paths.length) return false;
            string path = paths[index];
            try {
                if (path == tgs_path || AttachmentTypes.is_tgs (path)) {
                    picture.paintable = new TgsSticker (path, 512).render ();
                } else {
                    var animation = PixbufAnimationCompat.load (path);
                    picture.paintable = texture_from_pixbuf (
                        PixbufAnimationCompat.get_static_image (animation));
                }
                update_nav_buttons ();
                return true;
            } catch (Error e) {
                toast (_("Cannot open image: ") + e.message);
                return false;
            }
        }

        private void update_nav_buttons () {
            prev_btn.visible = index > 0;
            next_btn.visible = index >= 0 && index < paths.length - 1;
        }

        private bool show_menu (double x, double y) {
            if (index < 0 || index >= paths.length) return false;
            string path = paths[index];

            var popover = new Gtk.Popover ();
            var vbox = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            vbox.margin_start = 4;
            vbox.margin_end = 4;
            vbox.margin_top = 4;
            vbox.margin_bottom = 4;
            var save_btn = new PopoverButton (popover, _("Save image"));
            save_btn.selected.connect (() => {
                if (window != null) window.save_attachment.begin (
                    path, Path.get_basename (path), fullscreen_window);
            });
            vbox.append (save_btn);

            popover.child = vbox;
            popover.set_parent (widget);
            popover.set_pointing_to ({ (int) x, (int) y, 1, 1 });
            unparent_on_close (popover);
            popover.popup ();
            return true;
        }
    }
}
