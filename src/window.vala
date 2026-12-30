namespace Dc {

    /* True for links that the SecureJoin flow can act on: the "openpgp4fpr:"
       URI scheme (carried in QR codes / registered as a system handler) and
       the "https://i.delta.chat/" web fallback. Used both to claim clicks on
       in-message links and to recognise URIs passed on the command line. */
    public bool is_delta_invite_uri (string uri) {
        string u = uri.strip ().down ();
        return u.has_prefix ("openpgp4fpr:")
            || u.has_prefix ("https://i.delta.chat/");
    }

    public class Window : Adw.ApplicationWindow {
        private CoreSession core;
        public bool backup_busy { get; private set; default = false; }
        private bool connecting_rpc = false;

        public void hold_backup_task () throws Error {
            if (backup_busy || reconnecting_rpc || connecting_rpc) throw new IOError.BUSY (_("Account storage is busy"));
            backup_busy = true;
            application.hold ();
        }

        public void release_backup_task () {
            backup_busy = false;
            application.release ();
        }

        public async SafeStore.BackupInfo create_account_backup (SafeStore.Backups backups,
                string destination, SafeStore.SecretValue password, Cancellable cancel) throws Error {
            if (backup_busy || reconnecting_rpc || connecting_rpc) throw new IOError.BUSY (_("Account storage is busy"));
            backup_busy = true;
            application.hold ();
            bool paused = false;
            try {
                cancel.set_error_if_cancelled ();
                foreach (var view in views.get_values ()) yield view.prepare_for_backup ();
                Webxdc.close_all ();
                paused = true;
                discard_all_views ();
                yield rpc.stop_gracefully (cancel);
                string path = settings.effective_accounts_path ();
                AccountBackup.validate_layout (path);
                return yield backups.create (path, destination, password, cancel);
            } finally {
                backup_busy = false;
                if (paused) yield reconnect_rpc_server ();
                application.release ();
            }
        }

        public async void use_restored_accounts (string path) throws Error {
            if (backup_busy || reconnecting_rpc || connecting_rpc) throw new IOError.BUSY (_("Account storage is busy"));
            if ((Environment.get_variable ("DC_ACCOUNTS_PATH") ?? "") != "")
                throw new IOError.NOT_SUPPORTED (_("DC_ACCOUNTS_PATH fixes the active folder for this installation. The restored copy is saved, but this setting prevents switching to it."));
            backup_busy = true;
            application.hold ();
            bool paused = false;
            try {
                yield AccountBackup.validate_with_core (path, settings);
                foreach (var view in views.get_values ()) yield view.prepare_for_backup ();
                Webxdc.close_all ();
                paused = true;
                discard_all_views ();
                yield rpc.stop_gracefully ();
                settings.save_restored_accounts_path (path);
            } finally {
                backup_busy = false;
                if (paused) yield reconnect_rpc_server ();
                application.release ();
            }
        }

        /* Layout */
        private Adw.ToastOverlay toast_overlay;
        private ChatSplitView split_view;
        private Adw.HeaderBar sidebar_header;
        private Adw.HeaderBar content_header;
        private Gtk.Label content_status_label;
        private Gtk.MenuButton content_title_button;
        private Gtk.Image content_mute_icon;
        private Gtk.Button content_timer_button;
        private uint header_timer_revision = 0;
        public signal void chat_ephemeral_timer_changed (int acct_id, int chat_id, int64 timer);
        public signal void message_info_changed (int acct_id, int chat_id);
        private Gtk.SearchEntry search_entry;
        private SearchResultsView message_results;
        private uint search_open_generation = 0;
        private Gtk.Box sidebar_box;
        private Gtk.Button sidebar_toggle_btn;
        private Gtk.Button message_search_btn;
        private bool chat_menu_direct;
        private bool chat_menu_calls;
        private SimpleAction voice_call_action;
        private SimpleAction video_call_action;
        private VoiceCall? voice_call;
        private Gtk.MenuButton sidebar_menu_button;
        private Adw.WindowTitle sidebar_title;

        /* Chat list */
        private Gtk.ListBox chat_listbox;
        private ChatListLayout chat_list_layout;
        private Gtk.Viewport? dialog_focus_scroll;
        public GLib.ListStore chat_store { get; private set; }
        private HashTable<int, int> chat_order = new HashTable<int, int> (direct_hash, direct_equal);
        private uint chats_load_generation = 0;
        private class ChatPreview {
            public int account_id;
            public int message_id;
            public string? summary;
            public string? text;
        }
        private HashTable<int, ChatPreview> previews = new HashTable<int, ChatPreview> (
            direct_hash, direct_equal);
        private uint preview_generation;
        private uint chats_loading = 0;
        private uint unread_update_timer = 0;
        private bool unread_update_loading = false;

        /* Archived-chats view: the sidebar shows either the normal chatlist
           or the archived one; the toggle only exists while the account has
           at least one archived chat. */
        private Gtk.Button archived_toggle_btn;
        private Adw.ButtonContent archived_btn_content;
        private bool showing_archived = false;
        private int archived_count = 0;

        /* Keep the active chat and two recent neighbours warm. Every view can
           own a full message batch plus decoded media, so this cache must be
           bounded rather than growing for the lifetime of the process. */
        private HashTable<int, ConversationView> views;
        private int[] view_recency = {};

        /* Status */
        private Adw.StatusPage empty_status;
        private Gtk.Stack content_stack;
        private bool showing_profile_setup = false;

        /* Floating connection-status banner (revealed when RPC is down) */
        private Gtk.Revealer connection_banner;
        private Gtk.Label connection_banner_label;
        private bool connection_banner_dismissed = false;
        private Gtk.Button parla_update_button;
        private Gtk.Button disk_space_button;
        private bool disk_space_dismissed = false;
        private uint disk_space_revision = 0;

        /* Profile avatar */
        private Gtk.MenuButton account_menu_button;
        private Adw.Avatar profile_avatar;
        private Gtk.Box profile_unread_badge;
        private Gtk.Popover account_popover;
        private Gtk.ListBox account_menu_list;
        private Adw.SwitchRow airplane_mode_row;
        /* Signature of the data last rendered in the account menu plus a
           generation counter, so overlapping reloads can't fight: stale
           runs bail out and no-change runs never touch the widgets
           (sync-event bursts used to make the open menu flash). */
        private string? account_menu_state = null;
        private int account_menu_load_gen = 0;
        private bool focus_current_account_on_menu_load = false;

        /* Down-cased identifiers (display name + transport addresses) used to
           detect when an incoming message mentions the local user. */
        private string[] self_mention_keys_cache = {};

        /* Chats of the current account with an unseen self-mention, kept in
           memory (reset on restart). Drives the sidebar row highlight. */
        private GenericSet<int> mentioned_chats = new GenericSet<int> (
            direct_hash, direct_equal);

        /* State */
        private unowned RpcClient rpc;
        private string active_accounts_path = "";
        private bool switching_account = false;
        private int _current_chat_id = 0;
        /* Row of the open chat. The list has no GTK selection (see the
           chat_listbox setup), so the highlight is tracked by hand. */
        private Gtk.ListBoxRow? current_chat_row = null;
        /* Day the chat rows were built on; their time labels are relative
           ("14:02" today, "Mon" later), so a new day forces a rebuild. */
        private int chat_rows_day = 0;
        public int current_chat_id {
            get { return _current_chat_id; }
            private set {
                if (_current_chat_id != value) {
                    pending_webxdc_info_open = null;
                    content_title_button?.popdown ();
                }
                _current_chat_id = value;
                if (value == 0 && content_timer_button != null) {
                    header_timer_revision++;
                    show_header_timer (0);
                }
                if (events != null) events.active_chat_id = value;
                update_conversation_header_actions ();
                sync_webxdc_chat_visibility ();
            }
        }

        /* On macOS the GTK window stays mapped while AppKit hides it, so
           include the background hold when checking actual visibility. */
        private bool is_window_visible () {
            return this.visible && !held_in_background;
        }

        private void sync_window_visibility () {
            if (tray != null) tray.set_window_visible (is_window_visible ());
            sync_webxdc_chat_visibility ();
        }

        /* Feed the shown-chat state to the Webxdc runner so app windows in
           follow-chat mode track their chat. Focusing an app window itself
           unfocuses this one, so focus alone must not hide it. */
        private void sync_webxdc_chat_visibility () {
            Webxdc.set_active_chat (rpc != null ? rpc.account_id : 0,
                                    _current_chat_id, is_window_visible ());
        }

        public bool is_chat_visible (int chat_id) {
            if (chat_id <= 0 || chat_id != current_chat_id) return false;
            /* Hidden in the tray or unfocused: the user cannot be reading
               this chat, however recently it was active. */
            if (!is_window_visible () || !this.is_active) return false;
            if (split_view.collapsed && split_view.show_sidebar)
                return false;
            return true;
        }

        /* Extracted managers */
        public SettingsManager settings;
        private ImageViewer image_viewer;
        private VideoPlayer video_player;
        private EventHandler events;
        private ChatContextMenu chat_menu;
        private bool reconnecting_rpc = false;
        /* New-message/reaction events waiting to be shown as notifications;
           batched so a mailbox fetch produces one banner per chat. */
        private GenericArray<PendingNotification> pending_notifications =
            new GenericArray<PendingNotification> ();
        private GenericSet<PendingNotification> notification_work =
            new GenericSet<PendingNotification> (direct_hash, direct_equal);
        private NotificationComposer notification_composer;
        private uint notification_flush_timer = 0;
        private uint font_update_source = 0;

        private const double FULL_SIDEBAR_MIN_WIDTH = 260;
        private const double FULL_SIDEBAR_MAX_WIDTH = 340;
        private const double COMPACT_SIDEBAR_WIDTH = 48;
        private const uint FONT_UPDATE_INTERVAL_MS = 16;
        private const uint MAX_CACHED_CONVERSATION_VIEWS = 3;

        /* Modal dialog guard – only one at a time */
        private Adw.Dialog? active_modal = null;

        private bool can_show_account_modal () {
            return rpc.account_id > 0 && active_modal == null;
        }

        private bool can_show_rpc_modal () {
            if (active_modal != null) return false;
            if (events != null) return true;
            show_toast (_("RPC not ready"));
            return false;
        }

        private void update_conversation_header_actions (ChatEntry? opened_chat = null) {
            bool has_chat = current_chat_id > 0;
            if (content_title_button == null) return;
            content_status_label.visible = !has_chat;
            content_title_button.visible = has_chat;
            message_search_btn.visible = has_chat;
            var entry = opened_chat ?? (has_chat ? find_chat_entry (chat_store, current_chat_id) : null);
            bool direct = entry != null && entry.kind == ChatKind.DIRECT;
            bool calls = direct && entry.is_encrypted
                && !entry.is_contact_request && VoiceCall.supported ();
            bool can_call = calls && events != null && rpc.is_connected
                && !core.is_offline && !backup_busy;
            voice_call_action.set_enabled (can_call);
            video_call_action.set_enabled (can_call && VoiceCall.video_supported ());

            // Keep an open menu and its focus intact across chat list refreshes.
            if (content_title_button.menu_model == null || direct != chat_menu_direct
                    || calls != chat_menu_calls) {
                chat_menu_direct = direct;
                chat_menu_calls = calls;
                content_title_button.menu_model = build_chat_menu (direct, calls);
#if A11Y
                content_title_button.popover.map.connect ((menu) => { label_menu_items (menu); });
#endif
            }
        }

        private void show_voice_call (int account, int chat_id, string? name, int msg_id = 0,
                                      bool answer_now = false, bool video = false) {
            if (quit_requested || reconnecting_rpc || backup_busy || core.is_offline ||
                !rpc.is_connected || !VoiceCall.supported () ||
                (video && !VoiceCall.video_supported ())) return;
            if (voice_call == null || !voice_call.active) {
                voice_call?.destroy ();
                var call = new VoiceCall (application, rpc, account, chat_id, name, msg_id,
                    !answer_now && settings.call_notifications_enabled, video,
                    msg_id > 0 && !answer_now ? this : null);
                voice_call = call;
                call.close_request.connect (() => {
                    voice_call = null;
                    return false;
                });
            } else if (msg_id != 0 && !answer_now) {
                // Leave a second incoming call available to linked devices.
                return;
            }
            if (answer_now && !voice_call.answer_incoming (account, msg_id)) {
                show_toast (_("Another call is in progress"));
                return;
            }
            voice_call.present ();
        }

        internal void answer_voice_call (int account, int chat_id, int msg_id, bool video) {
            show_voice_call (account, chat_id, null, msg_id, true, video);
        }

        public void activate_call_notification (int account, int id, string action) {
            voice_call?.activate_notification (account, id, action);
        }

        private void on_call_event (int account, Json.Object event) {
            if (json_str (event, "kind") == "IncomingCall") {
                int chat_id = (int) json_int (event, "chat_id");
                int msg_id = (int) json_int (event, "msg_id");
                if (chat_id > 0 && msg_id > 0)
                    show_voice_call (account, chat_id, null, msg_id, false, json_bool (event, "has_video"));
            } else {
                voice_call?.handle_event (account, event);
            }
        }

        private void present_modal (Adw.Dialog dialog) {
            active_modal = dialog;
            unowned Adw.Dialog modal = dialog;
            dialog.closed.connect (() => {
                if (active_modal != modal) return;
                active_modal = null;
                show_pending_webxdc_files ();
            });
            dialog.present (this);
        }

        private void reset_chat_ui () {
            current_chat_id = 0;
            chats_load_generation++;
            previews.remove_all ();
            sidebar_title.subtitle = "";
            sidebar_header.tooltip_text = null;
            discard_all_views ();
            chat_store.remove_all ();
            clear_listbox (chat_listbox);
            current_chat_row = null;
            search_open_generation++;
            message_results.search.cancel ();
            search_entry.text = "";
            showing_archived = false;
            archived_count = 0;
            if (split_view.collapsed) split_view.show_sidebar = true;
            update_archived_toggle ();
            content_status_label.label = _("Select a chat");
            content_mute_icon.visible = false;
        }

        private void show_empty_status (string icon_name, string title,
                                        string description,
                                        Gtk.Widget? child = null) {
            if (showing_profile_setup) {
                showing_profile_setup = false;
                content_status_label.label = _("Select a chat");
                apply_sidebar_mode (true);
            }
            empty_status.child = child;
            empty_status.icon_name = icon_name;
            empty_status.title = title;
            empty_status.description = description;
            content_stack.visible_child_name = "empty";
        }

        private void show_profile_setup () {
            var list = build_add_profile_methods ();
            var clamp = new Adw.Clamp ();
            clamp.maximum_size = 460;
            clamp.child = list;
            show_empty_status ("parla-welcome", _("Welcome to Parla"),
                _("Create a profile or bring an existing one to this device."), clamp);
            showing_profile_setup = true;
            content_status_label.label = _("Set Up Profile");
            split_view.show_sidebar = false;
            set_sidebar_toggle_tooltip (true);
            list.get_row_at_index (0).grab_focus ();
        }

        /* An invite link received (via the system handler or an in-app click)
           before a profile was connected; opened once try_connect finishes. */
        private string? pending_invite_uri = null;
        private File[] pending_vcard_files = {};
        private GenericArray<LocalFile> pending_webxdc_files = new GenericArray<LocalFile> ();

#if MACOS
        private MacosTray? tray = null;
#else
        private TrayIcon? tray = null;
#endif
        private bool held_in_background = false;
        private bool quit_requested = false;
        private NativeFileDropTarget? native_file_drop_target;

        /* Set after an Escape that had nothing transient to dismiss while a
           compose mode is active; a second consecutive Escape then drops the
           reply/edit/attachment. Any other key clears it. */
        private bool escape_armed = false;

        /* 360px is the narrowest width libadwaita's AdwPreferencesDialog
           can render: its navigation view carries a hardcoded 360px
           minimum. Below that the settings dialog is not laid out
           narrower, it is simply clipped by the window — rows lose their
           switches, dropdowns and the close button. Keep the window from
           ever getting narrower than the dialogs it hosts; 360px is also
           the smallest width the GNOME HIG asks apps to support. */
        public Window (Dc.Application app) {
            Object (
                application: app,
                default_width: 920,
                default_height: 640,
                width_request: 360,
                height_request: 320,
                title: Parla.AppData.NAME
            );
#if ANDROID
            TouchTextMenu.install (this);
#endif
#if MACOS
            /* AppKit shows the window before GTK has drawn into it, and the
               first frame takes a moment, so the window flashed see-through
               at launch. Keep it invisible until that frame is painted. */
            ((Gtk.Widget) this).realize.connect_after (() => {
                MacosTray.set_native_window_alpha (this, 0);
                var clock = get_frame_clock ();
                ulong painted = 0;
                painted = clock.after_paint.connect (() => {
                    clock.disconnect (painted);
                    MacosTray.set_native_window_alpha (this, 1);
                });
            });
#endif
            chat_store = new GLib.ListStore (typeof (ChatEntry));
            views = new HashTable<int, ConversationView> (direct_hash, direct_equal);
            core = app.core;
            settings = core.settings;
            notification_composer = new NotificationComposer (settings);
            notification_composer.banner.connect ((acct_id, chat_id, title, body, ids) => {
                if (events != null) events.send_chat_notification (acct_id, chat_id, title, body, ids);
            });
            AudioPlayer.prefer_system = settings.system_audio_player;
            settings.notify["system-audio-player"].connect (() => {
                AudioPlayer.prefer_system = settings.system_audio_player;
            });
            Markdown.mode = settings.markdown_mode;
            SyntaxHighlight.theme = settings.code_theme;
            image_viewer = new ImageViewer ();
            image_viewer.set_window (this);
            video_player = new VideoPlayer ();
            video_player.set_window (this);
            /* Scope for the custom background CSS rule (see
               Application.apply_background). */
            this.add_css_class ("parla-custom-bg");
            build_ui ();
            core.notify["is-offline"].connect (sync_offline_controls);
            core.notify["changing-io"].connect (sync_offline_controls);
            notify["backup-busy"].connect (sync_offline_controls);
            sync_offline_controls ();
            native_file_drop_target = new NativeFileDropTarget (this);
            native_file_drop_target.path_dropped.connect (handle_native_file_drop);
            MessageRow.style = settings.message_style;
            MessageRow.animate_stickers = settings.animate_stickers;
            apply_current_appearance ();

            /* Highlight colors are baked into label markup, so rebuild the
               open chat whenever the effective dark/light style flips. */
            var style_manager = Adw.StyleManager.get_default ();
            SyntaxHighlight.dark_mode = style_manager.dark;
            style_manager.notify["dark"].connect (() => {
                SyntaxHighlight.dark_mode = style_manager.dark;
                rebuild_current_chat_view ();
            });

            settings.appearance_changed.connect (() => {
                Markdown.mode = settings.markdown_mode;
                SyntaxHighlight.theme = settings.code_theme;
                MessageRow.style = settings.message_style;
                MessageRow.animate_stickers = settings.animate_stickers;
                apply_current_appearance ();
                rebuild_current_chat_view ();
            });
            settings.font_changed.connect (() => {
                queue_font_update ();
            });
            settings.disk_space_settings_changed.connect (() => {
                disk_space_dismissed = false;
                refresh_disk_space_warning.begin ();
            });
            close_request.connect (on_close_request);

            /* Regaining focus with a chat on screen means the user has now
               seen its pending messages: reset the chat's unread badge and
               send the deferred seen-marks. */
            this.notify["is-active"].connect (() => {
                if (this.is_active) on_window_focused ();
            });

            /* The tray icon stays up the whole time "minimize to status bar"
               is on (like Discord/Telegram), not just while minimized. */
            settings.notify["minimize-to-tray"].connect (sync_tray);

            /* Keep the tray menu's show/minimize label matching the window. */
            this.notify["visible"].connect (sync_window_visibility);

            /* Defer connection and tray startup until the main loop. */
            Idle.add (() => {
                check_parla_update.begin ();
                try_connect.begin ();
                sync_tray ();
                return Source.REMOVE;
            });
        }

        private void apply_current_appearance () {
            MessageRow.avatar_size = settings.message_avatar_size;
            var app = this.application as Dc.Application;
            if (app == null) return;
            app.apply_theme_override (settings.theme_override);
            app.apply_accent_color (settings.accent_color);
            app.apply_background (
                settings.background_mode, settings.background_color);
            apply_current_font ();
        }

        private void apply_current_font () {
            var app = this.application as Dc.Application;
            if (app == null) return;
            app.apply_font (
                settings.font_family,
                settings.font_attribute,
                settings.font_size);
        }

        private void queue_font_update () {
            /* Collapse high-resolution wheel events to one style/layout
               invalidation per frame, always using the newest font value. */
            if (font_update_source != 0) return;
            font_update_source = add_font_update_timeout (this);
        }

        private static uint add_font_update_timeout (Window target) {
            WeakRef window_ref = WeakRef (target);
            return Timeout.add (FONT_UPDATE_INTERVAL_MS, () => {
                var window = window_ref.get () as Window;
                if (window == null) return Source.REMOVE;
                window.font_update_source = 0;
                window.apply_current_font ();
                var view = window.current_view ();
                if (view != null) view.queue_resize ();
                return Source.REMOVE;
            });
        }

        private void rebuild_current_chat_view () {
            int chat_id = current_chat_id;
            discard_all_views ();
            if (chat_id > 0) {
                current_chat_id = 0;
                select_chat_by_id (chat_id);
            }
        }

        private bool on_close_request () {
            if (backup_busy) return true;
            pending_webxdc_info_open = null;
            if (quit_requested) return true;

#if MACOS
            /* Closing the window keeps Parla running with its Dock icon
               always visible; only an explicit quit (Cmd+Q, the tray menu,
               Dock > Quit) exits for real. */
            minimize_to_tray ();
            return true;
#else
            if (ensure_tray_visible ()) {
                minimize_to_tray ();
                return true;
            }
            /* Started with --background: the process outlives its window,
               so closing only hides it. Quit (Ctrl+Q, the tray menu) still
               exits for real via handle_primary_q. */
            if (runs_in_background ()) {
                minimize_to_tray ();
                return true;
            }
            handle_primary_q ();
            return true;
#endif
        }

        private bool runs_in_background () {
            var app = this.application as Dc.Application;
            return app != null && app.background_mode;
        }

        public void set_minimize_to_tray (bool enabled) {
            settings.save_minimize_to_tray (enabled);
            sync_tray ();
        }

        public void quit_application () { handle_primary_q (); }

        public void handle_primary_q () {
            if (backup_busy) { show_toast (_("Wait for the backup operation to finish, or cancel it first")); return; }
            if (quit_requested) return;
            quit_requested = true;
            finish_quit.begin ();
        }

        private async bool wait_for_outbox (RpcClient client) {
            var check = new Cancellable ();
            uint timeout = 0;
            timeout = Timeout.add (1500, () => {
                timeout = 0;
                check.cancel ();
                return Source.REMOVE;
            });
            bool pending = false;
            try {
                if (yield client.is_sending_finished (check)) return true;
                pending = true;
            } catch (IOError.NOT_SUPPORTED e) {
                // Engines before 2.61 do not report the outgoing queue.
                return true;
            } catch (Error e) {
                // Let the user decide when the queue cannot be checked.
            } finally {
                if (timeout != 0) Source.remove (timeout);
            }

            var app = application;
            if (app == null || rpc != client || backup_busy) return false;
            if (!is_window_visible ()) restore_from_tray ();
            var dialog = new Adw.AlertDialog (
                pending ? _("Waiting for outgoing messages") : _("Could not check outgoing messages"),
                pending ? _("Parla will quit when the outgoing queue is empty. You can also quit now.")
                    : _("Some messages may still be queued. Quit anyway?"));
            dialog.add_response ("cancel", _("Cancel"));
            dialog.add_response ("quit", _("Quit Now"));
            dialog.set_response_appearance ("quit", Adw.ResponseAppearance.DESTRUCTIVE);
            dialog.close_response = "cancel";
            dialog.default_response = "cancel";

            uint cookie = 0;
            uint poll = 0;
            var cancel = new Cancellable ();
            if (pending) {
                if (!core.is_offline)
                    cookie = app.inhibit (this, Gtk.ApplicationInhibitFlags.SUSPEND,
                        _("Sending messages"));
                // An offline queue must not keep an unattended laptop awake.
                int64 deadline = get_monotonic_time () + 60 * TimeSpan.SECOND;
                bool checking = false;
                poll = Timeout.add (1000, () => {
                    if (cookie != 0 && get_monotonic_time () >= deadline) {
                        app.uninhibit (cookie);
                        cookie = 0;
                    }
                    if (checking) return Source.CONTINUE;
                    checking = true;
                    client.is_sending_finished.begin (cancel, (obj, res) => {
                        try {
                            bool empty = client.is_sending_finished.end (res);
                            if (empty && !cancel.is_cancelled ()) {
                                dialog.close_response = "quit";
                                dialog.force_close ();
                            }
                        } catch (Error e) {
                            if (!cancel.is_cancelled ())
                                dialog.body = _("Could not check the outgoing queue. Quit anyway?");
                        }
                        checking = false;
                    });
                    return Source.CONTINUE;
                });
            }
            string response = yield dialog.choose (this, null);
            cancel.cancel ();
            if (poll != 0) Source.remove (poll);
            if (cookie != 0) app.uninhibit (cookie);
            return response == "quit";
        }

        private async void finish_quit () {
            var client = rpc;
            if (client != null && client.is_connected) {
                bool proceed = yield wait_for_outbox (client);
                if (!proceed || application == null || rpc != client || backup_busy) {
                    quit_requested = false;
                    if (application is Dc.Application) ((Dc.Application) application).cancel_restart ();
                    return;
                }
            }
            if (voice_call != null) yield voice_call.shutdown ();
            voice_call = null;
            release_background_hold ();
            close_active_modal ();
            discard_all_views ();
            if (tray != null) tray.hide ();
            var app = this.application;
            this.destroy ();
            if (app != null) app.quit ();
        }

        public void handle_primary_w () {
            if (quit_requested) return;
#if MACOS
            minimize_to_tray ();
            return;
#else
            if (ensure_tray_visible () || runs_in_background ()) {
                minimize_to_tray ();
                return;
            }
            handle_primary_q ();
#endif
        }

        private void handle_native_file_drop (string path, double x, double y) {
            var chat_row = chat_row_at_point (x, y);
            if (chat_row != null) {
                var view = select_attachment_chat (chat_row.chat_id);
                if (view != null) view.attach_dropped_file_path (path);
                return;
            }

            var v = current_view ();
            if (v == null) {
                show_toast (_("Select a chat before dropping a file"));
                return;
            }
            v.attach_dropped_file_path (path);
        }

        /* Single source of truth for the tray icon: create it on first need,
           then show/hide it to track the setting. */
        private void sync_tray () {
#if MACOS
            /* macOS keeps the reopen handler installed so a Dock click
               brings the hidden window back, even when no menu-bar icon
               is shown. */
            ensure_tray_backend ();
#endif

            if (!settings.minimize_to_tray) {
                if (tray != null) tray.hide ();
                /* In background/service mode the hidden window is
                   deliberate — the tray setting being off (or getting
                   toggled off) must not summon it. */
                if (runs_in_background ()) return;
                if (!is_window_visible ()) restore_from_tray ();
                else release_background_hold ();
                return;
            }

            ensure_tray_visible ();
        }

        /* Create the tray backend and wire its callbacks, without showing
           the status item. macOS needs this even when only the Dock icon
           keeps the app alive: constructing MacosTray installs the reopen
           handler that brings the hidden window back. */
        private void ensure_tray_backend () {
            if (tray != null) return;
#if MACOS
            tray = new MacosTray ();
#else
            var conn = this.application.get_dbus_connection ();
            if (conn == null) return;
            tray = new TrayIcon (conn);
#endif
            tray.offline_toggle_requested.connect ((offline) => {
                set_offline.begin (offline);
            });
            tray.set_offline_mode (core.is_offline, can_change_offline_mode ());
            tray.show_on_current_desktop_requested.connect (
                show_from_tray_on_current_desktop);
            tray.window_toggle_requested.connect (
                toggle_window_from_tray);
            tray.quit_requested.connect (() => {
                handle_primary_q ();
            });
            tray.notifications_toggle_requested.connect ((enabled) => {
                set_notifications_enabled (enabled);
            });
        }

        private bool ensure_tray_visible () {
            if (!settings.minimize_to_tray) return false;

            ensure_tray_backend ();
            if (tray == null) return false;
            tray.set_notifications_enabled (settings.notifications_enabled);
            tray.set_window_visible (is_window_visible ());
            return tray.show ();
        }

        private bool can_change_offline_mode () {
            return rpc != null && rpc.is_connected && !connecting_rpc
                && !backup_busy && !core.changing_io;
        }

        private void sync_offline_controls () {
            bool enabled = can_change_offline_mode ();
            airplane_mode_row.sensitive = enabled;
            airplane_mode_row.active = core.is_offline;
            if (tray != null) tray.set_offline_mode (core.is_offline, enabled);
            if (core.is_offline || backup_busy) voice_call?.finish (_("Call ended"), true);
            update_conversation_header_actions ();
        }

        private async void set_offline (bool offline) {
            if (offline == core.is_offline) return;
            if (!can_change_offline_mode ()) {
                sync_offline_controls ();
                return;
            }
            try {
                yield core.set_offline (offline);
                if (events != null) events.refresh_connectivity ();
            } catch (Error e) {
                warning ("Failed to change mail sync mode: %s", e.message);
                show_toast (_("Failed to change mail sync mode: ") + e.message);
            }
        }

        private void minimize_to_tray () {
            close_active_modal ();
            if (!held_in_background) {
                this.application.hold ();
                held_in_background = true;
            }
#if MACOS
            MacosTray.set_native_window_visible (this, false);
#else
            this.set_visible (false);
#endif
            sync_window_visibility ();
        }

        private void close_active_modal () {
            if (active_modal == null) return;
            var dialog = active_modal;
            active_modal = null;
            dialog.close ();
        }

        public void restore_from_tray () {
            release_background_hold ();
            present_window ();
            show_pending_webxdc_files ();
        }

        private void present_window () {
            this.present ();
#if MACOS
            MacosTray.set_native_window_visible (this, true);
#endif
            sync_window_visibility ();
        }

        /* The menu item toggles on the real window state, not the label the
           menu happens to show, so a stale label still does the right thing. */
        private void toggle_window_from_tray (string? activation_token) {
            if (is_window_visible ()) {
                minimize_to_tray ();
                return;
            }
            show_from_tray_on_current_desktop (activation_token);
        }

        private void show_from_tray_on_current_desktop (
                string? activation_token) {
            release_background_hold ();
            if (activation_token != null && activation_token.length > 0 &&
                request_activation_on_current_desktop (activation_token)) {
                return;
            }
            present_window ();
        }

        /* Re-activate with the tray click token so GTK presents Parla on the current desktop. */
        private bool request_activation_on_current_desktop (string token) {
            var app = this.application;
            if (app == null || app.application_id == null) return false;
            var conn = app.get_dbus_connection ();
            var path = app.get_dbus_object_path ();
            if (conn == null || path == null) return false;

            var platform_data = new VariantBuilder (new VariantType ("a{sv}"));
            platform_data.add (
                "{sv}", "activation-token", new Variant.string (token));
            platform_data.add (
                "{sv}", "desktop-startup-id", new Variant.string (token));
            conn.call.begin (
                app.application_id, path, "org.gtk.Application", "Activate",
                new Variant.tuple ({ platform_data.end () }),
                null, DBusCallFlags.NO_AUTO_START, -1, null,
                (obj, res) => {
                    try {
                        conn.call.end (res);
                    } catch (Error e) {
                        debug ("Tray activation fallback: %s", e.message);
                        present_window ();
                    }
                });
            return true;
        }

        private void release_background_hold () {
            if (!held_in_background) return;
            held_in_background = false;
            this.application.release ();
        }

        public void set_notifications_enabled (bool enabled) {
            settings.save_notifications_enabled (enabled);
            if (tray != null) tray.set_notifications_enabled (enabled);
            if (!enabled && events != null) {
                events.reconcile_desktop_notifications.begin ();
            }
        }

        public void set_call_notifications_enabled (bool enabled) {
            settings.save_call_notifications_enabled (enabled);
            voice_call?.set_alerts_enabled (enabled);
        }

        private void build_ui () {
            /* ---- Sidebar ---- */
            sidebar_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            sidebar_header = new Adw.HeaderBar ();
            configure_phone_header (sidebar_header);
            sidebar_title = new Adw.WindowTitle (Parla.AppData.NAME, "");
            sidebar_header.title_widget = sidebar_title;

            /* Profile/account menu button in header */
            profile_avatar = new Adw.Avatar (24, "", true);
            account_popover = build_account_popover ();
            account_popover.map.connect (() => {
                load_account_menu.begin ();
            });

            /* Small red dot stuck on the bottom-right of the avatar, shown when
               the current account has pending (notification-worthy) messages.
               The numeric counter lives only in the account list menu. */
            profile_unread_badge = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            profile_unread_badge.add_css_class ("account-unread-dot");
            profile_unread_badge.halign = Gtk.Align.END;
            profile_unread_badge.valign = Gtk.Align.END;
            profile_unread_badge.visible = false;

            var avatar_overlay = new Gtk.Overlay ();
            avatar_overlay.child = profile_avatar;
            avatar_overlay.add_overlay (profile_unread_badge);

            account_menu_button = new Gtk.MenuButton ();
            account_menu_button.child = avatar_overlay;
            account_menu_button.add_css_class ("flat");
            account_menu_button.add_css_class ("circular");
            account_menu_button.tooltip_text = _("Profile Menu (%s)").printf (
                Platform.primary_shortcut_text ("Shift+A"));
            /* GTK 4.22 widened the C setter from GtkPopover* to GtkWidget*,
               while Vala 0.56 still emits the old pointer type. The GObject
               property is stable across both signatures. */
            account_menu_button.set ("popover", account_popover);
            sidebar_header.pack_start (account_menu_button);

            /* Hamburger menu button on the right */
            sidebar_menu_button = new Gtk.MenuButton ();
            sidebar_menu_button.icon_name = "open-menu-symbolic";
            sidebar_menu_button.tooltip_text = _("Main Menu");
            sidebar_menu_button.add_css_class ("flat");
            sidebar_menu_button.set ("popover", build_app_menu ());
            sidebar_menu_button.primary = true;
            sidebar_header.pack_end (sidebar_menu_button);


            sidebar_box.append (sidebar_header);

            /* Search */
            search_entry = new Gtk.SearchEntry ();
            search_entry.placeholder_text = _("Search chats or messages…");
            search_entry.margin_start = 8;
            search_entry.margin_end = 8;
            search_entry.margin_top = 4;
            search_entry.margin_bottom = 4;
            search_entry.changed.connect (() => {
                search_open_generation++;
                chat_listbox.invalidate_filter ();
                message_results.submit (search_entry.text);
                update_archived_toggle ();
            });
            /* Return opens the first chat matching the search and puts the
               caret in the message entry; Tab/Down move focus into the chat
               list so it can be walked with the arrow keys. */
            search_entry.activate.connect (() => {
                var row = first_visible_chat_row ();
                if (row == null) {
                    message_results.focus_first (true);
                    return;
                }
                var chat_row = row.child as ChatRow;
                if (chat_row == null) return;
                select_chat_by_id (chat_row.chat_id);
                search_entry.text = "";
                var v = current_view ();
                if (v != null) v.focus_entry ();
            });
            var search_keys = new Gtk.EventControllerKey ();
            search_keys.key_pressed.connect ((keyval, keycode, state) => {
                if ((state & (Gdk.ModifierType.CONTROL_MASK |
                              Gdk.ModifierType.SHIFT_MASK |
                              Gdk.ModifierType.ALT_MASK)) != 0) return false;
                if (keyval == Gdk.Key.Down || keyval == Gdk.Key.KP_Down ||
                    keyval == Gdk.Key.Tab || keyval == Gdk.Key.KP_Tab) {
                    var row = first_visible_chat_row ();
                    if (row != null) {
                        row.grab_focus ();
                        return true;
                    }
                    return message_results.focus_first ();
                }
                return false;
            });
            search_entry.add_controller (search_keys);
            sidebar_box.append (search_entry);
            message_results = new SearchResultsView ();
            message_results.message_activated.connect ((acct, chat, msg) => {
                open_search_message.begin (acct, chat, msg);
            });
            /* Archived-chats toggle. Hidden until the account actually has
               archived chats; flips the list between normal and archived. */
            archived_btn_content = new Adw.ButtonContent ();
            archived_btn_content.icon_name = "archive-symbolic";
            archived_toggle_btn = new Gtk.Button ();
            archived_toggle_btn.child = archived_btn_content;
            archived_toggle_btn.add_css_class ("flat");
            archived_toggle_btn.margin_start = 8;
            archived_toggle_btn.margin_end = 8;
            archived_toggle_btn.margin_bottom = 4;
            archived_toggle_btn.visible = false;
            archived_toggle_btn.clicked.connect (() => {
                toggle_archived_view ();
            });
            sidebar_box.append (archived_toggle_btn);

            /* Chat list */
            var chat_scroll = new Gtk.ScrolledWindow ();
            chat_scroll.vexpand = true;
            chat_scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;

            chat_listbox = new Gtk.ListBox ();
            /* No GTK selection: with SINGLE mode the selection follows the
               keyboard cursor, so arrowing through the list would open (and
               mark as read) every chat passed on the way. Arrow keys only
               move the focus ring; Enter or a click activates the row and
               opens the chat, and the open chat's row is highlighted by
               mark_current_chat_row. */
            chat_listbox.selection_mode = Gtk.SelectionMode.NONE;
            chat_listbox.add_css_class ("navigation-sidebar");
            chat_listbox.set_filter_func (filter_chats);
            chat_listbox.row_activated.connect ((row) => {
                open_chat_row (row);
                /* Activation commits to the chat, so move the caret to the
                   message entry. */
                var view = current_view ();
                if (view != null) view.focus_entry ();
            });

            var context_menu = new ContextMenuGestures (chat_listbox, settings);
            context_menu.requested.connect ((x, y, long_press) => {
                var row = chat_listbox.get_row_at_y ((int) y);
                var chat_row = row != null ? row.child as ChatRow : null;
                if (chat_row == null || chat_menu == null) return false;
                chat_menu.show (chat_row.chat_id, x, y, chat_listbox);
                return true;
            });

            /* Menu / Shift+F10 open the same context menu from the keyboard,
               anchored to the focused row (works in every sidebar mode and
               in the archived list, #57). */
            var menu_keys = new Gtk.EventControllerKey ();
            menu_keys.key_pressed.connect ((keyval, keycode, state) => {
                bool shift_f10 = keyval == Gdk.Key.F10 &&
                    (state & Gdk.ModifierType.SHIFT_MASK) != 0;
                if (keyval != Gdk.Key.Menu && !shift_f10) return false;
                var row = focused_chat_row ();
                var chat_row = row != null ? row.child as ChatRow : null;
                if (chat_row == null || chat_menu == null) return false;
                Graphene.Rect bounds;
                if (!row.compute_bounds (chat_listbox, out bounds)) return false;
                chat_menu.show (chat_row.chat_id,
                    bounds.origin.x + bounds.size.width / 2,
                    bounds.origin.y + bounds.size.height / 2,
                    chat_listbox);
                return true;
            });
            chat_listbox.add_controller (menu_keys);

            /* Ctrl+Tab / Ctrl+Shift+Tab are GTK's chord for leaving a widget
               that consumes plain Tab. GtkListBox walks its rows on Tab (with
               or without Ctrl), so make the chord actually jump out of the
               list: backwards to the contact search entry, forwards to the
               conversation toolbar (its first button), keeping the natural
               focus order. This is plain Ctrl on every platform (not the
               primary modifier), matching GTK's own binding (#57). */
            var list_keys = new Gtk.EventControllerKey ();
            list_keys.key_pressed.connect ((keyval, keycode, state) => {
                if ((state & Gdk.ModifierType.CONTROL_MASK) == 0) return false;
                if ((state & Gdk.ModifierType.ALT_MASK) != 0) return false;
                if (keyval != Gdk.Key.Tab && keyval != Gdk.Key.ISO_Left_Tab &&
                    keyval != Gdk.Key.KP_Tab) return false;
                bool backward = (state & Gdk.ModifierType.SHIFT_MASK) != 0 ||
                                keyval == Gdk.Key.ISO_Left_Tab;
                if (backward) {
                    /* The contacts search is the natural previous stop, but
                       it is hidden in the compact sidebar; fall back to the
                       account menu button, which stays in the header (#57). */
                    if (search_entry.visible) search_entry.grab_focus ();
                    else account_menu_button.grab_focus ();
                    return true;
                }
                /* In collapsed (mobile) mode the conversation is not on
                   screen while the list is; leave the default behaviour. */
                if (split_view.collapsed) return false;
                if (current_view () == null) return false;
                /* First button in the conversation header (Hide sidebar). */
                sidebar_toggle_btn.grab_focus ();
                return true;
            });
            chat_listbox.add_controller (list_keys);

            var results_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            chat_list_layout = new ChatListLayout (chat_listbox);
            results_box.append (chat_list_layout);
            results_box.append (message_results);
            chat_scroll.child = results_box;
            sidebar_box.append (chat_scroll);
            /* Dialogs restore the old keyboard cursor, which may have been
               wheeled offscreen before opening Delete, Details, Media, etc.
               Keep that focus restoration from navigating the sidebar. */
            notify["visible-dialog"].connect (() => {
                if (visible_dialog != null && dialog_focus_scroll == null) {
                    dialog_focus_scroll = hold_focus_scroll (chat_listbox);
                } else if (visible_dialog == null && dialog_focus_scroll != null) {
                    release_focus_scroll (dialog_focus_scroll);
                    dialog_focus_scroll = null;
                }
            });

            /* ---- Content area ---- */
            var content_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            content_box.hexpand = true;
            content_box.vexpand = true;
            content_box.halign = Gtk.Align.FILL;
            content_box.valign = Gtk.Align.FILL;

            content_header = new Adw.HeaderBar ();
            // The sidebar toggle is also the back button in the phone layout.
            content_header.show_back_button = false;
            configure_phone_header (content_header);
            content_status_label = new Gtk.Label (_("Select a chat"));
            content_status_label.add_css_class ("heading");
            content_status_label.ellipsize = Pango.EllipsizeMode.END;
            content_title_button = new Gtk.MenuButton ();
            content_title_button.add_css_class ("flat");
            content_title_button.can_shrink = true;
            window_action ("chat-info").activate.connect (() => { show_chat_info (current_chat_id); });
            window_action ("gallery").activate.connect (show_gallery_dialog);
            voice_call_action = window_action ("voice-call");
            voice_call_action.activate.connect (() => { start_chat_call (false); });
            video_call_action = window_action ("video-call");
            video_call_action.activate.connect (() => { start_chat_call (true); });
            content_mute_icon = new Gtk.Image.from_icon_name (
                "notifications-disabled-symbolic");
            content_mute_icon.pixel_size = 14;
            content_mute_icon.add_css_class ("dim-label");
            content_mute_icon.tooltip_text = _("Notifications muted");
            content_mute_icon.visible = false;
            var content_title_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            content_title_box.append (content_status_label);
            content_title_box.append (content_title_button);
            content_title_box.append (content_mute_icon);
            content_timer_button = new Gtk.Button.from_icon_name ("parla-timer-symbolic");
            content_timer_button.add_css_class ("flat");
            content_timer_button.visible = false;
            content_timer_button.clicked.connect (() => { show_chat_info (current_chat_id); });
            content_title_box.append (content_timer_button);
            chat_ephemeral_timer_changed.connect ((acct, chat, timer) => {
                if (rpc == null || acct != rpc.account_id || chat != current_chat_id) return;
                header_timer_revision++;
                show_header_timer (timer);
            });
            content_header.title_widget = content_title_box;

            /* Sidebar visibility button; goes back to chats on narrow widths. */
            sidebar_toggle_btn = new Gtk.Button.from_icon_name ("sidebar-show-symbolic");
            sidebar_toggle_btn.add_css_class ("flat");
            sidebar_toggle_btn.clicked.connect (() => { toggle_sidebar_button (); });
            content_header.pack_start (sidebar_toggle_btn);

            message_search_btn = new Gtk.Button.from_icon_name ("edit-find-symbolic");
            message_search_btn.tooltip_text = _("Search in conversation (%s)").printf (
                Platform.primary_shortcut_text ("F"));
            message_search_btn.clicked.connect (() => { toggle_message_search (); });
            content_header.pack_end (message_search_btn);

            update_conversation_header_actions ();

            content_box.append (content_header);

            /* Stack: empty status + one child per chat view (added lazily) */
            content_stack = new Gtk.Stack ();
            content_stack.hexpand = true;
            content_stack.vexpand = true;
            content_stack.halign = Gtk.Align.FILL;
            content_stack.valign = Gtk.Align.FILL;

            empty_status = new Adw.StatusPage ();
            empty_status.icon_name = "parla-welcome";
            empty_status.title = _("Welcome to Parla");
            empty_status.description = _("Select a chat to start messaging");
            content_stack.add_named (empty_status, "empty");
            content_stack.visible_child_name = "empty";
            content_box.append (content_stack);

            /* ---- Split view ---- */
            split_view = new ChatSplitView (sidebar_box, content_box);
            split_view.desktop.max_sidebar_width = FULL_SIDEBAR_MAX_WIDTH;
            split_view.desktop.min_sidebar_width = FULL_SIDEBAR_MIN_WIDTH;
            split_view.desktop.sidebar_width_fraction = 0.32;

            toast_overlay = new Adw.ToastOverlay ();
            toast_overlay.child = split_view;

            /* Use native page navigation on narrow widths. */
            string collapse_condition = Platform.is_sailfish ()
                ? "max-width: 720px" : "max-width: 600px";
            var breakpoint = new Adw.Breakpoint (
                Adw.BreakpointCondition.parse (collapse_condition));
            breakpoint.add_setter (split_view, "collapsed", true);
            this.add_breakpoint (breakpoint);

            /* When the window widens out of the collapsed breakpoint, re-apply
               the persisted mode so a chat-selected-while-narrow doesn't leave
               the sidebar stuck hidden. */
            split_view.notify["collapsed"].connect (() => {
                apply_sidebar_mode (!split_view.collapsed && !showing_profile_setup);
                if (split_view.collapsed)
                    split_view.show_sidebar = current_chat_id == 0 && !showing_profile_setup;
            });
            split_view.notify["show-sidebar"].connect (() => {
                if (split_view.collapsed && split_view.show_sidebar)
                    pending_webxdc_info_open = null;
                set_sidebar_toggle_tooltip (!split_view.show_sidebar);
            });

            /* The sidebar always starts visible: hiding it (Ctrl+S) is a
               within-session state, not a preference worth restoring —
               a fresh launch with no chat list reads as broken. The
               FULL/COMPACT width choice does persist. */
            if (settings.sidebar_mode == SidebarMode.HIDDEN) {
                settings.save_sidebar_mode (SidebarMode.FULL);
            }
            apply_sidebar_mode (true);

            /* In-window image and video viewers */
            var image_overlay = new Gtk.Overlay ();
            image_overlay.child = toast_overlay;
            image_overlay.add_overlay (image_viewer.widget);
            image_overlay.add_overlay (video_player.widget);
            var status_banners = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            status_banners.halign = Gtk.Align.CENTER;
            status_banners.valign = Gtk.Align.START;
            status_banners.margin_top = 8;
            status_banners.margin_start = 8;
            status_banners.margin_end = 8;
            status_banners.append (build_connection_banner ());
            disk_space_button = new Gtk.Button ();
            disk_space_button.add_css_class ("pill");
            disk_space_button.add_css_class ("low-disk-space");
            disk_space_button.halign = Gtk.Align.CENTER;
            disk_space_button.visible = false;
            disk_space_button.tooltip_text = _("Open Storage Details for the current profile");
            disk_space_button.clicked.connect (() => {
                if (!can_show_account_modal ()) return;
                present_modal (new StorageDetailsDialog (rpc, rpc.account_id, settings));
            });
            Gtk.Button dismiss_disk_space;
            status_banners.append (build_status_pill (disk_space_button,
                "low-disk-space", out dismiss_disk_space));
            dismiss_disk_space.clicked.connect (() => { disk_space_dismissed = true; });
            parla_update_button = new Gtk.Button ();
            parla_update_button.add_css_class ("pill");
            parla_update_button.add_css_class ("suggested-action");
            parla_update_button.halign = Gtk.Align.CENTER;
            parla_update_button.visible = false;
            parla_update_button.tooltip_text = _("Open Parla on GitHub");
            parla_update_button.clicked.connect (() => {
                open_parla_download_page.begin ();
            });
            Gtk.Button dismiss_update;
            status_banners.append (build_status_pill (parla_update_button,
                "suggested-action", out dismiss_update));
            image_overlay.add_overlay (status_banners);

            this.content = image_overlay;

            /* Global keyboard shortcuts */
            var key_ctrl = new Gtk.EventControllerKey ();
            key_ctrl.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            key_ctrl.key_pressed.connect (on_window_key_pressed);
            ((Gtk.Widget) this).add_controller (key_ctrl);

            /* Ctrl+wheel font zoom, scoped to the chat content area: over
               the sidebar, dialogs (gallery, settings…) or the fullscreen
               viewers the wheel must not change a font the user cannot
               see. Those contexts handle the wheel themselves or ignore
               it. */
            var scroll_ctrl = new Gtk.EventControllerScroll (
                Gtk.EventControllerScrollFlags.VERTICAL |
                Gtk.EventControllerScrollFlags.DISCRETE);
            scroll_ctrl.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            scroll_ctrl.scroll.connect (on_chat_scroll);
            content_stack.add_controller (scroll_ctrl);
        }

        public void update_disk_space_warning (RpcClient client, int acct_id, DiskSpace space) {
            if (client != rpc || acct_id != rpc.account_id) return;
            // Invalidate a startup query if a newer dialog refresh has arrived.
            disk_space_revision++;
            disk_space_button.visible = !disk_space_dismissed && settings.check_disk_space
                && space.is_low (settings.low_disk_space_gb);
            if (disk_space_button.visible) {
                disk_space_button.label = _("Low disk space · %s free").printf (
                    format_size (space.free_bytes));
            }
        }

        private async void refresh_disk_space_warning () {
            uint revision = ++disk_space_revision;
            disk_space_button.visible = false;
            if (!settings.check_disk_space || rpc == null
                    || !rpc.is_connected || rpc.account_id <= 0) return;
            var client = rpc;
            int acct_id = client.account_id;
            string? path = null;
            try { path = yield client.get_blob_dir (acct_id); }
            catch (Error e) { /* An unavailable path is not a full disk. */ }
            if (revision != disk_space_revision || client != rpc
                    || acct_id != rpc.account_id) return;
            update_disk_space_warning (client, acct_id, DiskSpace.query (path));
        }

        private static void configure_phone_header (Adw.HeaderBar header) {
            if (!Platform.is_sailfish ()) return;
            /* Lipstick owns the phone window; desktop minimize/maximize/close
               buttons waste scarce header space and have no useful meaning. */
            header.show_start_title_buttons = false;
            header.show_end_title_buttons = false;
        }

        private static GLib.Menu build_chat_menu (bool direct, bool calls) {
            var menu = new GLib.Menu ();
            menu.append (direct ? _("Profile Details") : _("Chat Details"), "win.chat-info");
            menu.append (_("Gallery"), "win.gallery");
            if (calls) {
                var section = new GLib.Menu ();
                section.append (_("Start voice call"), "win.voice-call");
                if (VoiceCall.video_supported ())
                    section.append (_("Start video call"), "win.video-call");
                menu.append_section (null, section);
            }
            return menu;
        }

        private void start_chat_call (bool video) {
            if (current_chat_id > 0)
                show_voice_call (rpc.account_id, current_chat_id, content_title_button.label, 0, false, video);
        }

        private Gtk.Popover build_account_popover () {
            var popover = new Gtk.Popover ();
            popover.has_arrow = true;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            box.margin_start = 10;
            box.margin_end = 10;
            box.margin_top = 10;
            box.margin_bottom = 10;
            box.width_request = 300;

            var title = new Gtk.Label (_("Profiles"));
            title.add_css_class ("heading");
            title.halign = Gtk.Align.START;
            title.xalign = 0;
            box.append (title);

            account_menu_list = new Gtk.ListBox ();
            account_menu_list.selection_mode = Gtk.SelectionMode.NONE;
            account_menu_list.add_css_class ("boxed-list");
            account_menu_list.row_activated.connect (on_account_menu_row_activated);
            box.append (account_menu_list);

            airplane_mode_row = new Adw.SwitchRow ();
            airplane_mode_row.title = _("Airplane Mode");
            airplane_mode_row.subtitle = _("Pause mail sync for all profiles");
            airplane_mode_row.add_prefix (new Gtk.Image.from_icon_name ("airplane-mode-symbolic"));
            airplane_mode_row.notify["active"].connect (() => {
                set_offline.begin (airplane_mode_row.active);
            });

            var mode_list = new Gtk.ListBox ();
            mode_list.selection_mode = Gtk.SelectionMode.NONE;
            mode_list.add_css_class ("boxed-list");
            mode_list.append (airplane_mode_row);
            box.append (mode_list);

            popover.child = box;
            return popover;
        }

        private async void try_connect () {
            if (backup_busy || connecting_rpc) return;
            connecting_rpc = true;
            sync_offline_controls ();
            try { yield connect_now (); }
            finally {
                connecting_rpc = false;
                sync_offline_controls ();
                show_pending_webxdc_files ();
            }
        }

        private async void connect_now () {
            rpc = ((Dc.Application) this.application).rpc;
            message_results.set_rpc (rpc);

            /* Reset any error widget left from a previous failed attempt. */
            show_empty_status ("parla-welcome", _("Welcome to Parla"),
                _("Select a chat to start messaging"));

            /* Try to connect */
            try {
                active_accounts_path = Filename.canonicalize (settings.effective_accounts_path (),
                    AccountFinder.get_data_dir ());
                yield core.start ();
            } catch (Error e) {
                if (e is IOError.NOT_FOUND && core.server_path == null) {
                    set_connection_status (false, _("RPC server not found"));
                    show_rpc_not_found ();
                    return;
                }
                string msg = e.message;
                if ("already running" in msg.down () || "accounts.lock" in msg.down ()) {
                    show_toast (_("Cannot connect - account store is already in use"));
                    empty_status.description =
                        _("The Delta Chat account store is already in use.\n\n" +
                        "Close the other Delta Chat or Parla process, then restart this app.");
                    set_connection_status (false, _("Account store is already in use"));
                } else {
                    show_toast (_("RPC server error: ") + msg);
                    empty_status.description = _("Failed to start RPC server:\n\n") + Markup.escape_text (msg);
                    set_connection_status (false, _("Cannot reach RPC server"));
                }
                return;
            }

            /* Connected — hide any banner from a prior failure and register
               a handler in case the server goes away later. */
            set_connection_status (true);
            rpc.disconnected.connect ((reason) => {
                voice_call?.finish (_("The Delta Chat engine disconnected"), false);
                sidebar_title.subtitle = "";
                sidebar_header.tooltip_text = null;
                set_connection_status (false, _("Disconnected — ") + reason);
                sync_offline_controls ();
            });

            /* If we're running Parla's own downloaded server, optionally check
               for a newer release in the background and offer to update. */
            check_managed_update.begin ();

            /* Ensure we have an account */
            string? acct_desc, acct_toast;
            yield core.prepare_accounts (out acct_desc, out acct_toast);
            if (acct_toast != null) show_toast (acct_toast);
            refresh_disk_space_warning.begin ();
            if (rpc.account_id > 0) {
                refresh_tracking_filter.begin (false);
            }

            /* Create event handler and message actions now that rpc is ready */
            events = new EventHandler (rpc);
            events.call_event.connect (on_call_event);
            update_conversation_header_actions ();
            Webxdc.setup (rpc, settings);
            events.set_app (this.application);
            events.chats_reload_fired.connect (() => {
                if (chats_loading > 0) events.schedule_chats_reload ();
                else load_chats.begin ();
            });
            events.connectivity_changed.connect ((state) => {
                sidebar_title.subtitle = state == 3000 ? _("Syncing…")
                    : state == 2000 ? _("Connecting…") : state == 1000 ? _("Offline") : "";
                sidebar_header.tooltip_text = sidebar_title.subtitle;
            });
            events.refresh_connectivity ();
            events.messages_reload_fired.connect (() => {
                var v = current_view ();
                if (v != null) v.reload_messages.begin ();
            });
            events.incoming_msg_received.connect ((acct_id, chat_id, msg_id) => {
                on_incoming_msg.begin (acct_id, chat_id, msg_id);
            });
            events.incoming_reaction_received.connect (
                (acct_id, chat_id, msg_id, contact_id, reaction) => {
                queue_chat_notification (acct_id, chat_id, msg_id,
                                         contact_id, reaction);
            });
            events.notification_message_deleted.connect ((acct_id, msg_id) => {
                notification_work.foreach ((item) => {
                    if (item.acct_id == acct_id && item.msg_id == msg_id)
                        item.withdrawn = true;
                });
            });
            events.notification_chat_noticed.connect (withdraw_pending_notifications);
            events.chat_messages_changed.connect ((acct_id, chat_id) => {
                on_chat_messages_changed (acct_id, chat_id);
            });
            events.chat_modified.connect ((acct_id, chat_id) => {
                if (acct_id != rpc.account_id) return;
                var view = views.lookup (chat_id);
                if (view != null)
                    view.invalidate_mention_roster (chat_id == current_chat_id);
            });
            events.chat_ephemeral_timer_changed.connect ((acct_id, chat_id, timer) => {
                chat_ephemeral_timer_changed (acct_id, chat_id, timer);
            });
            events.account_unread_changed.connect ((acct_id) => {
                schedule_unread_update ();
            });
            events.contacts_changed.connect ((acct_id) => {
                invalidate_all_mention_rosters ();
                refresh_self_mention_keys.begin ();
            });
            events.transports_changed.connect ((acct_id) => {
                if (acct_id == rpc.account_id) {
                    load_self_identity.begin ();
                    invalidate_all_mention_rosters ();
                }
                account_menu_state = null;
                if (account_popover.get_visible ()) load_account_menu.begin ();
            });

            chat_menu = new ChatContextMenu (this, rpc, chat_store);
            if (rpc.account_id > 0) {
                yield load_self_identity ();
                yield load_account_chats ();
                yield load_profile_avatar ();
                events.reconcile_desktop_notifications.begin ();

                /* A link that arrived before the profile was ready (e.g. the
                   app was cold-started by clicking it) waited here. */
                if (pending_invite_uri != null) {
                    string uri = pending_invite_uri;
                    pending_invite_uri = null;
                    show_use_invite_link_dialog (uri);
                }
                var files = pending_vcard_files;
                pending_vcard_files = {};
                foreach (var file in files)
                    VcardDialog.open_file.begin (this, rpc, rpc.account_id, file);
            } else if (acct_desc != null) {
                show_profile_setup ();
            }
            // Account setup needs progress events before any profile is configured.
            events.start.begin ();
        }

        private void clear_self_identity () {
            rpc.self_email = null;
            MessageRow.self_display_name = null;
            MessageRow.self_avatar_path = null;
            self_mention_keys_cache = {};
            mentioned_chats.remove_all ();
        }

        /* Down-cased tokens that count as "me" for mention detection: the
           display name plus every transport address of the current account. */
        public string[] self_mention_keys () {
            return self_mention_keys_cache;
        }

        private async void refresh_self_mention_keys () {
            int acct_id = rpc.account_id;
            string[] keys = yield background_self_keys (acct_id);
            if (rpc.account_id == acct_id) self_mention_keys_cache = keys;
        }

        internal static void format_mention_notification (bool show, string? sender, string? text,
                                                            out string title, out string body) {
            title = show ? "@ " + (sender ?? _("New mention")) : _("New mention");
            body = show && text != null && text.length > 0 ? text : _("Mentioned you");
        }

        /* Detect whether an incoming message mentions the local user and, if so,
           flag the chat in the sidebar and fire a notification that ignores mute
           (mentions should always reach the user). Includes every transport
           address for background accounts as well. */
        private async void check_mention (PendingNotification item) {
            int acct_id = item.acct_id;
            int chat_id = item.chat_id;
            int msg_id = item.msg_id;
            string[] keys = acct_id == rpc.account_id
                ? self_mention_keys_cache
                : yield background_self_keys (acct_id);
            if (keys.length == 0) return;

            if (item.withdrawn) return;
            var msg = yield item.incoming.read ();
            if (item.withdrawn || msg == null || msg.is_outgoing) return;
            if (!Mentions.mentions_self (msg.text, keys)) return;

            /* Already looking at it: nothing to flag or notify. */
            bool looking = acct_id == rpc.account_id
                && chat_id == current_chat_id && this.is_active;
            if (looking) return;

            if (acct_id == rpc.account_id && !mentioned_chats.contains (chat_id)) {
                mentioned_chats.add (chat_id);
                request_reload_chats ();
            }

            if (events != null && settings.notifications_enabled) {
                string title, body;
                format_mention_notification (settings.show_notification_contents,
                    msg.sender_name ?? msg.sender_address, msg.text, out title, out body);
                events.send_mention_notification (acct_id, chat_id, title, body, msg_id);
            }
        }

        private async string[] background_self_keys (int acct_id) {
            string[] keys = {};
            try {
                string? dn = yield rpc.get_config ("displayname", acct_id);
                if (dn != null && dn.strip ().length > 0)
                    keys += dn.strip ().down ();
            } catch (Error e) { }
            try {
                foreach (string addr in yield rpc.get_account_addresses (acct_id))
                    keys += addr.down ();
            } catch (Error e) { }
            return keys;
        }

        /* Rebuild mention rosters after a contact/membership change. */
        public void invalidate_all_mention_rosters () {
            var iter = HashTableIter<int, ConversationView> (views);
            int key;
            ConversationView v;
            while (iter.next (out key, out v)) {
                v.invalidate_mention_roster ();
            }
        }

        /* Open (or create) a direct chat for a clicked mention link. The href
           is "parla-mention:cid=N" or "parla-mention:addr=<email>". */
        public void open_mention (string uri) {
            if (!uri.has_prefix ("parla-mention:")) return;
            string spec = uri.substring ("parla-mention:".length);
            if (spec.has_prefix ("cid=")) {
                int cid = int.parse (spec.substring (4));
                if (cid > 0) open_mention_contact.begin (cid);
            } else if (spec.has_prefix ("addr=")) {
                string addr = Uri.unescape_string (spec.substring (5))
                    ?? spec.substring (5);
                open_mention_address.begin (addr);
            }
        }

        private async void open_mention_contact (int contact_id) {
            try {
                int chat_id = yield rpc.get_or_create_chat_by_contact (contact_id);
                if (chat_id <= 0) return;
                yield load_chats ();
                select_chat_by_id (chat_id);
            } catch (Error e) {
                show_toast (_("Could not open chat: ") + e.message);
            }
        }

        private async void open_mention_address (string address) {
            try {
                int contact_id = yield rpc.get_or_create_contact (address);
                if (contact_id <= 0) return;
                yield open_mention_contact (contact_id);
            } catch (Error e) {
                show_toast (_("Could not open chat: ") + e.message);
            }
        }

        private async void load_self_identity () {
            int acct_id = rpc.account_id;
            string? address = null;
            string? name = null;
            string? avatar = null;
            try { address = yield rpc.get_account_address (acct_id); }
            catch (Error e) { }
            try { name = yield rpc.get_config ("displayname", acct_id); }
            catch (Error e) { }
            try { avatar = yield rpc.get_config ("selfavatar", acct_id); }
            catch (Error e) { }
            if (rpc.account_id != acct_id) return;
            rpc.self_email = address;
            MessageRow.self_display_name = name;
            MessageRow.self_avatar_path = avatar;
            yield refresh_self_mention_keys ();
        }

        private void show_rpc_not_found () {
            /* Whenever a prebuilt binary exists for this architecture we offer a
               one-click download — regardless of the configured source — and the
               install switches the source to Auto so the downloaded binary is
               picked up. Custom choices still get their specific error text,
               but the download is the primary action. */
            bool can_download = RpcInstaller.can_auto_install () &&
                !SettingsManager.rpc_server_path_is_fixed ();

            string icon_name = "dialog-error-symbolic";
            string title = _("RPC server not found");
            string description;
            if (settings.effective_rpc_server_source () == RpcServerSource.CUSTOM &&
                settings.effective_rpc_server_path ().length > 0) {
                description =
                    _("Configured path is missing or not executable:\n") +
                    Markup.escape_text (settings.effective_rpc_server_path ()) +
                    (can_download ? _("\n\nDownload the engine to use it instead.") : "");
            } else if (can_download) {
                icon_name = "parla-welcome";
                title = _("Welcome to Parla");
                description =
                    _("Parla needs the Delta Chat engine to connect.\n" +
                    "Download it once to get started.");
            } else {
                title = _("Delta Chat engine required");
                description =
                    _("No prebuilt deltachat-rpc-server is available for this\n" +
                    "architecture. Install it manually (see docs/rpc-server.md)\n" +
                    "or choose a binary in Settings.");
            }

            Gtk.Widget child;
            if (can_download) {
                var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
                box.halign = Gtk.Align.CENTER;

                var dl = new Gtk.Button.with_label (_("Download & start"));
                dl.add_css_class ("suggested-action");
                dl.add_css_class ("pill");
                dl.halign = Gtk.Align.CENTER;
                dl.clicked.connect (() => { install_and_connect.begin (); });
                box.append (dl);

                var settings_link = new Gtk.Button.with_label (_("Open Settings…"));
                settings_link.add_css_class ("flat");
                settings_link.halign = Gtk.Align.CENTER;
                settings_link.clicked.connect (show_settings_dialog);
                box.append (settings_link);

                child = box;
            } else {
                var btn = new Gtk.Button.with_label (_("Open Settings…"));
                btn.add_css_class ("suggested-action");
                btn.add_css_class ("pill");
                btn.halign = Gtk.Align.CENTER;
                btn.clicked.connect (show_settings_dialog);
                child = btn;
                show_toast (_("deltachat-rpc-server not found"));
            }

            show_empty_status (icon_name, title, description, child);
        }

        /* One-click onboarding: download the managed server, then reconnect. */
        private async void install_and_connect () {
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            box.halign = Gtk.Align.CENTER;
            var spinner = new Gtk.Spinner ();
            spinner.spinning = true;
            spinner.set_size_request (32, 32);
            box.append (spinner);
            var label = new Gtk.Label (_("Downloading Delta Chat engine…"));
            label.add_css_class ("dim-label");
            box.append (label);

            show_empty_status ("folder-download-symbolic", _("Setting up Parla"),
                "", box);

            var installer = new RpcInstaller ();
            installer.progress.connect ((received, total) => {
                if (total > 0) {
                    double pct = (double) received / (double) total * 100.0;
                    label.label =
                        _("Downloading Delta Chat engine… %.0f%% (%.1f MB)").printf (
                            pct, total / 1048576.0);
                } else {
                    label.label = _("Downloading Delta Chat engine… %.1f MB").printf (
                        received / 1048576.0);
                }
            });

            try {
                yield installer.download_latest ();
            } catch (Error e) {
                show_toast (_("Download failed: ") + e.message);
                show_rpc_not_found ();
                return;
            }

            /* The downloaded binary lives in the Auto search path, so make sure
               we resolve it on reconnect even if the source was Custom. */
            if (settings.rpc_server_source != RpcServerSource.AUTO) {
                settings.save_rpc_server_source (RpcServerSource.AUTO);
            }

            show_toast (_("Delta Chat engine installed"));
            yield reconnect_rpc_server ();
        }

        /**
         * Downloads the uBlock/AdGuard removeparam list configured in
         * Settings → Links and installs it as the active link cleaner.
         * Without `force` the cached copy is kept until it expires.
         * Returns null on success, otherwise a message for the user.
         */
        public async string? refresh_tracking_filter (bool force) {
            if (!settings.tracking_filter_enabled) return _("Filter list disabled");
            string url = settings.tracking_filter_url;
            if (url.length == 0) return _("No filter list URL configured");
            if (rpc == null || rpc.account_id <= 0)
                return _("Not connected: the list is downloaded through the "
                       + "active account");
            if (!force) {
                var cached = RemoveParamFilter.active;
                if (cached != null && !cached.cache_is_stale ()) return null;
            }
            uint8[] body;
            string? mimetype;
            try {
                body = yield rpc.get_http_response (url, out mimetype);
            } catch (Error e) {
                warning ("tracking filter: download failed: %s", e.message);
                return _("Download failed: ") + e.message;
            }
            var sb = new StringBuilder.sized (body.length + 1);
            sb.append_len ((string) body, body.length);
            var filter = RemoveParamFilter.from_text (sb.str);
            if (filter == null)
                return _("The downloaded file contains no $removeparam rules");
            if (!RemoveParamFilter.save_cached (sb.str))
                return _("Could not save the filter list");
            RemoveParamFilter.active = filter;
            debug ("tracking filter: %d rules from %s", filter.rule_count, url);
            return null;
        }

        /* Parla and Core share the same startup update policy. */
        private async void check_parla_update () {
            string? tag = yield ((Dc.Application) application).core.check_parla_update ();
            if (tag == null) return;
            parla_update_button.label = _("Parla %s available").printf (tag);
            parla_update_button.visible = true;
        }

        private async void open_parla_download_page () {
            try {
                yield (new Gtk.UriLauncher (
                    "https://github.com/trufae/parla")).launch (this, null);
            } catch (Error e) {
                show_toast (_("Unable to open download page: ") + e.message);
            }
        }

        /* Quietly check GitHub for a newer managed server and offer to update. */
        private async void check_managed_update () {
            string? latest = yield ((Dc.Application) application).core.check_core_update ();
            if (latest == null) return;
            var toast = new Adw.Toast (
                _("Delta Chat engine update available: %s").printf (latest));
            toast.timeout = 8;
            toast.button_label = _("Update");
            toast.button_clicked.connect (() => { update_managed_server.begin (); });
            toast_overlay.add_toast (toast);
        }

        private async void update_managed_server () {
            show_toast (_("Updating Delta Chat engine…"));
            var installer = new RpcInstaller ();
            try {
                yield installer.download_latest ();
                show_toast (_("Update installed"));
                yield reconnect_rpc_server ();
            } catch (Error e) {
                show_toast (_("Update failed: ") + e.message);
            }
        }

        public async void reconnect_rpc_server () {
            if (reconnecting_rpc || backup_busy) return;
            reconnecting_rpc = true;
            disk_space_revision++;
            disk_space_button.visible = false;

            if (voice_call != null) yield voice_call.shutdown ();
            voice_call = null;
            var app = (Dc.Application) this.application;
            /* Close views while their old RPC object is still valid. */
            discard_all_views ();
            notification_work.foreach ((item) => { item.withdrawn = true; });
            app.reset_rpc_client ();
            rpc = app.rpc;
            message_results.set_rpc (rpc);
            events = null;
            chat_menu = null;

            reset_chat_ui ();
            profile_unread_badge.visible = false;

            show_empty_status ("parla-welcome", _("Connecting"),
                _("Starting Delta Chat engine…"));
            set_connection_status (false, _("Reconnecting…"));

            yield try_connect ();
            reconnecting_rpc = false;
        }

        public void clear_chat_view () {
            current_chat_id = 0;
            mark_current_chat_row (null);
            content_status_label.label = _("Select a chat");
            content_mute_icon.visible = false;
            show_empty_status ("parla-welcome", Parla.AppData.NAME,
                _("Select a chat to start messaging."));
        }

        public async void mark_chat_unread (int chat_id) throws Error {
            if (chat_id == current_chat_id) {
                clear_chat_view ();
                split_view.show_sidebar = true;
            }
            yield rpc.markfresh_chat (chat_id);
        }

        public ConversationView? current_view () {
            if (current_chat_id <= 0) return null;
            return views.lookup (current_chat_id);
        }

        private ConversationView get_or_create_view (int chat_id,
                                                     ChatKind kind = ChatKind.UNKNOWN) {
            var v = views.lookup (chat_id);
            if (v != null) {
                touch_cached_view (chat_id);
                v.set_chat_kind (kind);
                return v;
            }
            v = new ConversationView (chat_id, this, rpc, settings, kind);
            views.insert (chat_id, v);
            content_stack.add_named (v, "chat_%d".printf (chat_id));
            touch_cached_view (chat_id);
            evict_cached_views (chat_id);
            return v;
        }

        private void touch_cached_view (int chat_id) {
            int[] next = {};
            foreach (int id in view_recency) {
                if (id != chat_id) next += id;
            }
            next += chat_id;
            view_recency = next;
        }

        private void forget_cached_view (int chat_id) {
            int[] next = {};
            foreach (int id in view_recency) {
                if (id != chat_id) next += id;
            }
            view_recency = next;
        }

        private void evict_cached_views (int keep_chat_id) {
            while (views.size () > MAX_CACHED_CONVERSATION_VIEWS) {
                int candidate = 0;
                foreach (int id in view_recency) {
                    if (id != keep_chat_id && id != current_chat_id) {
                        candidate = id;
                        break;
                    }
                }
                if (candidate <= 0) return;
                remove_cached_view (candidate);
            }
        }

        private void remove_cached_view (int chat_id) {
            var view = views.lookup (chat_id);
            if (view == null) {
                forget_cached_view (chat_id);
                return;
            }
            view.close ();
            content_stack.remove (view);
            views.remove (chat_id);
            forget_cached_view (chat_id);
        }

        public void request_messages_reload () {
            if (events != null) events.schedule_messages_reload ();
        }

        public void request_chat_messages_reload (int chat_id) {
            if (chat_id <= 0) return;
            var v = views.lookup (chat_id);
            if (v != null) v.reload_messages.begin ();
        }

        private void toggle_archived_view () {
            showing_archived = !showing_archived;
            search_entry.text = "";
            update_archived_toggle ();
            load_chats.begin ();
        }

        private void update_archived_toggle () {
            if (archived_toggle_btn == null) return;
            bool compact = !split_view.collapsed && settings.sidebar_mode == SidebarMode.COMPACT;
            archived_toggle_btn.visible = search_entry.text.strip () == ""
                && (showing_archived || archived_count > 0);
            if (showing_archived) {
                archived_btn_content.icon_name = "go-previous-symbolic";
                archived_btn_content.label = compact ? "" : _("Back to Chats");
                archived_toggle_btn.tooltip_text = _("Back to Chats");
            } else {
                archived_btn_content.icon_name = "archive-symbolic";
                archived_btn_content.label = compact ? ""
                    : _("Archived Chats (%d)").printf (archived_count);
                archived_toggle_btn.tooltip_text = _("Show Archived Chats");
            }
        }

        public async void load_chats (int restore_chat_id = 0) {
            if (rpc.account_id <= 0) return;
            uint generation = ++chats_load_generation;
            int acct_id = rpc.account_id;
            bool archived_view = showing_archived;
            chats_loading++;

            try {
                /* The main list drops core's special entries (the "archived
                   chats" pseudo-chat used to show up as an empty row). */
                var entries = yield rpc.get_chatlist_entries_for (
                    acct_id, null,
                    archived_view ? RpcClient.GCL_ARCHIVED_ONLY
                                     : RpcClient.GCL_NO_SPECIALS);
                if (!chats_load_is_current (generation, acct_id, archived_view) || entries == null) return;

                if (showing_archived) {
                    archived_count = (int) entries.get_length ();
                    if (archived_count == 0) {
                        /* Last chat left the archive: fall back to the
                           normal list instead of showing an empty one. */
                        showing_archived = false;
                        update_archived_toggle ();
                        yield load_chats ();
                        return;
                    }
                } else {
                    var archived = yield rpc.get_chatlist_entries_for (
                        acct_id, null, RpcClient.GCL_ARCHIVED_ONLY);
                    if (!chats_load_is_current (generation, acct_id, archived_view)) return;
                    archived_count = archived != null
                        ? (int) archived.get_length () : 0;
                    if (restore_chat_id > 0 && current_chat_id == 0
                            && search_entry.text == "" && archived != null) {
                        for (uint i = 0; i < archived.get_length (); i++) {
                            if (archived.get_int_element (i) != restore_chat_id) continue;
                            entries = archived;
                            showing_archived = archived_view = true;
                            break;
                        }
                    }
                }
                update_archived_toggle ();

                var items = yield rpc.get_chatlist_items_by_entries_for (
                    acct_id, entries);
                if (!chats_load_is_current (generation, acct_id, archived_view)) return;

                int desired_chat_id = current_chat_id;
                var shown_entry = find_chat_entry (chat_store, desired_chat_id);

                ChatEntry[] parsed_entries = {};
                var preview_entries = new GenericArray<ChatEntry> ();
                for (uint i = 0; i < entries.get_length (); i++) {
                    int chat_id = (int) entries.get_int_element (i);
                    string id_str = chat_id.to_string ();

                    if (items != null && items.has_member (id_str)) {
                        var item = items.get_object_member (id_str);
                        if (json_str (item, "kind") == "Error") continue;
                        var entry = RpcParsers.parse_chat_item (chat_id, item);
                        entry.has_mention = mentioned_chats.contains (chat_id);
                        /* The open chat keeps the preview it already shows
                           instead of echoing the draft being typed into it.
                           Every draft save would otherwise rewrite its row,
                           and screen readers read the changed row out on
                           each pause in typing. The draft shows up in the
                           list once another chat is opened. */
                        bool frozen = entry.is_draft && shown_entry != null
                                      && chat_id == desired_chat_id;
                        if (frozen) {
                            entry.summary_prefix = shown_entry.summary_prefix;
                            entry.last_message = shown_entry.last_message;
                            entry.last_message_id = shown_entry.last_message_id;
                        }
                        parsed_entries += entry;
                        if (entry.last_message_id > 0 && !frozen) {
                            preview_entries.add (entry);
                        }
                    }
                }
                yield hydrate_chat_text_previews (acct_id, preview_entries, generation);
                if (!chats_load_is_current (generation, acct_id, archived_view)) return;

                /* A click while the RPCs were pending takes precedence over
                   the selection that was open when this load started. */
                desired_chat_id = current_chat_id;
                bool keep_empty_selection = desired_chat_id <= 0;

                /* Nothing visible changed (typically a draft save or a
                   notice for the open chat): keep the rows, so focus, the
                   highlight and the accessibility tree stay untouched. */
                if (same_chat_rows (parsed_entries)) return;

                /* Retain row widgets and untouched contents. Rebuilding the
                   whole sidebar on each arrival cancels clicks and focus. */
                var rows = new HashTable<int, Gtk.ListBoxRow> (direct_hash, direct_equal);
                var old_entries = new HashTable<int, ChatEntry> (direct_hash, direct_equal);
                for (var child = chat_listbox.get_first_child (); child != null;
                        child = child.get_next_sibling ()) {
                    var row = child as Gtk.ListBoxRow;
                    var chat_row = row != null ? row.child as ChatRow : null;
                    if (chat_row != null) rows.insert (chat_row.chat_id, row);
                }
                for (uint i = 0; i < chat_store.get_n_items (); i++) {
                    var entry = (ChatEntry) chat_store.get_item (i);
                    old_entries.insert (entry.id, entry);
                }
                bool new_day = chat_rows_day != today_stamp ();
                chat_rows_day = today_stamp ();
                chat_order.remove_all ();
                for (int i = 0; i < parsed_entries.length; i++)
                    chat_order.insert (parsed_entries[i].id, i);

                chat_list_layout.preserve_position (chat_order);
                var focus_scroll = hold_focus_scroll (chat_listbox);
                var focused_row = focused_chat_row ();
                if (focused_row != null && !chat_order.contains (((ChatRow) focused_row.child).chat_id))
                    chat_list_layout.focus_surviving_neighbor (focused_row, chat_order);
                foreach (int id in rows.get_keys ()) {
                    if (!chat_order.contains (id)) chat_listbox.remove (rows.lookup (id));
                }
                chat_store.splice (0, chat_store.get_n_items (), parsed_entries);

                Gtk.ListBoxRow? reselect_row = null;
                foreach (var entry in parsed_entries) {
                    var row = rows.lookup (entry.id);
                    var old_entry = old_entries.lookup (entry.id);
                    bool new_row = row == null;
                    if (new_row) row = new Gtk.ListBoxRow ();
                    if (new_day || old_entry == null || !old_entry.same_display (entry)) {
                        var chat_row = new ChatRow (entry);
                        row.child = chat_row;
                        chat_row.set_compact (!split_view.collapsed && settings.sidebar_mode == SidebarMode.COMPACT);
                        // Use the signal sender without retaining it in its
                        // own closure: replaced rows must release their avatars.
                        Signal.connect_object (chat_row, "accept-file-drop",
                            (Callback) on_chat_row_accept_file_drop, this, (ConnectFlags) 0);
                        Signal.connect_object (chat_row, "file-dropped",
                            (Callback) on_chat_row_file_dropped, this, (ConnectFlags) 0);
                        chat_row.file_drop_failed.connect (on_chat_row_file_drop_failed);
                        Signal.connect_object (chat_row, "accept-message-drop",
                            (Callback) on_chat_row_accept_message_drop, this, (ConnectFlags) 0);
                        Signal.connect_object (chat_row, "message-dropped",
                            (Callback) on_chat_row_message_dropped, this, (ConnectFlags) 0);
                    }
                    if (new_row) chat_listbox.append (row);
                    if (entry.id == desired_chat_id) {
                        reselect_row = row;
                        /* Refresh header state that can change while the
                           chat stays open (rename, mute toggled). */
                        content_title_button.label = entry.name;
                        content_mute_icon.visible = entry.is_muted;
                    }
                }

                chat_listbox.set_sort_func ((a, b) => {
                    return chat_order.lookup (((ChatRow) a.child).chat_id)
                        - chat_order.lookup (((ChatRow) b.child).chat_id);
                });
                chat_listbox.invalidate_filter ();

                mark_current_chat_row (reselect_row);
                if (reselect_row == null && !keep_empty_selection) {
                    /* The open chat left the list (deleted, archived). */
                    clear_chat_view ();
                }
                update_conversation_header_actions ();
                release_focus_scroll (focus_scroll);
            } catch (Error e) {
                if (chats_load_is_current (generation, acct_id, archived_view))
                    show_toast (_("Failed to load chats: ") + e.message);
            } finally {
                chats_loading--;
            }
        }

        private bool chats_load_is_current (uint generation, int acct_id, bool archived_view) {
            return generation == chats_load_generation && acct_id == rpc.account_id
                && archived_view == showing_archived;
        }

        private static int today_stamp () {
            var now = new DateTime.now_local ();
            return now.get_year () * 1000 + now.get_day_of_year ();
        }

        /* Whether the rows currently in the list already show exactly what
           `entries` describe, so load_chats can leave them alone. */
        private bool same_chat_rows (ChatEntry[] entries) {
            if (chat_store.get_n_items () != entries.length) return false;
            if (chat_rows_day != today_stamp ()) return false;
            for (int i = 0; i < entries.length; i++) {
                var old = chat_store.get_item (i) as ChatEntry;
                if (old == null || !old.same_display (entries[i])) return false;
            }
            return true;
        }

        private async void hydrate_chat_text_previews (int acct_id,
                GenericArray<ChatEntry> entries, uint generation) {
            // Bound the cache to the current sidebar, including non-text rows.
            var next = new HashTable<int, ChatPreview> (direct_hash, direct_equal);
            var missing = new GenericArray<ChatEntry> ();
            int[] ids = {};
            foreach (var entry in entries) {
                var old = previews.lookup (entry.id);
                if (!entry.is_draft && old != null && old.account_id == acct_id
                        && old.message_id == entry.last_message_id && old.summary == entry.last_message) {
                    next.insert (entry.id, old);
                    if (old.text != null) entry.last_message = old.text;
                } else {
                    missing.add (entry);
                    ids += entry.last_message_id;
                }
            }

            uint revision = preview_generation;
            if (ids.length > 0) {
                try {
                    var map = yield rpc.get_messages_for (acct_id, ids);
                    if (map == null) return;
                    foreach (var entry in missing) {
                        var msg = RpcParsers.batch_message (map, entry.last_message_id);
                        if (msg == null) continue;
                        var preview = new ChatPreview ();
                        preview.account_id = acct_id;
                        preview.message_id = entry.last_message_id;
                        preview.summary = entry.last_message;
                        if (plain_text_preview_message (msg))
                            entry.last_message = preview.text = msg.text;
                        if (!entry.is_draft) next.insert (entry.id, preview);
                    }
                } catch (Error e) {
                    warning ("hydrate_chat_text_previews: %s", e.message);
                }
            }
            // Never put back entries invalidated while the batch was pending.
            if (generation == chats_load_generation && revision == preview_generation)
                previews = next;
        }

        private static bool plain_text_preview_message (Message msg) {
            if (msg.text == null || msg.text.strip ().length == 0) return false;
            if (msg.file_path != null && msg.file_path.length > 0) return false;
            if (msg.file_name != null && msg.file_name.length > 0) return false;
            if (msg.is_info) return false;

            if (msg.view_type == null || msg.view_type.length == 0) return true;
            string vt = msg.view_type.down ();
            return vt == "text" || vt == "unknown";
        }

        private bool filter_chats (Gtk.ListBoxRow row) {
            string query = search_entry.text.strip ().down ();
            if (query.length == 0) return true;

            var chat_row = row.child as ChatRow;
            if (chat_row == null) return true;

            var entry = find_chat_entry (chat_store, chat_row.chat_id);
            if (entry != null) {
                return entry.name.down ().contains (query);
            }
            return true;
        }

        private bool chat_list_has_focus () {
            var f = get_focus ();
            return f != null && (f == chat_listbox || f.is_ancestor (chat_listbox));
        }

        private static bool on_chat_row_accept_file_drop (ChatRow row, Window window) {
            return window.can_attach_file_to_chat (row.chat_id);
        }

        private static bool on_chat_row_accept_message_drop (ChatRow row,
                MessageDrag message, Window window) {
            var entry = find_chat_entry (window.chat_store, row.chat_id);
            return message.account_id > 0 && message.message_id > 0
                && entry != null && !entry.is_contact_request;
        }

        private static void on_chat_row_message_dropped (ChatRow row,
                MessageDrag message, Window window) {
            if (!on_chat_row_accept_message_drop (row, message, window)) return;
            MessageActions.forward_to_chat.begin (window, window.rpc,
                new int[] { message.message_id }, message.account_id,
                window.rpc.account_id, row.chat_id);
        }

        private static void on_chat_row_file_dropped (ChatRow row, LocalFile file,
                                                      Window window) {
            var view = window.select_attachment_chat (row.chat_id);
            if (view != null) view.attach_dropped_file (file);
        }

        private void on_chat_row_file_drop_failed (string message) {
            show_toast (_("Attach failed: ") + message);
        }

        private bool can_attach_file_to_chat (int chat_id) {
            var entry = find_chat_entry (chat_store, chat_id);
            if (entry == null || entry.is_contact_request) return false;

            var view = views.lookup (chat_id);
            return view == null || view.can_accept_dropped_file ();
        }

        private ConversationView? select_attachment_chat (int chat_id) {
            if (!can_attach_file_to_chat (chat_id)) {
                show_toast (_("Attach failed: cannot attach here"));
                return null;
            }
            if (select_chat_by_id (chat_id)) {
                var view = current_view ();
                if (view != null) return view;
            }
            show_toast (_("Attach failed: chat is unavailable"));
            return null;
        }

        private ChatRow? chat_row_at_point (double x, double y) {
            Gtk.Widget? widget = pick (x, y, Gtk.PickFlags.DEFAULT);
            while (widget != null && widget != this) {
                var chat_row = widget as ChatRow;
                if (chat_row != null) return chat_row;

                var list_row = widget as Gtk.ListBoxRow;
                if (list_row != null) {
                    chat_row = list_row.child as ChatRow;
                    if (chat_row != null) return chat_row;
                }
                widget = widget.get_parent ();
            }
            return null;
        }

        private Gtk.ListBoxRow? first_visible_chat_row () {
            int idx = 0;
            Gtk.ListBoxRow? row;
            while ((row = chat_listbox.get_row_at_index (idx)) != null) {
                if (filter_chats (row)) return row;
                idx++;
            }
            return null;
        }

        /* Highlight `row` as the open chat (null: none). Rows are not
           GTK-selected (see the chat_listbox setup), so the :selected look
           and the accessible state are applied by hand. */
        private void mark_current_chat_row (Gtk.ListBoxRow? row) {
            if (current_chat_row == row) return;
            if (current_chat_row != null) {
                current_chat_row.unset_state_flags (Gtk.StateFlags.SELECTED);
#if A11Y
                current_chat_row.update_state (
                    Gtk.AccessibleState.SELECTED, false, -1);
#endif
            }
            current_chat_row = row;
            if (row != null) {
                row.set_state_flags (Gtk.StateFlags.SELECTED, false);
#if A11Y
                row.update_state (Gtk.AccessibleState.SELECTED, true, -1);
#endif
            }
        }

        /* The chat-list row holding the keyboard focus, or null. */
        private Gtk.ListBoxRow? focused_chat_row () {
            for (var w = get_focus (); w != null; w = w.get_parent ()) {
                if (w == chat_listbox) return null;
                if (w is Gtk.ListBoxRow) {
                    return w.is_ancestor (chat_listbox)
                        ? (Gtk.ListBoxRow) w : null;
                }
            }
            return null;
        }

        private int focused_chat_row_id () {
            var row = focused_chat_row ();
            var chat_row = row != null ? row.child as ChatRow : null;
            return chat_row != null ? chat_row.chat_id : 0;
        }

        /* Open the chat behind `row`: called for Enter/click on the row and
           for every programmatic switch (shortcuts, search, quick switcher,
           notifications). Merely moving the keyboard focus through the list
           never gets here. */
        private void open_chat_row (Gtk.ListBoxRow row) {
            var chat_row = row.child as ChatRow;
            if (chat_row == null) return;

            int chat_id = chat_row.chat_id;
            search_open_generation++;
            mark_current_chat_row (row);
            open_chat (chat_id, find_chat_entry (chat_store, chat_id));
        }

        private void open_chat (int chat_id, ChatEntry? entry, int message_id = 0) {
            /* Opening from the list itself (Enter on the focused row) keeps
               the focus there until the activation handler moves it; every
               other path lands the caret in the message entry. In collapsed
               mode opening always commits (the sidebar closes), so grab the
               entry there too. */
            bool focus_compose = split_view.collapsed || !chat_list_has_focus ();

            if (chat_id == current_chat_id) {
                if (split_view.collapsed) {
                    split_view.show_sidebar = false;
                }
                var v = current_view ();
                if (v != null) {
                    if (message_id > 0) v.scroll_to_message (message_id);
                    else v.on_reselected (focus_compose);
                    if (this.is_active) v.flush_pending_seen ();
                }
                notice_chat.begin (chat_id);
                return;
            }

            var old_view = current_view ();
            if (old_view != null) old_view.suspend_search ();
            var view = get_or_create_view (
                chat_id, entry != null ? entry.kind : ChatKind.UNKNOWN);
            current_chat_id = chat_id;
            content_title_button.label = entry != null ? entry.name : _("Chat");
            update_conversation_header_actions (entry);
            settings.save_last_chat (active_accounts_path, rpc.account_id, chat_id);

            show_header_timer (0);
            load_header_timer.begin ();

            content_mute_icon.visible = entry != null && entry.is_muted;
            /* Contact requests swap the compose box for an Accept/Block bar. */
            view.set_contact_request (entry != null && entry.is_contact_request,
                entry != null ? entry.chat_type : "");

            content_stack.visible_child_name = "chat_%d".printf (chat_id);
            view.on_activated (message_id > 0 ? false : focus_compose);
            if (message_id > 0) view.scroll_to_message (message_id);

            /* In narrow/mobile mode, hide the sidebar so the chat takes over */
            if (split_view.collapsed) {
                split_view.show_sidebar = false;
            }

            if (this.is_active) view.flush_pending_seen ();

            notice_chat.begin (current_chat_id);
        }

        private async void open_search_message (int acct_id, int chat_id, int msg_id) {
            uint token = ++search_open_generation;
            try {
                var msg = yield rpc.fetch_message_for (acct_id, msg_id);
                if (acct_id != rpc.account_id || token != search_open_generation) return;
                if (msg == null || msg.chat_id != chat_id) {
                    show_toast (_("Message is no longer available"));
                    return;
                }
                var chat = yield rpc.get_full_chat_by_id_for (acct_id, chat_id);
                if (acct_id != rpc.account_id || token != search_open_generation) return;
                if (chat == null) { show_toast (_("Chat is no longer available")); return; }
                mark_current_chat_row (null);
                open_chat (chat_id, RpcParsers.parse_chat_item (chat_id, chat), msg_id);
            } catch (Error e) {
                if (acct_id == rpc.account_id && token == search_open_generation)
                    show_toast (_("Cannot open search result: ") + e.message);
            }
        }

        private async void notice_chat (int chat_id) {
            if (!is_chat_visible (chat_id)) return;
            int account_id = rpc.account_id;
            clear_chat_mention (chat_id);
            withdraw_pending_notifications (account_id, chat_id);
            try {
                yield rpc.marknoticed_chat (chat_id);
            } catch (Error e) {
                /* non-critical */
            }
            if (events != null) {
                events.clear_notifications_for_chat (account_id, chat_id);
            }
        }

        /* Drop the unseen-mention highlight for a chat the user is now reading,
           refreshing the sidebar so the tint/marker disappears. */
        private void clear_chat_mention (int chat_id) {
            if (mentioned_chats.remove (chat_id)) {
                request_reload_chats ();
            }
        }

        private void on_window_focused () {
            if (current_chat_id <= 0) return;
            /* In collapsed (mobile) mode with the sidebar shown the user is
               looking at the chat list, not the conversation. */
            if (split_view.collapsed && split_view.show_sidebar) return;
            var v = current_view ();
            if (v != null) v.flush_pending_seen ();
            notice_chat.begin (current_chat_id);
        }

        /* ================================================================
         *  Attachments (save / image viewer)
         * ================================================================ */

        public void show_image_list (string[] paths, int start_index,
                                     bool selected_is_tgs = false) {
            image_viewer.show_list (paths, start_index, selected_is_tgs);
        }

        public string? image_viewer_path () {
            return image_viewer.current_path;
        }

        /** Extends the open viewer's list; no-op unless it still shows
            `expected_path`. */
        public void replace_image_list (string[] paths, string expected_path) {
            if (image_viewer.current_path != expected_path) return;
            image_viewer.replace_list (paths);
        }

        private void show_gallery_dialog () {
            if (current_chat_id <= 0 || !can_show_rpc_modal ()) return;
            var entry = find_chat_entry (chat_store, current_chat_id);
            var dialog = new GalleryDialog (this, rpc, current_chat_id,
                                            entry != null ? entry.name : null);
            present_modal (dialog);
        }

        public void show_video (string path, string? name) {
            video_player.show (path, name);
        }

        public async void open_attachment_with_system (string path) {
            var launcher = new Gtk.FileLauncher (File.new_for_path (path));
            try {
                yield launcher.launch (this, null);
            } catch (Error e) {
                if (!is_dialog_dismissal (e))
                    show_toast (_("Could not open file: ") + e.message);
            }
        }

        public async void save_attachment (string src_path, string? name,
                                           Gtk.Window? parent = null) {
            var dialog = new Gtk.FileDialog ();
            dialog.initial_name = SaveFolder.attachment_name (name ?? src_path);
            try {
                var dest = yield dialog.save (parent ?? this, null);
                if (dest == null) return;
                var src_file = File.new_for_path (src_path);
                yield src_file.copy_async (dest, FileCopyFlags.OVERWRITE,
                                           Priority.DEFAULT, null, null);
                show_toast (_("File saved"), parent);
            } catch (Error e) {
                if (is_dialog_dismissal (e)) return;
                show_toast (_("Save failed: ") + e.message, parent);
            }
        }

        /** One entry point for Webxdc attachments in conversations and the
            gallery. Unsupported builds and disabled settings deliberately
            omit Start App instead of offering an action that cannot work. */
        public async void prompt_webxdc_app (Gtk.Widget parent,
                                             RpcClient app_rpc,
                                             Message msg) {
            int account_id = app_rpc.account_id;
            bool can_start = Webxdc.AVAILABLE && Webxdc.enabled ();
            string app_name = msg.display_file_name (_("App"));
            if (app_name.down ().has_suffix (".xdc")) {
                app_name = app_name.substring (0, app_name.length - 4);
            }

            string title;
            string body;
            if (!Webxdc.AVAILABLE) {
                title = _("Cannot Start Webxdc App");
                body = (_("This version of Parla was built without Webxdc "
                    + "support, so it cannot start “%s”. You can still "
                    + "download the .xdc file.")).printf (app_name);
            } else if (!Webxdc.enabled ()) {
                title = _("In-Chat Apps Are Disabled");
                body = (_("In-chat apps are turned off in Settings, so Parla "
                    + "cannot start “%s”. You can still download the .xdc "
                    + "file.")).printf (app_name);
            } else {
                title = _("Open Webxdc App?");
                body = (_("Start “%s” in Parla, or download its .xdc file "
                    + "without opening it.")).printf (app_name);
            }

            var dialog = new Adw.AlertDialog (title, body);
            dialog.add_response ("cancel", _("Cancel"));
            dialog.add_response ("download", _("Download File"));
            if (can_start) {
                dialog.add_response ("start", _("Start App"));
                dialog.set_response_appearance (
                    "start", Adw.ResponseAppearance.SUGGESTED);
                dialog.default_response = "start";
            } else {
                dialog.set_response_appearance (
                    "download", Adw.ResponseAppearance.SUGGESTED);
                dialog.default_response = "download";
            }
            dialog.close_response = "cancel";

            string response = yield dialog.choose (parent, null);
            if (response == "cancel" || rpc != app_rpc
                    || app_rpc.account_id != account_id) return;

            var local_msg = yield ensure_webxdc_file (app_rpc, account_id, msg);
            if (local_msg == null || rpc != app_rpc
                    || app_rpc.account_id != account_id) return;
            if (response == "start") {
                Webxdc.open (this, app_rpc, local_msg);
            } else if (response == "download") {
                yield save_attachment (local_msg.file_path,
                                       local_msg.file_name);
            }
        }

        private class WebxdcInfoOpen : Object {
            public RpcClient rpc;
            public int account_id;
            public int chat_id;
            public int msg_id;
            public string? href;
            public bool checking;
            public bool check_again;

            public WebxdcInfoOpen (RpcClient rpc, Message info) {
                this.rpc = rpc;
                account_id = rpc.account_id;
                chat_id = info.chat_id;
                msg_id = info.webxdc_parent_id;
                href = info.webxdc_href;
            }
        }

        private WebxdcInfoOpen? pending_webxdc_info_open;

        public void open_webxdc_info (RpcClient app_rpc, Message info) {
            if (rpc != app_rpc || current_chat_id != info.chat_id
                    || info.webxdc_parent_id <= 0) return;
            if (!Webxdc.enabled ()) {
                show_toast (_("In-chat apps are disabled in Settings"));
                return;
            }
            var request = pending_webxdc_info_open;
            if (request != null && request.msg_id == info.webxdc_parent_id
                    && webxdc_info_open_is_current (request)) {
                request.href = info.webxdc_href;
                check_webxdc_info_open.begin (request);
                return;
            }
            request = new WebxdcInfoOpen (app_rpc, info);
            pending_webxdc_info_open = request;
            check_webxdc_info_open.begin (request, true);
        }

        private bool webxdc_info_open_is_current (WebxdcInfoOpen request) {
            return pending_webxdc_info_open == request && rpc == request.rpc
                && rpc.account_id == request.account_id && current_chat_id == request.chat_id;
        }

        private async void check_webxdc_info_open (WebxdcInfoOpen request, bool first_check = false) {
            if (request.checking) {
                request.check_again = true;
                return;
            }
            request.checking = true;
            bool starting_download = false;
            try {
                do {
                    request.check_again = false;
                    var app = yield request.rpc.fetch_message_for (request.account_id, request.msg_id);
                    if (!webxdc_info_open_is_current (request)) return;
                    if (!Webxdc.enabled ()) break;
                    if (app == null || !app.is_webxdc () || app.chat_id != request.chat_id) {
                        show_toast (_("The app file is not available for download"));
                        break;
                    }
                    if (app.has_local_file) {
                        Webxdc.open (this, request.rpc, app, request.href);
                        break;
                    }
                    if (first_check && app.can_download_full_message) {
                        show_toast (_("Downloading app…"));
                        starting_download = true;
                        yield request.rpc.download_full_message (app.id);
                        if (!webxdc_info_open_is_current (request)) return;
                        starting_download = false;
                        first_check = false;
                        request.check_again = true;
                        continue;
                    }
                    if (!app.is_downloading_full_message) {
                        show_toast (_("The app file is not available for download"));
                        break;
                    }
                    if (first_check) show_toast (_("The app file is still downloading"));
                    first_check = false;
                    // Coalesce message events received while checking the file.
                    if (!request.check_again) return;
                } while (true);
            } catch (Error e) {
                if (webxdc_info_open_is_current (request))
                    show_toast ((starting_download ? _("App download failed: ")
                                                   : _("Failed to load app: ")) + e.message);
            } finally {
                request.checking = false;
            }
            if (pending_webxdc_info_open == request) pending_webxdc_info_open = null;
        }

        /** Start (or re-present) a Webxdc instance from the chat or Apps manager.
            The instance may live in another profile; switch first so the
            app window talks to the account its chat belongs to. */
        public async bool run_webxdc_instance (int acct_id, Message msg, string? href = null) {
            if (!Webxdc.AVAILABLE) {
                show_toast (_("This build of Parla has no Webxdc support"));
                return false;
            }
            if (!Webxdc.enabled ()) {
                show_toast (_("In-chat apps are disabled in Settings"));
                return false;
            }
            if (acct_id != rpc.account_id
                    && !(yield switch_account (acct_id))) {
                return false;
            }
            var app_rpc = rpc;
            if (app_rpc.account_id != acct_id) return false;
            var local_msg = yield ensure_webxdc_file (app_rpc, acct_id, msg);
            if (local_msg == null || rpc != app_rpc || app_rpc.account_id != acct_id) return false;
            Webxdc.open (this, app_rpc, local_msg, href);
            return true;
        }

        private async Message? ensure_webxdc_file (RpcClient app_rpc,
                                                   int account_id, Message msg) {
            if (msg.has_local_file) return msg;
            if (msg.is_downloading_full_message) {
                show_toast (_("The app file is still downloading"));
                return null;
            }
            if (!msg.can_download_full_message) {
                show_toast (_("The app file is not available for download"));
                return null;
            }

            try {
                show_toast (_("Downloading app…"));
                yield app_rpc.download_full_message (msg.id);
                if (rpc != app_rpc || app_rpc.account_id != account_id) return null;
                var downloaded = yield app_rpc.fetch_message_for (account_id, msg.id);
                if (rpc != app_rpc || app_rpc.account_id != account_id) return null;
                if (downloaded != null && downloaded.has_local_file) {
                    return downloaded;
                }
                show_toast (_("The app file has not finished downloading"));
            } catch (Error e) {
                show_toast (_("App download failed: ") + e.message);
            }
            return null;
        }

        /* ================================================================
         *  Event Loop (delegates to EventHandler)
         * ================================================================ */

        public void request_reload_chats () {
            if (events != null) events.schedule_chats_reload ();
        }

        public void show_chat_info (int chat_id) {
            if (chat_id > 0 && chat_menu != null) chat_menu.show_info (chat_id);
        }

        public void show_contact_profile (int account_id, int contact_id, string? address = null) {
            if (account_id <= 0 || account_id != rpc.account_id) return;
            if (contact_id == 1) {
                show_profile_for_account (account_id);
            } else if (chat_menu != null && (contact_id > 0 || (address != null && address != ""))) {
                chat_menu.show_info (0, contact_id, address);
            }
        }

        /* Queue a notification for a new message or reaction: batch rapid
           arrivals into one banner per chat and check the chat's mute state
           when the batch is flushed. Behavioral contract: docs/notifications.md */
        private void queue_chat_notification (int acct_id, int chat_id, int msg_id,
                                              int contact_id = 0,
                                              string? reaction = null,
                                              IncomingMessage? incoming = null) {
            if (acct_id <= 0 || chat_id <= 0 || events == null
                || !settings.notifications_enabled)
                return;
            /* The app is on screen and focused: the user already sees new
               activity in the app (chat list and account badges), so no
               desktop banner. Hidden, minimized or unfocused: notify. */
            if (is_window_visible () && this.is_active) return;

            var item = track_notification (acct_id, chat_id, msg_id);
            item.incoming = incoming;
            item.contact_id = contact_id;
            item.reaction = reaction;
            pending_notifications.add (item);

            if (notification_flush_timer > 0) return;
            notification_flush_timer = Timeout.add (400, () => {
                notification_flush_timer = 0;
                flush_chat_notifications.begin ();
                return Source.REMOVE;
            });
        }

        /* The chat was read: banners still being composed for it must not appear. */
        private void withdraw_pending_notifications (int acct_id, int chat_id) {
            notification_work.foreach ((item) => {
                if (item.acct_id == acct_id && item.chat_id == chat_id) item.withdrawn = true;
            });
        }

        private PendingNotification track_notification (int acct_id, int chat_id, int msg_id) {
            var item = new PendingNotification ();
            item.acct_id = acct_id;
            item.chat_id = chat_id;
            item.msg_id = msg_id;
            notification_work.add (item);
            return item;
        }

        private async void flush_chat_notifications () {
            var items = pending_notifications;
            pending_notifications = new GenericArray<PendingNotification> ();
            try {
                if (events == null || !settings.notifications_enabled) return;

                int[] acct_ids = {};
                foreach (unowned var item in items) {
                    if (!has_int (acct_ids, item.acct_id)) acct_ids += item.acct_id;
                }

                foreach (int acct_id in acct_ids) {
                    var acct_items = new GenericArray<PendingNotification> ();
                    foreach (var item in items) {
                        if (item.acct_id == acct_id) acct_items.add (item);
                    }
                    yield notification_composer.compose (rpc, acct_id, acct_items);
                }
            } finally {
                foreach (unowned var item in items) notification_work.remove (item);
            }
        }

        private static bool has_int (int[] haystack, int needle) {
            foreach (int x in haystack) {
                if (x == needle) return true;
            }
            return false;
        }

        private async void on_incoming_msg (int acct_id, int chat_id, int msg_id) {
            var incoming = new IncomingMessage (rpc, acct_id, msg_id);
            var mention = track_notification (acct_id, chat_id, msg_id);
            mention.incoming = incoming;
            check_mention.begin (mention, (obj, res) => {
                check_mention.end (res);
                notification_work.remove (mention);
            });
            queue_chat_notification (acct_id, chat_id, msg_id, 0, null, incoming);
            if (acct_id != rpc.account_id) return;

            var view = views.lookup (chat_id);
            bool handled = false;
            if (view != null && events != null && events.syncing) {
                view.mark_messages_stale ();
            } else if (view != null) {
                handled = yield view.handle_incoming_msg (msg_id, incoming);
            }
            if (view != null && !handled) {
                if (chat_id == current_chat_id) {
                    request_messages_reload ();
                }
            }
            request_reload_chats ();
        }

        private void show_header_timer (int64 timer) {
            content_timer_button.visible = timer > 0;
            string label = _("Disappearing messages: %s").printf (ephemeral_duration (timer));
            content_timer_button.tooltip_text = label;
#if A11Y
            content_timer_button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
#endif
        }

        private async void load_header_timer () {
            uint revision = ++header_timer_revision;
            int acct_id = rpc.account_id;
            int chat_id = current_chat_id;
            try {
                var chat = yield rpc.get_full_chat_by_id_for (acct_id, chat_id);
                if (revision != header_timer_revision || acct_id != rpc.account_id
                        || chat_id != current_chat_id || chat == null) return;
                show_header_timer (json_int (chat, "ephemeralTimer"));
            } catch (Error e) {
                // The indicator remains hidden until Core supplies a timer.
            }
        }

        private void on_chat_messages_changed (int acct_id, int chat_id) {
            message_info_changed (acct_id, chat_id);
            if (acct_id != rpc.account_id) return;
            preview_generation++;
            if (chat_id == 0) previews.remove_all ();
            else previews.remove (chat_id);

            var request = pending_webxdc_info_open;
            if (request != null && webxdc_info_open_is_current (request)
                    && (chat_id == 0 || chat_id == request.chat_id))
                check_webxdc_info_open.begin (request);

            if (chat_id > 0) {
                var view = views.lookup (chat_id);
                if (view != null) view.mark_messages_stale ();
                if (chat_id == current_chat_id) request_messages_reload ();
                return;
            }

            mark_all_views_messages_stale ();
            request_messages_reload ();
        }

        /* ================================================================
         *  Actions
         * ================================================================ */

        private async void load_account_menu () {
            if (rpc == null || !rpc.is_connected) {
                account_menu_state = null;
                clear_listbox (account_menu_list);
                var row = new Adw.ActionRow ();
                row.title = _("Not connected");
                row.subtitle = _("Open Settings to configure the RPC server");
                account_menu_list.append (row);
                focus_current_account_menu_row_if_requested ();
                return;
            }

            int gen = ++account_menu_load_gen;
            try {
                var accounts_node = yield rpc.get_all_accounts ();
                if (accounts_node == null) return;
                var accounts = accounts_node.get_array ();

                /* Build the rows off-screen, then swap them in synchronously
                   and only when something visible changed, so the open menu
                   never flashes. */
                var state = new StringBuilder ();
                Adw.ActionRow[] rows = {};
                for (uint i = 0; i < accounts.get_length (); i++) {
                    var acct = accounts.get_object_element (i);
                    int id = (int) acct.get_int_member ("id");
                    rows += yield build_account_menu_row_for_id (
                        id, id == rpc.account_id, state);
                }
                if (gen != account_menu_load_gen) return; /* superseded */
                if (account_menu_state == state.str) {
                    focus_current_account_menu_row_if_requested ();
                    return;
                }
                account_menu_state = state.str;

                clear_listbox (account_menu_list);
                foreach (var row in rows) account_menu_list.append (row);
                if (rows.length == 0) {
                    var empty = new Adw.ActionRow ();
                    empty.title = _("No profiles");
                    empty.subtitle = _("Add a profile to get started");
                    account_menu_list.append (empty);
                }
                account_menu_list.append (build_add_account_row ());
                focus_current_account_menu_row_if_requested ();
            } catch (Error e) {
                if (gen != account_menu_load_gen) return;
                account_menu_state = null;
                clear_listbox (account_menu_list);
                var err_row = new Adw.ActionRow ();
                err_row.use_markup = false;
                err_row.title = _("Error loading accounts");
                err_row.subtitle = e.message;
                account_menu_list.append (err_row);
                focus_current_account_menu_row_if_requested ();
            }
        }

        private void focus_current_account_menu_row_if_requested () {
            if (!focus_current_account_on_menu_load) return;
            focus_current_account_on_menu_load = false;

            Idle.add (() => {
                focus_current_account_menu_row ();
                return Source.REMOVE;
            });
        }

        private void focus_current_account_menu_row () {
            Gtk.ListBoxRow? fallback = null;
            int current_account_id = rpc != null ? rpc.account_id : 0;
            int idx = 0;
            Gtk.ListBoxRow? row;

            while ((row = account_menu_list.get_row_at_index (idx)) != null) {
                if (fallback == null) fallback = row;

                var action_row = row as Adw.ActionRow;
                if (action_row != null &&
                    action_row.get_data<int> ("acct-id") == current_account_id) {
                    row.grab_focus ();
                    return;
                }
                idx++;
            }

            if (fallback != null) fallback.grab_focus ();
        }

        private Adw.ActionRow build_add_account_row () {
            var row = new Adw.ActionRow ();
            row.title = _("Add Profile");
            row.activatable = true;
            row.set_data<int> ("acct-id", -1);

            var icon = new Gtk.Image.from_icon_name ("list-add-symbolic");
            icon.valign = Gtk.Align.CENTER;
            row.add_prefix (icon);

            return row;
        }

        private async Adw.ActionRow build_account_menu_row_for_id (int id,
                                                                   bool current,
                                                                   StringBuilder state) throws Error {
            bool configured = yield rpc.is_configured (id);

            string? email = null;
            string? display_name = null;
            string? avatar = null;
            int unread = 0;
            if (configured) {
                try {
                    email = yield rpc.get_account_address (id);
                    display_name = yield rpc.get_config ("displayname", id);
                    avatar = yield rpc.get_config ("selfavatar", id);
                    unread = yield rpc.get_fresh_msg_count (id);
                } catch (Error ce) { /* ignore */ }
            }
            state.append_printf ("%d|%d|%d|%s|%s|%s|%d\n", id,
                configured ? 1 : 0, current ? 1 : 0, email ?? "",
                display_name ?? "", avatar ?? "", unread);

            return build_account_menu_row (id, configured, current,
                email, display_name, avatar, unread);
        }

        private Adw.ActionRow build_account_menu_row (int id, bool configured,
                                                       bool current,
                                                       string? email,
                                                       string? display_name,
                                                       string? avatar,
                                                       int unread) {
            string title;
            if (display_name != null && display_name.length > 0) {
                title = display_name;
            } else if (configured) {
                title = email ?? _("Account #%d").printf (id);
            } else {
                title = _("Unconfigured account");
            }

            var row = new Adw.ActionRow ();
            row.use_markup = false;
            row.title = title;
            row.subtitle = email ?? "";
            row.activatable = configured && !current;
            row.set_data<int> ("acct-id", id);
            if (current) row.add_css_class ("current-account-row");

            var avatar_widget = new Adw.Avatar (32, title, true);
            avatar_widget.custom_image = load_avatar (avatar);

            if (unread > 0) {
                /* Red counter badge in the bottom-right corner of the avatar
                   for accounts with pending unread notifications. */
                var badge = new Gtk.Label (unread > 99 ? "99+" : unread.to_string ());
                badge.add_css_class ("account-unread-badge");
                badge.halign = Gtk.Align.END;
                badge.valign = Gtk.Align.END;

                var overlay = new Gtk.Overlay ();
                overlay.child = avatar_widget;
                overlay.add_overlay (badge);
                overlay.valign = Gtk.Align.CENTER;
                row.add_prefix (overlay);
            } else {
                row.add_prefix (avatar_widget);
            }

            var edit_btn = new Gtk.Button.from_icon_name ("preferences-system-symbolic");
            edit_btn.valign = Gtk.Align.CENTER;
            edit_btn.add_css_class ("flat");
            edit_btn.tooltip_text = _("Edit profile");
            edit_btn.sensitive = configured;
            edit_btn.clicked.connect (() => {
                account_popover.popdown ();
                show_profile_for_account (id);
            });
            row.add_suffix (edit_btn);

            if (!configured) {
                var status = new Gtk.Label (_("Not configured"));
                status.add_css_class ("caption");
                status.add_css_class ("dim-label");
                status.valign = Gtk.Align.CENTER;
                row.add_suffix (status);
            }

            return row;
        }

        private void on_account_menu_row_activated (Gtk.ListBoxRow row) {
            var action_row = row as Adw.ActionRow;
            if (action_row == null) return;
            int acct_id = action_row.get_data<int> ("acct-id");
            if (acct_id == -1) {
                account_popover.popdown ();
                on_add_account ();
                return;
            }
            if (!action_row.activatable || acct_id <= 0 || acct_id == rpc.account_id) return;

            account_popover.popdown ();
            switch_account.begin (acct_id);
        }

        private const string[] ADD_PROFILE_METHODS = {
            "contact-new-symbolic", N_("Create new profile"), N_("Pick a chatmail relay and create a new account"),
            "phone-symbolic", N_("Import from another device"), N_("Link to an existing profile on the same network"),
            "mail-message-new-symbolic", N_("Use classic email address"), N_("Sign in with an existing email account"),
            "mail-attachment-symbolic", N_("Use invitation code"), N_("Join via a dcaccount: link or QR code"),
        };

        // Modal Adw.Dialog with a vertical box whose first child is a header
        // bar; the caller fills `box` and sets it as dialog content.
        private Adw.Dialog make_modal (string title, int width, out Gtk.Box box) {
            var dialog = new Adw.Dialog ();
            dialog.title = title;
            dialog.content_width = width;
            box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            box.append (new Adw.HeaderBar ());
            return dialog;
        }

        private void on_add_account () {
            if (active_modal != null) return;

            Gtk.Box box;
            var dialog = make_modal (_("Add Profile"), 460, out box);

            var intro = new Gtk.Label (_("Choose how you want to add a profile."));
            intro.halign = Gtk.Align.START;
            intro.margin_start = intro.margin_end = 12;
            intro.margin_top = 12;
            intro.add_css_class ("dim-label");
            box.append (intro);

            box.append (build_add_profile_methods (dialog));
            dialog.child = box;
            present_modal (dialog);
        }

        private Gtk.ListBox build_add_profile_methods (Adw.Dialog? dialog = null) {
            var list = new Gtk.ListBox ();
            list.selection_mode = Gtk.SelectionMode.NONE;
            list.add_css_class ("boxed-list");
            list.margin_start = list.margin_end = 12;
            list.margin_top = 8;
            list.margin_bottom = 12;

            for (int i = 0; i + 2 < ADD_PROFILE_METHODS.length; i += 3) {
                list.append (build_add_method_row (ADD_PROFILE_METHODS[i],
                    ADD_PROFILE_METHODS[i + 1], ADD_PROFILE_METHODS[i + 2]));
            }

            list.row_activated.connect ((row) => {
                string method = row.get_data<string> ("add-method");
                if (dialog != null) dialog.close ();
                on_add_account_method_selected (method);
            });
            return list;
        }

        private Adw.ActionRow build_add_method_row (string icon_name,
                                                     string title,
                                                     string subtitle) {
            var row = new Adw.ActionRow ();
            row.title = _(title);
            row.subtitle = _(subtitle);
            row.activatable = true;
            row.set_data<string> ("add-method", title);

            var icon = new Gtk.Image.from_icon_name (icon_name);
            icon.valign = Gtk.Align.CENTER;
            row.add_prefix (icon);

            var chevron = new Gtk.Image.from_icon_name ("go-next-symbolic");
            chevron.valign = Gtk.Align.CENTER;
            chevron.add_css_class ("dim-label");
            row.add_suffix (chevron);

            return row;
        }

        private void on_add_account_method_selected (string method) {
            if (method == "Use classic email address") {
                show_classic_email_dialog ();
            } else if (method == "Import from another device") {
                show_secondary_device_dialog ();
            } else if (method == "Create new profile") {
                show_create_profile_dialog ();
            } else if (method == "Use invitation code") {
                show_invitation_code_profile_dialog ();
            }
        }

        private void show_create_profile_dialog () {
            if (!can_show_rpc_modal ()) return;

            var dialog = new CreateProfileDialog (rpc, events);
            dialog.account_created.connect ((new_id) => {
                after_profile_created.begin (new_id);
            });
            present_modal (dialog);
        }

        private async void after_profile_created (int new_id) {
            if (yield switch_account (new_id)) show_toast (_("Profile created"));
        }

        private void show_invitation_code_profile_dialog () {
            if (!can_show_rpc_modal ()) return;

            var dialog = new InvitationCodeProfileDialog (rpc, events);
            dialog.account_created.connect ((new_id, chat_id) => {
                after_invitation_profile_created.begin (new_id, chat_id);
            });
            present_modal (dialog);
        }

        private async void after_invitation_profile_created (int new_id,
                                                            int chat_id) {
            if (yield switch_account (new_id)) {
                if (chat_id > 0) {
                    yield load_chats ();
                    select_chat_by_id (chat_id);
                }
                show_toast (chat_id > 0
                    ? _("Profile created and invitation accepted")
                    : _("Profile created"));
            }
        }

        private void show_secondary_device_dialog () {
            if (!can_show_rpc_modal ()) return;

            var dialog = new ReceiveBackupDialog (rpc, events);
            dialog.account_imported.connect ((new_id) => {
                after_secondary_device_imported.begin (new_id);
            });
            present_modal (dialog);
        }

        private async void after_secondary_device_imported (int new_id) {
            if (yield switch_account (new_id)) show_toast (_("Profile imported"));
        }

        private void show_classic_email_dialog () {
            if (!can_show_rpc_modal ()) return;

            var dialog = new ClassicEmailDialog (rpc, events);
            dialog.account_created.connect ((new_id) => {
                after_profile_created.begin (new_id);
            });
            present_modal (dialog);
        }

        public async void set_auto_download_limit (int bytes) {
            settings.save_auto_download_limit (bytes);
            if (!rpc.is_connected) return;
            try {
                yield ((Dc.Application) application).core.apply_auto_download_limit ();
            } catch (Error e) {
                show_toast (_("Unable to update attachment downloads: ") + e.message);
            }
        }

        public async bool switch_account (int acct_id, bool restore_last_chat = true) {
            if (backup_busy || switching_account) return false;
            if (acct_id <= 0 || acct_id == rpc.account_id) return false;

            var client = rpc;
            switching_account = true;
            try {
                yield client.select_account (acct_id);
                if (rpc != client) return false;
                yield reload_active_account (acct_id, restore_last_chat);
                if (rpc != client) return false;
                /* IO stays running for every account, so switching only changes
                   which account is shown — the others keep fetching mail in the
                   background. Re-asserting all-accounts IO here is idempotent and
                   also covers accounts created during this session. */
                try { yield core.start_io (); }
                catch (Error e) {
                    if (rpc == client) show_toast (_("Connection setup error: ") + e.message);
                }
                return rpc == client;
            } catch (Error e) {
                if (rpc == client) show_error (this, e.message);
                return false;
            } finally {
                switching_account = false;
            }
        }

        private void show_profile_for_account (int acct_id) {
            if (acct_id <= 0) return;

            var dialog = new ProfileDialog (rpc, settings, events, acct_id);
            dialog.profile_updated.connect (() => {
                if (acct_id == rpc.account_id) {
                    load_profile_avatar.begin ();
                }
            });
            dialog.account_deleted.connect ((deleted_id, was_active) => {
                after_profile_deleted.begin (deleted_id, was_active);
            });
            dialog.present (this);
        }

        private async void after_profile_deleted (int deleted_id,
                                                  bool was_current_account) {
            settings.save_last_chat (active_accounts_path, deleted_id, 0);
            bool switched_account = false;
            notification_work.foreach ((item) => {
                if (item.acct_id == deleted_id) item.withdrawn = true;
            });
            if (events != null) events.clear_notifications_for_account (deleted_id);

            if (was_current_account) {
                switched_account = yield switch_to_first_configured_account (
                    deleted_id);
                if (!switched_account) {
                    yield reload_active_account (0);
                }
            }

            yield update_unread_indicators ();
            show_toast (switched_account
                ? _("Profile deleted; switched profile")
                : _("Profile deleted"));
        }

        private async bool switch_to_first_configured_account (int skip_id) {
            try {
                var accounts_node = yield rpc.get_all_accounts ();
                if (accounts_node == null) return false;

                var accounts = accounts_node.get_array ();
                for (uint i = 0; i < accounts.get_length (); i++) {
                    var acct = accounts.get_object_element (i);
                    int id = (int) acct.get_int_member ("id");
                    if (id <= 0 || id == skip_id) continue;

                    bool configured = false;
                    try {
                        configured = yield rpc.is_configured (id);
                    } catch (Error e) {
                        continue;
                    }
                    if (configured && yield switch_account (id)) {
                        return true;
                    }
                }
            } catch (Error e) {
                show_toast (_("Failed to select another profile: ") + e.message);
            }
            return false;
        }

        private async void load_profile_avatar () {
            if (rpc.account_id <= 0) {
                profile_unread_badge.visible = false;
                return;
            }

            try {
                string? name = yield rpc.get_config ("displayname", rpc.account_id);
                string? avatar = yield rpc.get_config ("selfavatar", rpc.account_id);

                MessageRow.self_avatar_path = avatar;
                profile_avatar.text = name ?? "";
                profile_avatar.custom_image = load_avatar (avatar);
            } catch (Error e) {
                /* ignore */
            }
            yield update_unread_indicators ();
        }

        /* Toggle the red circle on the header avatar and, while the avatar
           menu is open, refresh its per-account counters. The circle flags
           that *another* account has notification-worthy unread messages, so
           the user knows to open the account menu and switch — it stays put
           regardless of window focus and isn't cleared by reading the current
           account (whose own unread is already shown in the chat list). */
        private async void update_unread_indicators () {
            if (profile_unread_badge == null) return;
            if (unread_update_loading) {
                schedule_unread_update ();
                return;
            }
            unread_update_loading = true;
            try {
                bool other_unread = false;
                if (rpc != null && rpc.is_connected && rpc.account_id > 0) {
                    try {
                        var accounts_node = yield rpc.get_all_accounts ();
                        if (accounts_node != null) {
                            var accounts = accounts_node.get_array ();
                            for (uint i = 0; i < accounts.get_length (); i++) {
                                var acct = accounts.get_object_element (i);
                                int id = (int) acct.get_int_member ("id");
                                if (id <= 0 || id == rpc.account_id) continue;
                                if ((yield rpc.get_fresh_msg_count (id)) > 0) {
                                    other_unread = true;
                                    break;
                                }
                            }
                        }
                    } catch (Error e) {
                        return;
                    }
                }
                profile_unread_badge.visible = other_unread;
                if (account_popover != null && account_popover.get_visible ()) {
                    yield load_account_menu ();
                }
            } finally {
                unread_update_loading = false;
            }
        }

        private void schedule_unread_update () {
            if (unread_update_timer != 0) return;
            unread_update_timer = Timeout.add (events != null && events.syncing ? 1500 : 150, () => {
                unread_update_timer = 0;
                update_unread_indicators.begin ();
                return Source.REMOVE;
            });
        }

        private void on_new_chat () {
            if (!can_show_account_modal ()) return;

            var picker = new ContactPickerDialog (rpc, null, null, false, false, true);
            picker.import_requested.connect (() => pick_vcard_file.begin ());
            picker.contact_picked.connect ((contact_id, email) => {
                create_chat_by_email.begin (email, contact_id);
            });
            present_modal (picker);
        }

        private async void create_chat_by_email (string email, int contact_id = 0) {
            if (rpc.account_id <= 0) return;
            int account_id = rpc.account_id;
            try {
                if (contact_id <= 0) contact_id = yield rpc.get_or_create_contact_for (account_id, email);
                int chat_id = yield rpc.get_or_create_chat_by_contact_for (account_id, contact_id);
                if (rpc.account_id != account_id) return;

                yield load_chats ();
                select_chat_by_id (chat_id);

                show_toast (_("Chat created with ") + email);
            } catch (Error e) {
                show_toast (_("Failed to create chat: ") + e.message);
            }
        }

        private void on_new_group () {
            show_group_dialog (false);
        }

        private void on_new_channel () {
            show_group_dialog (true);
        }

        private void show_group_dialog (bool is_channel) {
            if (!can_show_account_modal ()) return;

            var dialog = new NewGroupDialog (rpc, is_channel);
            dialog.group_created.connect ((chat_id) => {
                after_group_created.begin (chat_id, is_channel);
            });
            present_modal (dialog);
        }

        private async void after_group_created (int chat_id, bool is_channel) {
            yield load_chats ();
            select_chat_by_id (chat_id);
            show_toast (is_channel ? _("Channel created") : _("Group created"));
        }

        public void scroll_to_message (int msg_id) {
            var v = current_view ();
            if (v != null) v.scroll_to_message (msg_id);
        }

        /* Jump to a message in a specific chat (gallery "View in
           Conversation"). The gallery can be opened for a chat that is
           not the current one; selecting the already-current chat again
           would re-run on_reselected and scroll to the bottom, so only
           switch when needed. scroll_to_message survives the chat still
           loading: it parks the ID in pending_scroll_message_id and
           load_messages resumes it. */
        public void open_conversation_message (int chat_id, int msg_id) {
            if (current_chat_id != chat_id
                    && !select_chat_by_id (chat_id)) return;
            scroll_to_message (msg_id);
        }

        public async void open_media_message (int acct_id, int chat_id,
                                              int msg_id) {
            yield open_chat_from_notification (acct_id, chat_id);
            if (current_chat_id == chat_id) scroll_to_message (msg_id);
        }

        public void navigate_voice_playback (int direction) {
            var item = AudioPlayback.shared ().current_item;
            if (item == null || direction == 0) return;
            if (item.account_id != rpc.account_id) {
                navigate_voice_after_open.begin (
                    item.account_id, item.chat_id, item.message_id, direction);
                return;
            }
            var view = views.lookup (item.chat_id);
            if (view != null) {
                view.request_voice_navigation (direction);
            } else {
                navigate_voice_after_open.begin (
                    item.account_id, item.chat_id, item.message_id, direction);
            }
        }

        private async void navigate_voice_after_open (int acct_id, int chat_id,
                                                       int msg_id,
                                                       int direction) {
            yield open_media_message (acct_id, chat_id, msg_id);
            var item = AudioPlayback.shared ().current_item;
            if (item == null || item.account_id != acct_id
                    || item.chat_id != chat_id || item.message_id != msg_id)
                return;
            var view = views.lookup (chat_id);
            if (view != null) view.request_voice_navigation (direction);
        }

        /* Entry point for the "app.open-chat" action fired when the user
           clicks a message notification: bring the owning account forward
           (it may be a background one) and open the chat. */
        public async void open_chat_from_notification (int acct_id, int chat_id) {
            if (acct_id > 0 && acct_id != rpc.account_id) {
                if (!yield switch_account (acct_id, chat_id <= 0)) return;
            }
            if (chat_id <= 0) return;
            if (acct_id > 0 && acct_id != rpc.account_id) return;
            search_open_generation++;
            yield open_chat_from_details (rpc.account_id, chat_id);
        }

        public async void open_chat_from_details (int acct_id, int chat_id) {
            if (acct_id <= 0 || acct_id != rpc.account_id || chat_id <= 0
                    || select_chat_by_id (chat_id)) return;

            var client = rpc;
            try {
                var ids = new Json.Array ();
                ids.add_int_element (chat_id);
                var items = yield client.get_chatlist_items_by_entries_for (acct_id, ids);
                if (rpc != client || acct_id != rpc.account_id) return;

                var item = items != null ? json_obj (items, chat_id.to_string ()) : null;
                if (item == null || json_str (item, "kind") == "Error") {
                    show_toast (_("Chat is no longer available"));
                    return;
                }
                var entry = RpcParsers.parse_chat_item (chat_id, item);
                if (showing_archived != entry.is_archived) {
                    showing_archived = entry.is_archived;
                    search_entry.text = "";
                    update_archived_toggle ();
                }
                yield load_chats ();
                if (rpc != client || acct_id != rpc.account_id || select_chat_by_id (chat_id)) return;

                mark_current_chat_row (null);
                open_chat (chat_id, entry);
            } catch (Error e) {
                if (rpc == client && acct_id == rpc.account_id)
                    show_toast (_("Could not open chat: ") + e.message);
            }
        }

        /* Main menu. Hand-built rather than a GLib.Menu-backed
           GtkPopoverMenu: GtkModelButton names itself through a
           presentational label, which GTK's AccessKit backend leaves to
           AccessKit to resolve, so NVDA read the menu as empty items
           (#57). The win.* actions stay: the accelerators bind to them. */
        private Gtk.Popover build_app_menu () {
            window_action ("new-chat").activate.connect (() => { on_new_chat (); });
            window_action ("new-group").activate.connect (() => { on_new_group (); });
            window_action ("new-channel").activate.connect (() => { on_new_channel (); });
            window_action ("use-invite-link").activate.connect (() => { show_use_invite_link_dialog (); });
            window_action ("refresh").activate.connect (() => { load_chats.begin (); });
            window_action ("settings").activate.connect (() => { show_settings_dialog (); });
            window_action ("stickers").activate.connect (() => { show_stickers_dialog (); });
            window_action ("webxdc-apps").activate.connect (() => { show_webxdc_apps_dialog (); });
            window_action ("shortcuts").activate.connect (() => { show_keyboard_shortcuts_dialog (); });
            window_action ("about").activate.connect (() => { show_about_dialog (); });
            window_action ("quit").activate.connect (() => { handle_primary_q (); });
            window_action ("font-increase").activate.connect (() => { adjust_font_size (1); });
            window_action ("font-decrease").activate.connect (() => { adjust_font_size (-1); });
            window_action ("font-reset").activate.connect (() => {
                settings.save_font_size (FONT_SIZE_SYSTEM);
            });

            var popover = new Gtk.Popover ();
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            box.add_css_class ("menu");
            popover.child = box;
            foreach (unowned AppMenuEntry e in build_app_menu_entries ()) {
                if (e.label == null) {
                    box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                    continue;
                }
                string action = "win." + e.action;
                var btn = new PopoverButton (popover, e.label, false, true,
                                             accel_label (action), true);
                btn.selected.connect (() => activate_action_variant (action, null));
                box.append (btn);
            }
            return popover;
        }

        private struct AppMenuEntry {
            public unowned string? label;
            public unowned string? action;
        }

        /* Main-menu rows in order; a null label is a separator. */
        private AppMenuEntry[] build_app_menu_entries () {
            return new AppMenuEntry[] {
                { _("New Chat"), "new-chat" },
                { _("New Group"), "new-group" },
                { _("New Channel"), "new-channel" },
                { _("Use Invite Link"), "use-invite-link" },
                { null, null },
                { _("Stickers"), "stickers" },
                { _("Apps"), "webxdc-apps" },
                { null, null },
                { _("Settings"), "settings" },
                { _("Shortcuts"), "shortcuts" },
                { _("About"), "about" },
                { null, null },
                { _("Quit"), "quit" },
            };
        }

        /* Display form of an action's first accelerator, or null. The
           window's application property is still unset while construct
           runs, hence the process-wide default. */
        private static string? accel_label (string action) {
            var app = GLib.Application.get_default () as Gtk.Application;
            var accels = app.get_accels_for_action (action);
            if (accels.length == 0) return null;
            uint key;
            Gdk.ModifierType mods;
            if (!Gtk.accelerator_parse (accels[0], out key, out mods)) return null;
            return Gtk.accelerator_get_label (key, mods);
        }

        private SimpleAction window_action (string name) {
            var action = new SimpleAction (name, null);
            add_action (action);
            return action;
        }

        private void show_about_dialog () {
            var about = new Adw.AboutDialog ();
            about.application_name = Parla.AppData.NAME;
            about.application_icon = Parla.AppData.ID;
            about.version = Parla.VERSION;
            about.developer_name = Parla.AppData.DEVELOPER;
            /* Avoid the same Vala strv constness mismatch as GTK's
               accelerator API; the GObject property owns a copied strv. */
            about.set ("developers", Parla.AppData.developers ());
            about.license_type = Gtk.License.GPL_3_0;
            about.website = Parla.AppData.WEBSITE;
            about.issue_url = Parla.AppData.ISSUE_URL;
            about.comments = _(Parla.AppData.COMMENTS);
            about.release_notes_version = Parla.VERSION;
            about.release_notes = Parla.AppData.release_notes ();
            about.present (this);
        }

        /* Entry point for invite links that arrive from outside the menu:
           a click on an "openpgp4fpr:" / "https://i.delta.chat/" link in a
           message, or the system handing us such a URI on the command line.
           Brings the window forward and opens the join dialog pre-filled; if
           no profile is connected yet (e.g. a cold start triggered by the
           link), the URI is parked and opened once try_connect finishes. */
        public void handle_invite_uri (string uri) {
            restore_from_tray ();

            if (rpc == null || rpc.account_id <= 0) {
                pending_invite_uri = uri;
                    show_toast (_("Invite link will open once a profile is ready"));
                return;
            }
            show_use_invite_link_dialog (uri);
        }

        public void handle_vcard_file (File file) {
            restore_from_tray ();
            if (rpc == null || rpc.account_id <= 0 || connecting_rpc) {
                pending_vcard_files += file;
                show_toast (_("Contact file will open once a profile is ready"));
                return;
            }
            VcardDialog.open_file.begin (this, rpc, rpc.account_id, file);
        }

        public async void handle_webxdc_files (File[] files) {
            var opened = new GenericArray<LocalFile> ();
            foreach (var file in files) {
                try {
                    var info = yield LocalFile.query_info (file,
                        "standard::type,standard::display-name,standard::content-type");
                    if (info.get_file_type () != FileType.REGULAR)
                        throw new IOError.NOT_REGULAR_FILE (_("Select a Webxdc file"));

                    string? name = info.get_display_name ();
                    if (!AttachmentTypes.is_webxdc (name)) {
                        string? basename = file.get_basename ();
                        string? type = info.get_content_type ();
                        if (AttachmentTypes.is_webxdc (basename)) {
                            name = basename;
                        } else if (type != null && (type == "application/x-webxdc"
                                   || ContentType.get_mime_type (type) == "application/x-webxdc")) {
                            name = name == null || name.length == 0 ? "app.xdc" : name + ".xdc";
                        } else {
                            throw new IOError.INVALID_DATA (_("Select a Webxdc file"));
                        }
                    }
                    opened.add (yield LocalFile.from_file (file, name));
                } catch (Error e) {
                    show_toast (_("Attach failed: ") + e.message);
                }
            }
            if (opened.length == 0) return;
            foreach (var file in opened) pending_webxdc_files.add (file);
            if (rpc == null || rpc.account_id <= 0 || connecting_rpc)
                show_toast (_("Webxdc files will open once a profile is ready"));
            show_pending_webxdc_files ();
        }

        private void show_pending_webxdc_files () {
            if (pending_webxdc_files.length == 0 || rpc == null
                || !rpc.is_connected || connecting_rpc || !can_show_account_modal ()) return;

            var files = pending_webxdc_files;
            pending_webxdc_files = new GenericArray<LocalFile> ();
            int account_id = rpc.account_id;
            var picker = new ContactPickerDialog (rpc, chat_store, _("Attach Webxdc To"));
            picker.chat_picked.connect ((chat_id) => {
                attach_webxdc_to_chat.begin (files, account_id, chat_id);
            });
            picker.contact_picked.connect ((contact_id, email) => {
                attach_webxdc_to_chat.begin (files, account_id, 0, contact_id, email);
            });
            present_modal (picker);
        }

        private async void attach_webxdc_to_chat (GenericArray<LocalFile> files,
                int account_id, int chat_id, int contact_id = 0, string? email = null) {
            try {
                if (account_id != rpc.account_id) return;
                if (chat_id == 0) {
                    if (contact_id == 0)
                        contact_id = yield rpc.get_or_create_contact_for (account_id, email);
                    chat_id = yield rpc.get_or_create_chat_by_contact_for (account_id, contact_id);
                }
                yield open_chat_from_details (account_id, chat_id);
                if (account_id != rpc.account_id || current_chat_id != chat_id) return;
                var view = current_view ();
                if (view != null) {
                    foreach (var file in files) view.attach_dropped_file (file);
                }
            } catch (Error e) {
                show_toast (_("Attach failed: ") + e.message);
            }
        }

        private async void pick_vcard_file () {
            var dialog = new Gtk.FileDialog ();
            dialog.title = _("Open Contact File");
            var filter = new Gtk.FileFilter ();
            filter.name = _("vCard files");
            filter.add_suffix ("vcf");
            var filters = new GLib.ListStore (typeof (Gtk.FileFilter));
            filters.append (filter);
            dialog.filters = filters;
            try {
                var file = yield dialog.open (this, null);
                handle_vcard_file (file);
            } catch (Error e) {
                if (!is_dialog_dismissal (e)) show_toast (e.message);
            }
        }

        private void show_use_invite_link_dialog (string? prefill = null) {
            if (active_modal != null) return;
            if (rpc.account_id <= 0) {
                show_toast (_("No active profile"));
                return;
            }

            Gtk.Box box;
            var dialog = make_modal (_("Use Invite Link"), 460, out box);

            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            content.margin_start = 18;
            content.margin_end = 18;
            content.margin_top = 12;
            content.margin_bottom = 18;

            var label = new Gtk.Label (_("Paste a Delta Chat invite link."));
            label.halign = Gtk.Align.START;
            label.xalign = 0;
            label.wrap = true;
            label.add_css_class ("dim-label");
            content.append (label);

            var entry = new Gtk.Entry ();
            entry.placeholder_text = _("https://i.delta.chat/#...");
            entry.input_purpose = Gtk.InputPurpose.URL;
            entry.hexpand = true;
            content.append (entry);

            var status = new Gtk.Label ("");
            status.halign = Gtk.Align.START;
            status.xalign = 0;
            status.wrap = true;
            status.add_css_class ("dim-label");
            content.append (status);

            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            actions.halign = Gtk.Align.END;
            actions.margin_top = 6;

            var cancel_btn = new Gtk.Button.with_label (_("Cancel"));
            cancel_btn.clicked.connect (() => { dialog.close (); });
            actions.append (cancel_btn);

            var add_btn = new Gtk.Button.with_label (_("Add"));
            add_btn.add_css_class ("suggested-action");
            add_btn.sensitive = false;
            add_btn.clicked.connect (() => {
                use_invite_link.begin (dialog, entry, status, add_btn);
            });
            actions.append (add_btn);
            content.append (actions);

            entry.changed.connect (() => {
                add_btn.sensitive = entry.text.strip ().length > 0;
                status.label = "";
            });
            entry.activate.connect (() => {
                if (add_btn.sensitive) {
                    use_invite_link.begin (dialog, entry, status, add_btn);
                }
            });

            box.append (content);
            dialog.child = box;
            present_modal (dialog);

            /* When the link came from a click or the system handler, drop it
               straight in so the user only has to confirm with "Add". */
            if (prefill != null && prefill.strip ().length > 0) {
                entry.text = prefill.strip ();
                add_btn.sensitive = true;
                add_btn.grab_focus ();
            } else {
                entry.grab_focus ();
            }
        }

        private async void use_invite_link (Adw.Dialog dialog,
                                            Gtk.Entry entry,
                                            Gtk.Label status,
                                            Gtk.Button add_btn) {
            string invite_link = entry.text.strip ();
            if (invite_link.length == 0) return;

            add_btn.sensitive = false;
            entry.sensitive = false;
            status.label = _("Checking invite link…");

            try {
                var qr = yield rpc.check_qr (rpc.account_id, invite_link);
                if (qr == null || !qr.has_member ("kind")) {
                    status.label = _("This is not a valid invite link.");
                    return;
                }

                string kind = qr.get_string_member ("kind");

                /* check_qr resolves a link relative to the current account.
                   Someone else's invite is an "ask*" kind we can join. Our own
                   invite comes back as withdraw* (token still active) or
                   revive* (token withdrawn) — see core/src/qr.rs. Those are not
                   errors: the link is ours to share, and a revive* simply means
                   it must be re-activated before others can use it. */
                switch (kind) {
                case "askVerifyContact":
                case "askVerifyGroup":
                case "askJoinBroadcast":
                    {
                        status.label = _("Accepting invite link…");
                        int chat_id = yield rpc.secure_join (rpc.account_id, invite_link);
                        yield load_chats ();
                        select_chat_by_id (chat_id);
                        dialog.close ();
                        show_toast (_("Invite link accepted"));
                    }
                    break;

                case "reviveVerifyContact":
                case "reviveVerifyGroup":
                case "reviveJoinBroadcast":
                    /* Our own link, currently inactive — activate it so others
                       can join. */
                    status.label = _("Activating your invite link…");
                    yield rpc.set_config_from_qr (rpc.account_id, invite_link);
                    status.label = _("This is your own invite link. It is now active — "
                        + "share it with others so they can join.");
                    break;

                case "withdrawVerifyContact":
                case "withdrawVerifyGroup":
                case "withdrawJoinBroadcast":
                    /* Our own link, already active. Nothing to join — just tell
                       the user it is ready to share. */
                    status.label = _("This is your own invite link and it is active. "
                        + "Share it with others so they can join.");
                    break;

                default:
                    status.label = _("This is not a contact, group, or channel invite link.");
                    break;
                }
            } catch (Error e) {
                status.label = _("Invite link failed: ") + e.message;
            } finally {
                if (active_modal == dialog) {
                    entry.sensitive = true;
                    add_btn.sensitive = entry.text.strip ().length > 0;
                }
            }
        }

        private void show_stickers_dialog () {
            if (active_modal != null) return;
            present_modal (new StickerManagerDialog (this));
        }

        private void show_webxdc_apps_dialog () {
            if (!can_show_rpc_modal ()) return;
            present_modal (new WebxdcManagerDialog (this, rpc));
        }

        private void show_settings_dialog () {
            if (active_modal != null) return;

            var dialog = new SettingsDialog (this, rpc);
            dialog.closed.connect (() => {
                if (!rpc.is_connected &&
                    settings.effective_rpc_server_path ().length > 0) {
                    try_connect.begin ();
                }
            });
            present_modal (dialog);
        }

        private async void load_account_chats (bool restore_last_chat = true) {
            var client = rpc;
            int account_id = client.account_id;
            int chat_id = restore_last_chat && current_chat_id == 0 && search_entry.text == ""
                ? settings.get_last_chat (active_accounts_path, account_id) : 0;
            uint open_generation = search_open_generation;
            yield load_chats (chat_id);
            if (chat_id > 0 && rpc == client && rpc.account_id == account_id
                    && current_chat_id == 0 && search_open_generation == open_generation)
                select_chat_by_id (chat_id);
        }

        private async void reload_active_account (int acct_id, bool restore_last_chat = true) {
            var client = rpc;
            /* Closing a conversation can flush a draft to the outgoing account. */
            reset_chat_ui ();
            client.account_id = acct_id;
            sync_webxdc_chat_visibility ();
            refresh_disk_space_warning.begin ();
            if (events != null) events.refresh_connectivity ();

            if (acct_id <= 0) {
                clear_self_identity ();
                profile_avatar.text = "";
                profile_avatar.custom_image = null;
                profile_unread_badge.visible = false;
                show_profile_setup ();
                return;
            }

            show_empty_status ("parla-welcome", Parla.AppData.NAME,
                _("Select a chat to start messaging."));
            yield load_self_identity ();
            if (rpc != client || rpc.account_id != acct_id) return;
            yield load_account_chats (restore_last_chat);
            if (rpc != client || rpc.account_id != acct_id) return;
            yield load_profile_avatar ();
            if (events != null && !events.is_listening) {
                events.start.begin ();
            }
            show_pending_webxdc_files ();
        }

        private void discard_all_views () {
            pending_webxdc_info_open = null;
            var iter = HashTableIter<int, ConversationView> (views);
            int k;
            ConversationView v;
            while (iter.next (out k, out v)) {
                v.close ();
                content_stack.remove (v);
            }
            views.remove_all ();
            view_recency = {};
        }

        public override void dispose () {
            voice_call?.finish (_("Call ended"), true);
            voice_call?.destroy ();
            voice_call = null;
            release_focus_scroll (dialog_focus_scroll);
            dialog_focus_scroll = null;
            if (unread_update_timer != 0) {
                Source.remove (unread_update_timer);
                unread_update_timer = 0;
            }
            discard_all_views ();
            base.dispose ();
        }

        private void mark_all_views_messages_stale () {
            var iter = HashTableIter<int, ConversationView> (views);
            int k;
            ConversationView v;
            while (iter.next (out k, out v)) {
                v.mark_messages_stale ();
            }
        }

        private void toggle_sidebar_button () {
            if (split_view.collapsed) {
                toggle_collapsed_sidebar ();
            } else {
                toggle_sidebar_visibility ();
            }
        }

        private void toggle_collapsed_sidebar () {
            split_view.show_sidebar = !split_view.show_sidebar;
        }

        private void toggle_sidebar_visibility () {
            if (split_view.collapsed) {
                toggle_collapsed_sidebar ();
                return;
            }
            bool showing = !split_view.show_sidebar;
            /* Whether focus is about to be orphaned by hiding the sidebar,
               measured before the sidebar goes away. */
            var focus = get_focus ();
            bool focus_in_sidebar = focus != null
                && focus.is_ancestor (sidebar_box);
            settings.save_sidebar_mode (
                showing ? SidebarMode.FULL : SidebarMode.HIDDEN);
            apply_sidebar_mode (true);
            /* Keep the keyboard where the user expects it: on the open
               chat's row when the sidebar appears, on the header's first
               button when it disappears and left focus behind (#57). */
            if (showing) {
                if (current_chat_row != null) current_chat_row.grab_focus ();
                else search_entry.grab_focus ();
            } else if (focus_in_sidebar) {
                sidebar_toggle_btn.grab_focus ();
            }
        }

        private void toggle_sidebar_width () {
            settings.save_sidebar_mode (
                settings.sidebar_mode == SidebarMode.COMPACT
                    ? SidebarMode.FULL
                    : SidebarMode.COMPACT);
            apply_sidebar_mode (true);
        }

        private void apply_sidebar_mode (bool update_visibility) {
            var mode = settings.sidebar_mode;
            if (split_view.collapsed && mode == SidebarMode.COMPACT) mode = SidebarMode.FULL;
            sidebar_toggle_btn.icon_name = split_view.collapsed
                ? "go-previous-symbolic" : "sidebar-show-symbolic";
            if (mode == SidebarMode.COMPACT) {
                if (update_visibility) split_view.show_sidebar = true;
                split_view.desktop.sidebar_width_unit = Adw.LengthUnit.PX;
                split_view.desktop.min_sidebar_width = COMPACT_SIDEBAR_WIDTH;
                split_view.desktop.max_sidebar_width = COMPACT_SIDEBAR_WIDTH;
                split_view.desktop.sidebar_width_fraction = 0.0;
                sidebar_box.add_css_class ("sidebar-compact");
                search_entry.visible = false;
                search_entry.text = "";
                sidebar_menu_button.visible = false;
                sidebar_title.visible = false;
                sidebar_title.title = "";
                set_compact_header_chrome (true);
            } else {
                /* FULL and HIDDEN share the expanded layout; they differ only
                   in whether the sidebar starts shown and the toggle's verb. */
                bool hidden = mode == SidebarMode.HIDDEN;
                if (update_visibility) split_view.show_sidebar = !hidden;
                split_view.desktop.sidebar_width_unit = Adw.LengthUnit.SP;
                split_view.desktop.min_sidebar_width = FULL_SIDEBAR_MIN_WIDTH;
                split_view.desktop.max_sidebar_width = FULL_SIDEBAR_MAX_WIDTH;
                split_view.desktop.sidebar_width_fraction = 0.32;
                sidebar_box.remove_css_class ("sidebar-compact");
                search_entry.visible = true;
                sidebar_menu_button.visible = true;
                sidebar_title.visible = true;
                sidebar_title.title = Parla.AppData.NAME;
                set_compact_header_chrome (false);
            }
            set_sidebar_toggle_tooltip (!split_view.show_sidebar);
            apply_compact_to_rows (mode == SidebarMode.COMPACT);
            update_archived_toggle ();
        }

        private void set_sidebar_toggle_tooltip (bool hidden) {
            sidebar_toggle_btn.tooltip_text =
                (split_view.collapsed ? _("Back to Chats (%s)")
                    : hidden ? _("Show Sidebar (%s)") : _("Hide Sidebar (%s)")).printf (
                    Platform.primary_shortcut_text ("S"));
        }

        private void set_compact_header_chrome (bool compact) {
            if (!Platform.is_macos ()) return;
            sidebar_header.show_start_title_buttons = !compact;
            sidebar_header.show_end_title_buttons = !compact;
        }

        private void apply_compact_to_rows (bool compact) {
            int idx = 0;
            Gtk.ListBoxRow? row;
            while ((row = chat_listbox.get_row_at_index (idx)) != null) {
                var chat_row = row.child as ChatRow;
                if (chat_row != null) chat_row.set_compact (compact);
                idx++;
            }
        }

        private bool on_window_key_pressed (uint keyval, uint keycode,
                                            Gdk.ModifierType state) {
            /* Keep viewer keys out of the chat and its shortcuts. */
            if (image_viewer.visible) {
                return image_viewer.handle_key (keyval, state);
            }
            if (video_player.visible) {
                return video_player.handle_key (keyval);
            }

            /* Any non-Escape key (modifiers excepted) breaks a pending
               double-Escape. */
            if (keyval != Gdk.Key.Escape && !is_modifier_keyval (keyval)) {
                escape_armed = false;
            }

            /* Escape: first dismiss any transient UI (open dialog, then the
               in-conversation search). With nothing transient open, a single
               Escape just focuses the entry; a second consecutive Escape
               drops the active reply/edit/attachment mode. */
            if (keyval == Gdk.Key.Escape) {
                var v = current_view ();
                bool dismissed = false;
                /* Focus inside a presented dialog: defer to the dialog's own
                   Escape. Adw pops a navigation subpage (About → What's New,
                   an app's detail page) or closes honoring can_close; custom
                   dialogs do the same through install_escape_close. Closing
                   the whole dialog from this capture-phase controller would
                   skip the step-back and collapse it instead. */
                for (var w = this.focus_widget; w != null; w = w.get_parent ()) {
                    if (w is Adw.Dialog) return false;
                }
                /* Focus can sit outside the dialog subtree (or nowhere at
                   all); close the presented modal anyway so Escape never
                   goes dead. close() still honours can_close, so dialogs
                   layering Escape (gallery: viewer → selection → close)
                   keep their ordering. */
                if (!dismissed && active_modal != null) {
                    active_modal.close ();
                    dismissed = true;
                }
                if (!dismissed && v != null && v.close_search_if_active ()) {
                    dismissed = true;
                }
                if (dismissed) {
                    escape_armed = false;
                } else if (v != null && v.has_active_compose_mode ()) {
                    /* With focus already in the entry the first Escape has
                       nothing else to do, so drop the reply/edit/attachment
                       right away; from anywhere else the first Escape only
                       focuses the entry and the second one cancels. */
                    if (escape_armed || v.compose_entry_has_focus ()) {
                        v.cancel_active_compose_mode ();
                        escape_armed = false;
                    } else {
                        escape_armed = true;
                    }
                } else {
                    escape_armed = false;
                }
                if (v != null) v.focus_entry ();
                return true;
            }

            /* Type-ahead: a printable key pressed while focus is not in a
               text field (or with nothing focused) is redirected to the
               message entry, so you can start typing without the mouse —
               e.g. click a message, type 'a', and 'a' lands in the entry. */
            if (is_typeahead_key (keyval, state) && !focus_in_text_or_overlay ()) {
                var v = current_view ();
                if (v != null) {
                    unichar uc = (unichar) Gdk.keyval_to_unicode (keyval);
                    if (uc != 0) {
                        v.type_into_entry (uc.to_string ());
                        return true;
                    }
                }
            }

            /* All other shortcuts require the platform primary modifier:
               Ctrl normally, Command on macOS. */
            if (!Platform.has_primary_modifier (state)) return false;

            uint lower_key = Gdk.keyval_to_lower (keyval);

            switch (lower_key) {
            case Gdk.Key.Page_Up:
            case Gdk.Key.KP_Page_Up:
                return focus_adjacent_chat (-1);
            case Gdk.Key.Page_Down:
            case Gdk.Key.KP_Page_Down:
                return focus_adjacent_chat (1);
            /* Ctrl+Tab / Ctrl+Shift+Tab are deliberately not handled here:
               GTK4 reserves them for moving the focus out of a widget that
               eats plain Tab (text views; the chat list has its own handler
               for this). Ctrl+Page_Up / Ctrl+Page_Down browse chat rows;
               Enter commits the focused chat (#57). */
            case Gdk.Key.a:
                if ((state & Gdk.ModifierType.SHIFT_MASK) == 0) return false;
                show_account_menu ();
                return true;
            case Gdk.Key.n:
                on_new_chat ();
                return true;
            case Gdk.Key.g:
                if ((state & Gdk.ModifierType.SHIFT_MASK) != 0) {
                    on_new_channel ();
                } else {
                    on_new_group ();
                }
                return true;
            case Gdk.Key.comma:
                show_settings_dialog ();
                return true;
            case Gdk.Key.plus:
            case Gdk.Key.equal:
            case Gdk.Key.KP_Add:
            case Gdk.Key.KP_Equal:
                adjust_font_size (1);
                return true;
            case Gdk.Key.minus:
            case Gdk.Key.KP_Subtract:
                adjust_font_size (-1);
                return true;
            case Gdk.Key.@0:
            case Gdk.Key.KP_0:
                settings.save_font_size (FONT_SIZE_SYSTEM);
                return true;
            case Gdk.Key.f:
                if ((state & Gdk.ModifierType.SHIFT_MASK) != 0) {
                    focus_contact_search ();
                } else {
                    toggle_message_search ();
                }
                return true;
            case Gdk.Key.k:
                show_quick_switch_dialog ();
                return true;
            case Gdk.Key.l:
                var v = current_view ();
                if (v == null) return false;
                v.focus_entry ();
                return true;
            case Gdk.Key.r:
                refresh_current_chat ();
                return true;
            case Gdk.Key.s:
                if ((state & Gdk.ModifierType.SHIFT_MASK) != 0) {
                    toggle_sidebar_width ();
                } else {
                    toggle_sidebar_visibility ();
                }
                return true;
            case Gdk.Key.w:
                handle_primary_w ();
                return true;
            case Gdk.Key.q:
                handle_primary_q ();
                return true;
            }
            return false;
        }

        private void adjust_font_size (int delta) {
            int next_size = SettingsManager.clamp_font_size (
                SettingsFonts.effective_size (settings) + delta);
            settings.save_font_size (next_size);
        }

        private bool on_chat_scroll (Gtk.EventControllerScroll scroll,
                                     double dx, double dy) {
            if (!Platform.has_primary_modifier (
                    scroll.get_current_event_state ())) {
                return false;
            }
            if (dy == 0) return false;
            adjust_font_size (dy < 0 ? 1 : -1);
            return true;
        }

        /* A printable character (excluding space) with no Ctrl/Alt/Super/Meta
           held. Shift and CapsLock are allowed (capitals, shifted symbols).
           Space is excluded so it still activates a keyboard-focused button or
           chat row; navigation/control keys (arrows, Enter, Tab, Backspace,
           F-keys…) map to 0 or a control char via keyval_to_unicode, so they
           are excluded too. */
        private static bool is_typeahead_key (uint keyval, Gdk.ModifierType state) {
            var mods = state & (Gdk.ModifierType.CONTROL_MASK
                              | Gdk.ModifierType.ALT_MASK
                              | Gdk.ModifierType.SUPER_MASK
                              | Gdk.ModifierType.META_MASK);
            if (mods != 0) return false;
            uint uc = Gdk.keyval_to_unicode (keyval);
            return uc > 0x20 && uc != 0x7f;
        }

        /* Whether the focused widget should keep the key rather than have it
           redirected to the compose entry: any text field, or anything inside
           an open dialog or popover. */
        private static bool is_modifier_keyval (uint keyval) {
            switch (keyval) {
            case Gdk.Key.Shift_L:
            case Gdk.Key.Shift_R:
            case Gdk.Key.Control_L:
            case Gdk.Key.Control_R:
            case Gdk.Key.Alt_L:
            case Gdk.Key.Alt_R:
            case Gdk.Key.Meta_L:
            case Gdk.Key.Meta_R:
            case Gdk.Key.Super_L:
            case Gdk.Key.Super_R:
            case Gdk.Key.Caps_Lock:
                return true;
            default:
                return false;
            }
        }

        private bool focus_in_text_or_overlay () {
            for (var w = this.focus_widget; w != null; w = w.get_parent ()) {
                if (w is Gtk.Editable || w is Gtk.TextView) return true;
                if (w is Gtk.Popover || w is Adw.Dialog) return true;
            }
            return false;
        }

        private void focus_contact_search () {
            /* The entry is hidden in compact mode and the sidebar itself
               may be hidden (or collapsed away on narrow widths); make
               both visible before grabbing focus. */
            if (settings.sidebar_mode != SidebarMode.FULL) {
                settings.save_sidebar_mode (SidebarMode.FULL);
                apply_sidebar_mode (true);
            } else if (!split_view.show_sidebar) {
                split_view.show_sidebar = true;
            }
            search_entry.grab_focus ();
        }

        private void toggle_message_search () {
            var v = current_view ();
            if (v != null) v.toggle_search ();
        }

        private void refresh_current_chat () {
            request_reload_chats ();
            if (current_chat_id > 0) {
                request_messages_reload ();
            }
        }

        private void show_account_menu () {
            if (active_modal != null) return;

            focus_current_account_on_menu_load = true;
            if (account_popover.get_visible ()) {
                focus_current_account_menu_row_if_requested ();
                return;
            }

            account_menu_button.popup ();
        }

        /* Ctrl+Page Up/Down browse the chat list without committing to a
           chat. This is especially important for screen-reader users: moving
           through unread rows must not load their conversations or mark their
           messages as seen. Enter (or a click) activates the focused row.
           Prefer the keyboard-focused row as the next starting point, so
           repeated presses continue through the list while the open chat
           stays unchanged. */
        private bool focus_adjacent_chat (int delta) {
            Gtk.ListBoxRow[] visible_rows = {};
            int focused_chat_id = focused_chat_row_id ();
            int current_index = -1;
            Gtk.ListBoxRow? row;

            int index = 0;
            while ((row = chat_listbox.get_row_at_index (index)) != null) {
                index++;
                if (!filter_chats (row)) continue;
                var chat_row = row.child as ChatRow;
                if (chat_row == null) continue;
                visible_rows += row;
                int visible_index = visible_rows.length - 1;
                if (chat_row.chat_id == focused_chat_id) {
                    current_index = visible_index;
                } else if (focused_chat_id == 0
                           && chat_row.chat_id == current_chat_id) {
                    current_index = visible_index;
                }
            }

            if (visible_rows.length == 0) return false;
            if (visible_rows.length == 1) {
                visible_rows[0].grab_focus ();
                return true;
            }

            int target_index;
            if (current_index < 0) {
                target_index = delta > 0 ? 0 : visible_rows.length - 1;
            } else {
                target_index = current_index + delta;
                if (target_index < 0) {
                    target_index = visible_rows.length - 1;
                } else if (target_index >= visible_rows.length) {
                    target_index = 0;
                }
            }

            visible_rows[target_index].grab_focus ();
            return true;
        }

        private void show_quick_switch_dialog () {
            if (!can_show_account_modal ()) return;
            if (chat_store.get_n_items () == 0) return;

            var dialog = new QuickSwitchDialog (chat_store);
            dialog.chat_selected.connect ((chat_id) => {
                select_chat_by_id (chat_id);
            });
            present_modal (dialog);
            dialog.focus_entry ();
        }

        public bool current_chat_is_group () {
            var entry = find_chat_entry (chat_store, current_chat_id);
            return entry != null && entry.kind == ChatKind.GROUP;
        }

        public bool select_chat_by_id (int chat_id) {
            int idx = 0;
            Gtk.ListBoxRow? row;
            while ((row = chat_listbox.get_row_at_index (idx)) != null) {
                var chat_row = row.child as ChatRow;
                if (chat_row != null && chat_row.chat_id == chat_id) {
                    open_chat_row (row);
                    return true;
                }
                idx++;
            }
            return false;
        }

        private string[] build_shortcut_entries () {
            return new string[] {
                _("New chat"),              "<Primary>n",
                _("New group"),             "<Primary>g",
                _("New channel"),           "<Primary><Shift>g",
                _("Open settings"),         "<Primary>comma",
                _("Increase font size"),     "<Primary>plus",
                _("Decrease font size"),     "<Primary>minus",
                _("Reset font size"),        "<Primary>0",
                _("Open chat info"),        "<Primary>i",
                _("Gallery"),               "<Primary>m",
                _("Search in conversation"),"<Primary>f",
                _("Search chats and messages"), "<Primary><Shift>f",
                _("Quick switch chat"),     "<Primary>k",
                _("Focus message entry"),   "<Primary>l",
                _("Message action (from Settings)"), "Return",
                _("Menu for focused message"), "<Shift>F10",
                _("Account menu"),          "<Primary><Shift>a",
                _("Focus next chat"),       "<Primary>Page_Down",
                _("Focus previous chat"),   "<Primary>Page_Up",
                _("Refresh messages"),      "<Primary>r",
                _("Toggle sidebar"),        "<Primary>s",
                _("Compact sidebar"),       "<Primary><Shift>s",
                _("Focus message entry"),   "Escape",
                _("Select or deselect focused message"), "space",
                _("Focus message selection actions"), "<Control>Tab",
                _("Cancel reply/edit/image/selection"), "Escape",
                _("Close window"),          "<Primary>w",
                _("Quit application"),      "<Primary>q",
            };
        }

        private static string shortcut_accelerator (string accelerator) {
            return accelerator.replace ("<Primary>",
                Platform.primary_accelerator_prefix ());
        }

        private static string shortcut_label_text (string accelerator) {
            uint key;
            Gdk.ModifierType mods;
            var resolved = shortcut_accelerator (accelerator);
            if (!Gtk.accelerator_parse (resolved, out key, out mods)) {
                return resolved;
            }
            return Gtk.accelerator_get_label (key, mods);
        }

        private void show_keyboard_shortcuts_dialog () {
            if (active_modal != null) return;

            Gtk.Box box;
            var dialog = make_modal (_("Shortcuts"), 400, out box);
            dialog.content_height = 380;

            var scroller = new Gtk.ScrolledWindow ();
            scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroller.vscrollbar_policy = Gtk.PolicyType.AUTOMATIC;
            scroller.vexpand = true;
            scroller.hexpand = true;

            var list = new Gtk.ListBox ();
            list.selection_mode = Gtk.SelectionMode.NONE;
            list.add_css_class ("boxed-list");
            list.margin_start = list.margin_end = list.margin_top = list.margin_bottom = 12;

            var shortcuts = build_shortcut_entries ();
            for (int i = 0; i + 1 < shortcuts.length; i += 2) {
                var row = new Adw.ActionRow ();
                row.title = shortcuts[i];
                var lbl = new Gtk.Label (shortcut_label_text (shortcuts[i + 1]));
                lbl.valign = Gtk.Align.CENTER;
                lbl.add_css_class ("dim-label");
                row.add_suffix (lbl);
                list.append (row);
            }

            var wheel_row = new Adw.ActionRow ();
            wheel_row.title = _("Change font size");
            var wheel_lbl = new Gtk.Label (
                Platform.primary_shortcut_text (_("Mouse Wheel")));
            wheel_lbl.valign = Gtk.Align.CENTER;
            wheel_lbl.add_css_class ("dim-label");
            wheel_row.add_suffix (wheel_lbl);
            list.append (wheel_row);

            /* The emoji picker opens on a typed "::" rather than a key
               accelerator, so it gets a plain-text suffix. */
            var emoji_row = new Adw.ActionRow ();
            emoji_row.title = _("Emoji picker");
            var emoji_lbl = new Gtk.Label ("::");
            emoji_lbl.valign = Gtk.Align.CENTER;
            emoji_lbl.add_css_class ("dim-label");
            emoji_row.add_suffix (emoji_lbl);
            list.append (emoji_row);

            scroller.child = list;
            box.append (scroller);
            dialog.child = box;
            present_modal (dialog);
        }

        /* Toast with a single action button, e.g. "Chat archived" + Mute. */
        public Adw.Toast show_action_toast (string message,
                                            string button_label) {
            var toast = new Adw.Toast (message);
            toast.timeout = 6;
            toast.button_label = button_label;
            var modal_toasts = active_modal != null
                ? active_modal.child as Adw.ToastOverlay : null;
            (modal_toasts ?? toast_overlay).add_toast (toast);
            return toast;
        }

        public void show_toast (string message, Gtk.Window? parent = null) {
            var toast = new Adw.Toast (message);
            toast.timeout = 4;
            /* The main overlay is invisible under a modal dialog; route
               into the dialog's own overlay when it has one (dialogs
               wanting local toasts make an Adw.ToastOverlay their child,
               like GalleryDialog). */
            var dialog = get_visible_dialog ();
            var modal_toasts = dialog != null
                ? dialog.child as Adw.ToastOverlay : null;
            var parent_toasts = parent != null ? parent.child as Adw.ToastOverlay : null;
            (parent_toasts ?? modal_toasts ?? toast_overlay).add_toast (toast);
        }

        private Gtk.Box build_status_pill (Gtk.Button action, string css_class,
                out Gtk.Button dismiss) {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            box.add_css_class ("linked");
            box.halign = Gtk.Align.CENTER;
            action.bind_property ("visible", box, "visible", BindingFlags.SYNC_CREATE);
            box.append (action);
            dismiss = new Gtk.Button.from_icon_name ("window-close-symbolic");
            dismiss.add_css_class ("pill");
            dismiss.add_css_class (css_class);
            dismiss.tooltip_text = _("Dismiss");
            dismiss.clicked.connect (() => { action.visible = false; });
            box.append (dismiss);
            return box;
        }

        private Gtk.Revealer build_connection_banner () {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            box.add_css_class ("connection-banner");

            var icon = new Gtk.Image.from_icon_name ("network-offline-symbolic");
            icon.pixel_size = 14;
            box.append (icon);

            connection_banner_label = new Gtk.Label (_("Not connected"));
            connection_banner_label.add_css_class ("connection-banner-label");
            box.append (connection_banner_label);

            var dismiss = flat_icon_button ("window-close-symbolic", _("Dismiss"));
            dismiss.add_css_class ("circular");
            dismiss.clicked.connect (() => {
                connection_banner_dismissed = true;
                connection_banner.reveal_child = false;
            });
            box.append (dismiss);

            connection_banner = new Gtk.Revealer ();
            connection_banner.child = box;
            connection_banner.reveal_child = false;
            connection_banner.transition_type = Gtk.RevealerTransitionType.SLIDE_DOWN;
            connection_banner.transition_duration = 200;
            connection_banner.halign = Gtk.Align.CENTER;
            connection_banner.valign = Gtk.Align.START;
            return connection_banner;
        }

        public void set_connection_status (bool connected, string? reason = null) {
            if (connection_banner == null) return;
            if (connected) {
                connection_banner_dismissed = false;
                connection_banner.reveal_child = false;
            } else {
                connection_banner_label.label = reason ?? _("Not connected");
                connection_banner.reveal_child = !connection_banner_dismissed;
            }
        }

    }
}
