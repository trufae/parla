namespace Dc {

    /** Import images and manage local sticker packs and their stickers. */
    public class StickerManagerDialog : Adw.Dialog {

        private const int THUMB_SIZE = 96;

        private unowned Window app_window;
        private Gtk.DropDown pack_dropdown;
        private Gtk.FlowBox sticker_grid;
        private Gtk.Label placeholder;
        private Gtk.Button rename_pack_btn;
        private Gtk.Button delete_pack_btn;
        private string[] packs = {};
        private bool syncing_packs = false;

        public StickerManagerDialog (Window window) {
            this.app_window = window;
            this.title = _("Stickers");
            this.content_width = 420;
            this.content_height = 520;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            var header = new Adw.HeaderBar ();
            header.show_end_title_buttons = true;
            box.append (header);

            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            content.margin_start = 16;
            content.margin_end = 16;
            content.margin_top = 12;
            content.margin_bottom = 16;

            /* [+] to create a pack, the pack selector, [-] to delete it */
            var pack_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var add_pack_btn = new Gtk.Button.from_icon_name (
                "list-add-symbolic");
            add_pack_btn.tooltip_text = _("Create a new sticker pack");
            add_pack_btn.clicked.connect (() => {
                prompt_new_pack.begin (this, (obj, res) => {
                    var pack = prompt_new_pack.end (res);
                    if (pack != null) add_session_pack (pack);
                });
            });
            pack_row.append (add_pack_btn);

            pack_dropdown = new Gtk.DropDown.from_strings ({});
            pack_dropdown.hexpand = true;
            pack_dropdown.notify["selected"].connect (() => {
                if (!syncing_packs) reload_stickers ();
            });
            pack_row.append (pack_dropdown);

            rename_pack_btn = new Gtk.Button.from_icon_name (
                "document-edit-symbolic");
            rename_pack_btn.tooltip_text = _("Rename the selected pack");
            rename_pack_btn.clicked.connect (() => on_rename_pack.begin ());
            pack_row.append (rename_pack_btn);

            delete_pack_btn = new Gtk.Button.from_icon_name (
                "list-remove-symbolic");
            delete_pack_btn.tooltip_text =
                _("Delete the selected pack and all of its stickers");
            delete_pack_btn.clicked.connect (() => { on_delete_pack.begin (); });
            pack_row.append (delete_pack_btn);
            content.append (pack_row);

            var import_btn = new Gtk.Button.with_label (_("Import Sticker…"));
            import_btn.halign = Gtk.Align.START;
            import_btn.clicked.connect (() => import_sticker.begin ());
            content.append (import_btn);

            /* Sticker list */
            placeholder = new Gtk.Label ("");
            placeholder.add_css_class ("dim-label");
            placeholder.wrap = true;
            placeholder.justify = Gtk.Justification.CENTER;
            placeholder.margin_top = 24;
            placeholder.margin_bottom = 24;
            placeholder.margin_start = 12;
            placeholder.margin_end = 12;

            sticker_grid = new Gtk.FlowBox ();
            sticker_grid.selection_mode = Gtk.SelectionMode.NONE;
            sticker_grid.min_children_per_line = 3;
            sticker_grid.max_children_per_line = 3;
            sticker_grid.homogeneous = true;
            sticker_grid.column_spacing = 8;
            sticker_grid.row_spacing = 8;
            sticker_grid.valign = Gtk.Align.START;

            /* FlowBox has no ListBox-style placeholder, so keep the label
               beside it and toggle its visibility */
            var grid_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            grid_box.append (placeholder);
            grid_box.append (sticker_grid);

            var scroll = new Gtk.ScrolledWindow ();
            scroll.vexpand = true;
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = grid_box;
            content.append (scroll);

            box.append (content);
            var toasts = new Adw.ToastOverlay ();
            toasts.child = box;
            this.child = toasts;

            reload_packs (null);
        }

        private async void import_sticker () {
            string? pack = selected_pack ();
            var file = yield pick_image_file (app_window,
                _("Select a Sticker for the Pack"), true);
            if (file == null || get_root () == null) return;
            if (!AttachmentTypes.is_tgs (file.path, file.name)) {
                int width, height;
                if (Gdk.Pixbuf.get_file_info (file.path, out width, out height) == null) {
#if GLOTTIE
                    show_error (this, _("Select a supported image or TGS sticker."));
#else
                    show_error (this, _("Select a supported image."));
#endif
                    return;
                }
            }
            if (pack == null) {
                pack = yield prompt_new_pack (this);
                if (pack == null || get_root () == null) return;
            }
            try {
                add_sticker (app_window, pack, file.path, file.name);
                add_session_pack (pack);
            } catch (Error e) {
                show_error (this, _("Could not add sticker: ") + e.message);
            }
        }

        /* ---- pack picker prompts (also used from the message menu) ---- */

        public static async string? prompt_new_pack (Gtk.Widget parent) {
            string? name = yield prompt_text (parent, _("New Sticker Pack"),
                _("Name for the new sticker pack."), _("Create"), "", _("Pack name"));
            return name != null ? StickerStore.sanitize_pack_name (name) : null;
        }

        /** Ask for the destination pack (existing or new) and copy the
            sticker file into it. */
        public static void prompt_add_sticker (Window window, Message message) {
            string[] packs = StickerStore.list_packs ();
            string path = message.file_path;
            string? name = null;
            if (message.is_tgs_sticker_file ()) {
                name = message.display_file_name (Path.get_basename (path));
                if (!AttachmentTypes.is_tgs (name)) name += ".tgs";
            }

            var d = new Adw.AlertDialog (_("Add Sticker"),
                _("Choose a sticker pack."));
            d.add_response ("cancel", _("Cancel"));
            d.add_response ("add", _("Add"));
            d.set_response_appearance ("add",
                Adw.ResponseAppearance.SUGGESTED);
            d.default_response = "add";
            d.close_response = "cancel";

            string[] choices = packs;
            choices += _("New pack…");
            var dropdown = new Gtk.DropDown.from_strings (choices);
            dropdown.selected = 0;

            var entry = new Gtk.Entry ();
            entry.placeholder_text = _("New pack name");
            entry.activates_default = true;
            entry.visible = packs.length == 0;
            dropdown.notify["selected"].connect (() => {
                entry.visible = dropdown.selected == packs.length;
            });

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            box.append (dropdown);
            box.append (entry);
            d.extra_child = box;

            d.response.connect ((r) => {
                if (r != "add") return;
                string? pack;
                if (dropdown.selected < packs.length) {
                    pack = packs[dropdown.selected];
                } else {
                    pack = StickerStore.sanitize_pack_name (entry.text);
                    if (pack == null) {
                        window.show_toast (
                            _("Enter a name for the new sticker pack"));
                        return;
                    }
                }
                try {
                    add_sticker (window, pack, path, name);
                } catch (Error e) {
                    show_error (window, _("Could not add sticker: ") + e.message);
                }
            });
            d.present (window);
        }

        private static void add_sticker (Window window, string pack, string path,
                                         string? name = null) throws Error {
            if (AttachmentTypes.is_tgs (path, name))
#if GLOTTIE
                new TgsSticker (path, 1);
#else
                throw new IOError.NOT_SUPPORTED (_("TGS stickers are not supported in this build."));
#endif
            window.show_toast (
                StickerStore.add_sticker (pack, path, name)
                    ? _("Sticker added to \"%s\"").printf (pack)
                    : _("Sticker is already in \"%s\"").printf (pack));
        }

        /* ---- pack and sticker lists ---- */

        private void reload_packs (string? select_pack) {
            show_packs (StickerStore.list_packs (), select_pack);
        }

        /* Packs exist on disk only through their stickers' file names, so a
           freshly created pack lives in the dropdown alone until its first
           sticker arrives. */
        private void add_session_pack (string pack) {
            bool known = false;
            foreach (string existing in packs) {
                if (existing == pack) known = true;
            }
            if (!known) packs += pack;
            show_packs (packs, pack);
        }

        private void show_packs (string[] new_packs, string? select_pack) {
            string? want = select_pack ?? selected_pack ();
            packs = new_packs;

            syncing_packs = true;
            pack_dropdown.model = new Gtk.StringList (packs);
            for (uint i = 0; i < packs.length; i++) {
                if (packs[i] == want) {
                    pack_dropdown.selected = i;
                    break;
                }
            }
            syncing_packs = false;

            pack_dropdown.sensitive = packs.length > 0;
            rename_pack_btn.sensitive = packs.length > 0;
            delete_pack_btn.sensitive = packs.length > 0;
            reload_stickers ();
        }

        private string? selected_pack () {
            uint sel = pack_dropdown.selected;
            return packs.length > 0 && sel < packs.length ? packs[sel] : null;
        }

        private void reload_stickers () {
            Gtk.FlowBoxChild? child;
            while ((child = sticker_grid.get_child_at_index (0)) != null) {
                sticker_grid.remove (child);
            }

            string? pack = selected_pack ();
            if (pack == null) {
                placeholder.label =
                    _("No sticker packs yet. Import an image to create one.");
                placeholder.visible = true;
                return;
            }
            var stickers = StickerStore.list_stickers (pack);
            placeholder.label = _("This pack has no stickers yet.");
            placeholder.visible = stickers.length == 0;
            foreach (Sticker sticker in stickers) {
                sticker_grid.append (build_sticker_card (sticker));
            }
        }

        private Gtk.Widget build_sticker_card (Sticker sticker) {
            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            card.add_css_class ("card");

            var thumb = sticker_thumbnail (
                StickerStore.sticker_path (sticker.file_name),
                int.max (1, app_window.get_scale_factor ()), THUMB_SIZE);
            thumb.halign = Gtk.Align.CENTER;
            thumb.margin_top = 8;
            thumb.margin_start = 8;
            thumb.margin_end = 8;
            card.append (thumb);

            /* Tapping the emoji opens the picker to change it */
            var emoji_btn = new Gtk.Button ();
            emoji_btn.halign = Gtk.Align.CENTER;
            emoji_btn.margin_bottom = 6;
            emoji_btn.add_css_class ("flat");
            emoji_btn.tooltip_text = _("Emoji associated with this sticker");
            if (sticker.emoji.length > 0) emoji_btn.label = sticker.emoji;
            else emoji_btn.icon_name = "face-smile-symbolic";
            emoji_btn.clicked.connect (() => {
                pick_emoji (sticker, emoji_btn);
            });
            card.append (emoji_btn);

            /* Right-click: copy path, move to another pack or delete */
            var context_menu = new ContextMenuGestures (card, app_window.settings);
            context_menu.requested.connect ((x, y, long_press) => {
                show_sticker_menu (sticker, card, x, y);
                return true;
            });
            return card;
        }

        private void pick_emoji (Sticker sticker, Gtk.Button btn) {
            var chooser = create_emoji_chooser ();
            if (chooser == null) {
                app_window.show_toast (_("Emoji picker unavailable"));
                return;
            }
            chooser.emoji_picked.connect ((emoji) => {
                try {
                    /* set_emoji renames the file and updates the Sticker
                       object, so the row stays valid as-is */
                    StickerStore.set_emoji (sticker, emoji);
                    btn.label = emoji;
                } catch (Error e) {
                    show_error (this, _("Could not set emoji: ") + e.message);
                }
            });
            chooser.set_parent (btn);
            unparent_on_close (chooser);
            chooser.popup ();
        }

        private void show_sticker_menu (Sticker sticker,
                                        Gtk.Widget parent,
                                        double x, double y) {
            Gtk.Box vbox;
            var popover = popover_menu (parent, x, y, out vbox);

            var copy_btn = new PopoverButton (popover, _("Copy File Path"));
            copy_btn.selected.connect (() => {
                this.get_clipboard ().set_text (
                    StickerStore.sticker_path (sticker.file_name));
                app_window.show_toast (_("File path copied"));
            });
            vbox.append (copy_btn);
            vbox.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            bool has_move_targets = false;
            foreach (string other in packs) {
                if (other == sticker.pack) continue;
                has_move_targets = true;
                string dest = other;
                var move_btn = new PopoverButton (popover,
                    _("Move to \"%s\"").printf (dest));
                move_btn.selected.connect (() => {
                    try {
                        app_window.show_toast (
                            StickerStore.move_sticker (sticker, dest)
                                ? _("Sticker moved to \"%s\"").printf (dest)
                                : _("Sticker is already in \"%s\"").printf (dest));
                    } catch (Error e) {
                        show_error (this,
                            _("Could not move sticker: ") + e.message);
                    }
                    reload_stickers ();
                });
                vbox.append (move_btn);
            }
            if (has_move_targets) {
                vbox.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            }

            var delete_btn = new PopoverButton (popover, _("Delete…"), true);
            delete_btn.selected.connect (() =>
                confirm_delete_sticker.begin (sticker));
            vbox.append (delete_btn);

            popover.popup ();
        }

        private async void confirm_delete_sticker (Sticker sticker) {
            if (yield confirm_action (this, _("Delete Sticker?"),
                    _("Delete this sticker from \"%s\"? This cannot be undone.")
                        .printf (sticker.pack),
                    "delete", _("Delete"))) {
                StickerStore.delete_sticker (sticker);
                reload_stickers ();
            }
        }

        private async void on_rename_pack () {
            string? pack = selected_pack ();
            if (pack == null) return;
            string? entered = yield prompt_text (this, _("Rename Sticker Pack"),
                _("New name for the pack \"%s\".").printf (pack), _("Rename"), pack);
            if (entered == null) return;
            string? new_pack = StickerStore.sanitize_pack_name (entered);
            if (new_pack == null || new_pack == pack) return;
            try {
                StickerStore.rename_pack (pack, new_pack);
            } catch (Error e) {
                show_error (this, _("Could not rename pack: ") + e.message);
                return;
            }
            /* Rewrite the in-memory list instead of rescanning the disk
               so still-empty session packs survive, deduping in case the
               rename merged two packs */
            string[] updated = {};
            foreach (string existing in packs) {
                string name = existing == pack ? new_pack : existing;
                bool seen = false;
                foreach (string prev in updated) {
                    if (prev == name) seen = true;
                }
                if (!seen) updated += name;
            }
            show_packs (updated, new_pack);
        }

        private async void on_delete_pack () {
            string? pack = selected_pack ();
            if (pack == null) return;
            if (yield confirm_action (this, _("Delete Sticker Pack?"),
                _("Delete the pack \"%s\" and all of its stickers? This cannot be undone.")
                    .printf (pack),
                "delete", _("Delete Pack"))) {
                StickerStore.delete_pack (pack);
                reload_packs (null);
            }
        }
    }
}
