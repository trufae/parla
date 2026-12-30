namespace Dc {

    /* Vala 0.56 emits gchar ** for string arrays while GTK declares this
       parameter as const char * const *. Give the C backend the exact type
       so newer compilers do not reject the otherwise-safe conversion. */
    [CCode (cname = "gtk_application_set_accels_for_action",
            cheader_filename = "gtk/gtk.h")]
    private extern void set_action_accels (
        Gtk.Application application,
        string detailed_action_name,
        [CCode (array_length = false, array_null_terminated = true,
                type = "const char * const *")]
        string[] accels
    );

    /* Keep these bindings instead of Gtk.StyleContext's deprecated Vala
       wrapper: the C API itself remains current, and naming the header stops
       valac from emitting DLL-incompatible declarations on Windows. */
    [CCode (cname = "gtk_style_context_add_provider_for_display",
            cheader_filename = "gtk/gtk.h")]
    private extern void add_provider_for_display (
        Gdk.Display display,
        Gtk.StyleProvider provider,
        uint priority
    );

    [CCode (cname = "gtk_style_context_remove_provider_for_display",
            cheader_filename = "gtk/gtk.h")]
    private extern void remove_provider_for_display (
        Gdk.Display display,
        Gtk.StyleProvider provider
    );

    // Keep recovery independent of the active window and selected profile.
    internal class NetworkHints : Object {
        private CoreSession core;
        private ulong monitor_handler;
        private uint timer;
        private bool sending;
        private bool pending;
        private bool closed;
#if !MACOS && !WINDOWS && !ANDROID
        private DBusConnection? bus;
        private uint sleep_subscription;
#endif

        public NetworkHints (CoreSession core) {
            this.core = core;
        }

        public async void start () {
            monitor_handler = NetworkMonitor.get_default ().network_changed.connect (network_changed);
#if !MACOS && !WINDOWS && !ANDROID
            try {
                var system = yield Bus.get (BusType.SYSTEM);
                if (closed) return;
                bus = system;
                sleep_subscription = system.signal_subscribe ("org.freedesktop.login1",
                    "org.freedesktop.login1.Manager", "PrepareForSleep",
                    "/org/freedesktop/login1", null, DBusSignalFlags.NONE,
                    (connection, sender, path, iface, name, args) => {
                        if (args.is_of_type (new VariantType ("(b)")))
                            network_changed (!args.get_child_value (0).get_boolean ());
                    });
            } catch (Error e) {
                // No system bus in some sandboxes. GIO still monitors route changes.
            }
#endif
        }

        private void network_changed (bool available) {
            if (closed) return;
            pending = available;
            if (available && !sending && timer == 0) {
                timer = Timeout.add (250, () => {
                    timer = 0;
                    if (pending) notify_core.begin ();
                    return Source.REMOVE;
                });
            }
        }

        private async void notify_core () {
            pending = false;
            var client = core.rpc;
            if (!client.is_connected || core.is_offline || core.changing_io) return;
            sending = true;
            try {
                yield client.maybe_network ();
            } catch (Error e) {
                // A restart can interrupt this hint. Core also retries on its own.
            } finally {
                sending = false;
                if (pending) network_changed (true);
            }
        }

        public void close () {
            closed = true;
            NetworkMonitor.get_default ().disconnect (monitor_handler);
            if (timer != 0) Source.remove (timer);
#if !MACOS && !WINDOWS && !ANDROID
            if (sleep_subscription != 0) bus.signal_unsubscribe (sleep_subscription);
#endif
        }
    }

    public class Application : Adw.Application {

        public CoreSession core { get; private set; }
        public RpcClient rpc { get { return core.rpc; } }
        public bool restart_requested { get; private set; default = false; }

        public void request_restart () {
            if (get_or_create_window ().backup_busy) return;
            restart_requested = true;
            get_or_create_window ().quit_application ();
        }

        /* Set once by --background: the process is a long-lived service
           whose window is optional. It keeps running with no window and
           closing the window only hides it (quit still exits for real). */
        public bool background_mode { get; private set; default = false; }

        private NetworkHints network_hints;
        private Gtk.CssProvider? accent_provider = null;
        private Gtk.CssProvider? link_provider = null;
        private string current_accent_hex = "";
        private bool accent_applied = false;
        private Gtk.CssProvider? background_provider = null;
        private bool background_applied = false;
        private BackgroundMode current_background_mode = BackgroundMode.SYSTEM;
        private string current_background_hex = "";
        private Gtk.CssProvider? font_provider = null;
        private bool font_applied = false;
        private string current_font_css = "";
        private bool theme_override_applied = false;
        private ThemeOverride current_theme_override = ThemeOverride.SYSTEM;

        public Application () {
            Object (
                application_id: "io.github.trufae.Parla",
                /* HANDLES_COMMAND_LINE (not plain HANDLES_OPEN) so that CLI
                   invocations see invite URIs verbatim: GFile rewrites
                   "openpgp4fpr:FPR#..." into "openpgp4fpr:///FPR#..." which
                   Delta Chat's check_qr rejects. HANDLES_OPEN is still set
                   for native file-open events and D-Bus activation, where
                   open () repairs the known URI round-trip damage. */
                flags: ApplicationFlags.HANDLES_COMMAND_LINE
                    | ApplicationFlags.HANDLES_OPEN
#if ANDROID
                    | ApplicationFlags.NON_UNIQUE
#endif
            );
        }

        construct {
            core = new CoreSession ();
            add_main_option (
                "background", 'b', OptionFlags.NONE, OptionArg.NONE,
                _("Start in the background without opening a window"), null);
            add_main_option (
                "show", 's', OptionFlags.NONE, OptionArg.NONE,
                _("Show the main window"), null);
#if WINDOWS
            add_main_option (
                "register-webxdc", 0, OptionFlags.NONE, OptionArg.NONE,
                _("Add Parla to Open with for Webxdc files"), null);
            add_main_option (
                "unregister-webxdc", 0, OptionFlags.NONE, OptionArg.NONE,
                _("Remove Parla from Open with for Webxdc files"), null);
#endif

            /* GApplication builds its option context internally. Adding an
               empty option group with our translation domain propagates the
               domain to the context, translating our option descriptions in
               --help output. */
            var group = new GLib.OptionGroup ("", "", "");
            group.set_translation_domain (Parla.GETTEXT_PACKAGE);
            add_option_group (group);
        }

#if WINDOWS
        protected override int handle_local_options (VariantDict options) {
            bool install = options.contains ("register-webxdc");
            bool remove = options.contains ("unregister-webxdc");
            if (!install && !remove) return base.handle_local_options (options);
            if (install && remove) {
                printerr ("%s\n", _("Choose one Webxdc registration option"));
                return 1;
            }
            try {
                return Platform.set_webxdc_association (install) ? 0 : 1;
            } catch (Error e) {
                printerr ("%s\n", e.message);
                return 1;
            }
        }
#endif

        public void apply_theme_override (ThemeOverride theme) {
            if (theme_override_applied && current_theme_override == theme) {
                return;
            }
            var style = Adw.StyleManager.get_default ();
            switch (theme) {
            case ThemeOverride.LIGHT:
                style.color_scheme = Adw.ColorScheme.FORCE_LIGHT;
                break;
            case ThemeOverride.DARK:
                style.color_scheme = Adw.ColorScheme.FORCE_DARK;
                break;
            case ThemeOverride.SYSTEM:
            default:
                style.color_scheme = Adw.ColorScheme.DEFAULT;
                break;
            }
            current_theme_override = theme;
            theme_override_applied = true;
        }

        public void reset_rpc_client () {
            core.reset_rpc ();
        }

        public void apply_accent_color (string hex) {
            string clean_hex = hex.strip ();
            if (accent_applied && current_accent_hex == clean_hex) return;

            /* Inline mention chips are Pango markup and cannot reference CSS
               colours, so they get the accent pushed to them. */
            Mentions.set_accent (clean_hex);

            var display = Gdk.Display.get_default ();
            if (display == null) return;

            if (accent_provider != null) {
                remove_provider_for_display (display, accent_provider);
                accent_provider = null;
            }
            current_accent_hex = clean_hex;
            accent_applied = true;
            if (clean_hex.length == 0) {
                apply_link_colors ();
                return;
            }

            var rgba = Gdk.RGBA ();
            if (!rgba.parse (clean_hex)) return;

            /* Pick a readable foreground based on luminance */
            double y = 0.299 * rgba.red + 0.587 * rgba.green + 0.114 * rgba.blue;
            string fg = y > 0.6 ? "rgb(0,0,0)" : "rgb(255,255,255)";

            string css =
                "@define-color accent_bg_color " + clean_hex + ";\n" +
                "@define-color accent_color " + clean_hex + ";\n" +
                "@define-color accent_fg_color " + fg + ";\n" +
                /* Legacy GTK names — used by plain (non-libadwaita) widgets
                   such as selections and some controls that would otherwise
                   keep the default blue. */
                "@define-color theme_selected_bg_color " + clean_hex + ";\n" +
                "@define-color theme_selected_fg_color " + fg + ";\n";

            accent_provider = new Gtk.CssProvider ();
            accent_provider.load_from_string (css);
            add_provider_for_display (
                display,
                accent_provider,
                Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1
            );
            apply_link_colors ();
        }

        /* Links inside message bubbles are coloured by CSS ("label link"),
           not by a hardcoded Pango foreground, so the colour can follow the
           bubble it sits on. Outgoing bubbles are tinted with the accent
           (50% over the view background); a fixed blue — or the accent
           itself, which is what libadwaita uses for links — is unreadable
           there when the accent is bluish or dark. Pick a light or dark
           link colour from the luminance of the effective bubble colour. */
        private static double rgba_luma (Gdk.RGBA c) {
            return 0.299 * c.red + 0.587 * c.green + 0.114 * c.blue;
        }

        public void apply_link_colors () {
            var display = Gdk.Display.get_default ();
            if (display == null) return;
            var style = Adw.StyleManager.get_default ();
            bool dark = style.dark;

            var accent = Gdk.RGBA ();
            if (current_accent_hex.length == 0
                || !accent.parse (current_accent_hex)) {
                /* No override: assume the stock libadwaita blue (the
                   accent-colour API needs libadwaita >= 1.6). */
                accent.parse ("#3584e4");
            }
            /* Approximate view backgrounds of the default stylesheet. */
            double bg = dark ? 0.118 : 1.0;
            var out_bubble = Gdk.RGBA ();
            out_bubble.red = (float) (0.5 * accent.red + 0.5 * bg);
            out_bubble.green = (float) (0.5 * accent.green + 0.5 * bg);
            out_bubble.blue = (float) (0.5 * accent.blue + 0.5 * bg);
            out_bubble.alpha = 1.0f;

            /* Light-on-dark / dark-on-light blues that keep >= 4.5:1 against
               the respective bubble.  Incoming bubbles are essentially the
               view background, so the stock GNOME link blues do. */
            string incoming = dark ? "#78aeed" : "#1c71d8";
            string outgoing = rgba_luma (out_bubble) > 0.5 ? "#0b3f7e" : "#b8d4ff";

            if (link_provider != null) {
                remove_provider_for_display (display, link_provider);
                link_provider = null;
            }
            string css =
                "@define-color parla_link_in_color " + incoming + ";\n" +
                "@define-color parla_link_out_color " + outgoing + ";\n" +
                ".message-bubble label link,\n" +
                ".message-workspace label link,\n" +
                ".message-irc label link { color: @parla_link_in_color; }\n" +
                ".message-bubble.outgoing label link {"
                + " color: @parla_link_out_color; }\n";
            link_provider = new Gtk.CssProvider ();
            link_provider.load_from_string (css);
            add_provider_for_display (
                display,
                link_provider,
                Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1
            );
        }

        /* Recolor the main window background. The rule is scoped to the
           ".parla-custom-bg" class (added to the window) so dialogs and
           popovers keep the theme background. The color shows through the
           window's transparent surfaces — the conversation backdrop (behind
           the message cards and around them) and the welcome status page.
           Opaque chrome (the header bars and the navigation sidebar) keeps
           its own theme shade and is unaffected. */
        public void apply_background (BackgroundMode mode, string hex) {
            string clean_hex = hex.strip ();
            if (background_applied && current_background_mode == mode &&
                    current_background_hex == clean_hex) {
                return;
            }
            var display = Gdk.Display.get_default ();
            if (display == null) return;

            if (background_provider != null) {
                remove_provider_for_display (display, background_provider);
                background_provider = null;
            }
            current_background_mode = mode;
            current_background_hex = clean_hex;
            background_applied = true;
            if (mode == BackgroundMode.SYSTEM) return;

            /* Fall back to the same default the picker shows when no color
               has been chosen yet, so the window matches the button. */
            string color = clean_hex.length > 0 ? clean_hex : "#3584e4";
            var rgba = Gdk.RGBA ();
            if (!rgba.parse (color)) return;

            string rule;
            if (mode == BackgroundMode.GRADIENT) {
                /* Fade from the chosen color at the top into the theme's
                   default window background, so the bottom always matches
                   the system color. */
                rule = "background-image: linear-gradient(to bottom, "
                    + color + ", @window_bg_color);";
            } else {
                rule = "background-color: " + color + ";"
                    + " background-image: none;";
            }

            /* The conversation list paints an opaque view background that
               would otherwise hide the custom color in every open chat.
               Make it transparent here — scoped to ".conversation-view" so
               the sidebar, settings lists and dialogs keep their theme
               background — so the chosen color shows behind the messages.
               These rules live in this provider (not the static sheet) so
               they vanish together with the override in System mode. */
            string css = "window.parla-custom-bg { " + rule + " }\n"
                + "window.parla-custom-bg .conversation-view scrolledwindow,\n"
                + "window.parla-custom-bg .conversation-view listview {"
                + " background-color: transparent; background-image: none; }\n";

            background_provider = new Gtk.CssProvider ();
            background_provider.load_from_string (css);
            add_provider_for_display (
                display,
                background_provider,
                Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1
            );
        }

        public void apply_font (string family, FontAttribute attr, int size) {
            string clean_family = family.strip ();
            int clean_size = SettingsManager.clamp_font_size (size);
            bool use_default = clean_family.length == 0 &&
                attr == FontAttribute.REGULAR &&
                clean_size == FONT_SIZE_SYSTEM;

            string css = "";
            if (!use_default) {
                var builder = new StringBuilder (".conversation-view {");
                if (clean_family.length > 0) {
                    builder.append (" font-family: \"%s\";".printf (
                        css_string (clean_family)));
                }
                builder.append (" font-style: %s; font-weight: %s;".printf (
                    attr.css_style (), attr.css_weight ()));
                if (clean_size > FONT_SIZE_SYSTEM) {
                    builder.append (" font-size: %dpt;".printf (clean_size));
                }
                builder.append (" }\n");
                css = builder.str;
            }

            /* Display providers invalidate styles globally. Keep the existing
               provider when possible and do nothing for an identical rule. */
            if (font_applied && current_font_css == css) return;
            var display = Gdk.Display.get_default ();
            if (display == null) return;

            if (use_default) {
                if (font_provider != null) {
                    remove_provider_for_display (display, font_provider);
                    font_provider = null;
                }
            } else if (font_provider == null) {
                font_provider = new Gtk.CssProvider ();
                font_provider.load_from_string (css);
                add_provider_for_display (
                    display,
                    font_provider,
                    Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1
                );
            } else {
                font_provider.load_from_string (css);
            }
            current_font_css = css;
            font_applied = true;
        }

        private static string css_string (string value) {
            return value.replace ("\\", "\\\\").replace ("\"", "\\\"");
        }

        protected override void activate () {
            get_or_create_window ().restore_from_tray ();
        }

        private Dc.Window get_or_create_window () {
            foreach (var win in get_windows ()) {
                if (win is Dc.Window) return (Dc.Window) win;
            }
            return new Dc.Window (this);
        }

        /* The app is single-instance and registered as the handler for
           "openpgp4fpr:" links (see the .desktop file). When the OS — or a
           second `parla <uri>` invocation — hands us a URI, it arrives here on
           the primary instance. We pass the raw argument straight through so
           the SecureJoin code receives the exact link the user clicked. */
        protected override int command_line (ApplicationCommandLine cmd) {
            string? invite_uri = null;
            File[] files = {};
            string[] args = cmd.get_arguments ();
            for (int i = 1; i < args.length; i++) {
                unowned string arg = args[i];
                if (invite_uri == null && is_delta_invite_uri (arg)) {
                    invite_uri = arg;
                } else {
                    var file = cmd.create_file_for_arg (arg);
                    string? name = file.get_basename ();
                    if (AttachmentTypes.is_vcard (name) || AttachmentTypes.is_webxdc (name))
                        files += file;
                }
            }

            var options = cmd.get_options_dict ();

            /* --background brings up the whole service stack without a
               window. It only means something for the invocation that
               becomes the primary instance: a remote `parla --background`
               finds the services already running and has nothing to do
               (in particular it must not hide an already-open window). */
            if (options.contains ("background")
                && !options.contains ("show")
                && invite_uri == null
                && files.length == 0
                && Platform.supports_background_mode ()) {
                if (!cmd.get_is_remote ()) enter_background_mode ();
                return 0;
            }

            /* Default launch and --show both present the window; when the
               primary instance is already running this call arrived over
               D-Bus and wakes its window. */
            var window = get_or_create_window ();
            window.restore_from_tray ();
            if (invite_uri != null) window.handle_invite_uri (invite_uri);
            open_files (window, files);
            return 0;
        }

        /* Build the window — and with it everything a normal startup
           brings up (RPC server, event stream, notifications) — without
           presenting it. The explicit hold keeps the process alive even
           though no window has ever been mapped; only an explicit quit
           (tray menu, Ctrl+Q, SIGTERM) ends it. */
        private void enter_background_mode () {
            if (background_mode) return;
            background_mode = true;
            hold ();
            get_or_create_window ();
        }

        /* D-Bus activation (DBusActivatable=true) delivers clicked links
           through org.freedesktop.Application.Open instead of the command
           line, and GLib hands them over as GFiles whose round-trip mangles
           scheme-only URIs ("openpgp4fpr:FPR#..." becomes
           "openpgp4fpr:///FPR%23..."). Undo that known damage before the
           SecureJoin code sees the link; CLI invocations still arrive
           verbatim via command_line. */
        protected override void open (File[] files, string hint) {
            var window = get_or_create_window ();
            window.restore_from_tray ();
            open_files (window, files);
        }

        private void open_files (Dc.Window window, File[] files) {
            File[] webxdc_files = {};
            bool handled_invite = false;
            foreach (var file in files) {
                if (file.has_uri_scheme ("content")) {
                    webxdc_files += file;
                    continue;
                }
                string? name = file.get_basename ();
                if (AttachmentTypes.is_vcard (name)) {
                    window.handle_vcard_file (file);
                    continue;
                }
                if (!handled_invite) {
                    string uri = repair_dbus_open_uri (file.get_uri ());
                    if (is_delta_invite_uri (uri)) {
                        window.handle_invite_uri (uri);
                        handled_invite = true;
                        continue;
                    }
                }
                if (AttachmentTypes.is_webxdc (name)) webxdc_files += file;
            }
            if (webxdc_files.length > 0) window.handle_webxdc_files.begin (webxdc_files);
        }

        private static string repair_dbus_open_uri (string uri) {
            if (!uri.has_prefix ("openpgp4fpr:")) return uri;
            string rest = uri.substring ("openpgp4fpr:".length);
            while (rest.has_prefix ("/")) rest = rest.substring (1);
            return "openpgp4fpr:" + rest.replace ("%23", "#");
        }

        protected override void shutdown () {
            network_hints.close ();
            base.shutdown ();
        }

        protected override void startup () {
            base.startup ();
            network_hints = new NetworkHints (core);
            network_hints.start.begin ();
            Platform.fix_macos_window_drag ();
            configure_sailfish_display ();
            load_css ();
            /* Apply the saved accent override before any window/widget is
               built, so named colors resolve to it from the first style
               computation. Applying it later (in Window.construct, after
               build_ui) leaves already-styled widgets blue until a re-apply. */
            var settings = core.settings;
            apply_theme_override (settings.theme_override);
            apply_accent_color (settings.accent_color);
            /* Bubble tint depends on light/dark, so link colours must
               follow the resolved scheme (system changes included). */
            Adw.StyleManager.get_default ().notify["dark"].connect (() => {
                apply_link_colors ();
            });
            apply_background (settings.background_mode, settings.background_color);
            apply_font (
                settings.font_family,
                settings.font_attribute,
                settings.font_size);
            register_icons ();
            Gtk.Window.set_default_icon_name ("io.github.trufae.Parla");

            /* Clicking an unread notification activates this action with the
               account and, when there is a single fresh message, the chat it
               belongs to. */
            var open_chat = new SimpleAction (
                "open-chat", new VariantType ("(ii)"));
            open_chat.activate.connect ((param) => {
                if (param == null) return;
                int acct_id = 0, chat_id = 0;
                param.get ("(ii)", out acct_id, out chat_id);
                var window = get_or_create_window ();
                window.restore_from_tray ();
                window.open_chat_from_notification.begin (acct_id, chat_id);
            });
            add_action (open_chat);
            foreach (string name in new string[] { "show-call", "answer-call", "decline-call" }) {
                var call_action = new SimpleAction (name, new VariantType ("(ii)"));
                call_action.activate.connect ((param) => {
                    if (param == null) return;
                    int account = 0, id = 0;
                    param.get ("(ii)", out account, out id);
                    foreach (var window in get_windows ()) {
                        if (window is Dc.Window) {
                            ((Dc.Window) window).activate_call_notification (account, id, name);
                            break;
                        }
                    }
                });
                add_action (call_action);
            }

            var primary = Platform.primary_accelerator_prefix ();
            set_action_accels (this, "win.new-chat", { primary + "n" });
            set_action_accels (this, "win.chat-info", { primary + "i" });
            set_action_accels (this, "win.gallery", { primary + "m" });
            set_action_accels (this, "win.refresh", { primary + "r" });
            set_action_accels (this, "win.settings", { primary + "comma" });
            set_action_accels (this, "win.quit", { primary + "q" });
            set_action_accels (this, "win.font-increase",
                { primary + "plus", primary + "equal", primary + "KP_Add" });
            set_action_accels (this, "win.font-decrease",
                { primary + "minus", primary + "KP_Subtract" });
            set_action_accels (this, "win.font-reset",
                { primary + "0", primary + "KP_0" });
        }

        private void configure_sailfish_display () {
            if (!Platform.is_sailfish ()) return;

            /* Lipstick exposes the panel as a scale-1 Wayland output and
               GTK's Wayland backend does not use GDK_SCALE. Raise the font
               DPI instead, which also grows controls to their text. 192 is
               a usable 2x default for current phone panels; keep an escape
               hatch for unusual devices and clamp accidental values. */
            int dpi = 192;
            string? requested = Environment.get_variable ("PARLA_GTK_DPI");
            if (requested != null) {
                int parsed = 0;
                if (int.try_parse (requested, out parsed)) {
                    dpi = parsed.clamp (96, 384);
                }
            }
            var gtk_settings = Gtk.Settings.get_default ();
            if (gtk_settings != null) {
                gtk_settings.set ("gtk-xft-dpi", dpi * Pango.SCALE);
            }
        }

        private void register_icons () {
            var theme = Gtk.IconTheme.get_for_display (Gdk.Display.get_default ());
            /* App-bundled icons (e.g. "parla-welcome") are embedded in the
               binary as a GResource so they resolve regardless of install
               prefix, XDG_DATA_DIRS, or a stale hicolor icon cache. */
            theme.add_resource_path ("/io/github/trufae/Parla/icons");
            /* Support running uninstalled: add the project data/icons dir */
            string? exe_path = Platform.get_executable_path ();
            if (exe_path != null) {
                var exe_dir = File.new_for_path (exe_path).get_parent ();
                /* exe in builddir/ → icons in ../data/icons */
                var project_icons = exe_dir.get_parent ().get_child ("data").get_child ("icons");
                if (project_icons.query_exists ()) {
                    theme.add_search_path (project_icons.get_path ());
                }
            }
            /* Desktops whose icon theme lacks the Adwaita symbolics
               (issue #61): inherit them from the installed Adwaita. */
            IconFallback.install (theme);
        }

        private void load_css () {
            var provider = new Gtk.CssProvider ();
            provider.load_from_string (CSS);
            add_provider_for_display (
                Gdk.Display.get_default (),
                provider,
                Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
            );
            if (Platform.is_macos ()) {
                /* Apple Color Emoji inks ~26% past its advance width, so
                   the enlarged glyph paints beyond the label Pango sized
                   and spills over the bubble padding.  Right padding
                   matching the overshoot re-fits it; the overlap between
                   adjacent emoji is handled by spread_adjacent_emoji. */
                var mac = new Gtk.CssProvider ();
                mac.load_from_string (
                    ".message-big-emoji, .message-medium-emoji"
                    + " { padding-right: 0.26em; }");
                add_provider_for_display (
                    Gdk.Display.get_default (),
                    mac,
                    Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
                );
            }
        }

        private const string CSS = """
            .menu-item {
                font-weight: normal;
            }
            .message-bubble {
                padding: 8px 12px;
                border-radius: 16px;
                min-width: 60px;
            }
            .message-bubble.incoming {
                background-color: alpha(@view_fg_color, 0.08);
                border-bottom-left-radius: 4px;
            }
            .message-bubble.outgoing {
                background-color: alpha(@accent_bg_color, 0.5);
                border-bottom-right-radius: 4px;
            }
            .message-bubble.action {
                background-color: alpha(@accent_bg_color, 0.12);
            }
            .message-action {
                font-style: italic;
            }
            /* Outline replies and mentions without changing bubble size. */
            .message-bubble.incoming.mentions-me {
                background-color: alpha(@accent_bg_color, 0.22);
                box-shadow: inset 0 0 0 2px @accent_bg_color;
            }
            .message-irc.mentions-me,
            .message-workspace.mentions-me {
                background-color: alpha(@accent_bg_color, 0.16);
                box-shadow: inset 2px 0 0 0 @accent_bg_color;
                border-radius: 4px;
            }
            .message-avatar {
                margin-bottom: 1px;
            }
            button.profile-avatar-button {
                min-width: 0;
                min-height: 0;
                padding: 0;
            }
            .presence-avatar-ring {
                padding: 2px;
                border-radius: 9999px;
                border: 2px solid #2ec27e;
                background-color: alpha(#2ec27e, 0.16);
                box-shadow:
                    0 0 0 2px alpha(#2ec27e, 0.14),
                    0 0 10px alpha(#2ec27e, 0.48);
            }
            .presence-avatar-ring-small {
                padding: 1px;
                border-width: 1px;
                box-shadow:
                    0 0 0 1px alpha(#2ec27e, 0.18),
                    0 0 8px alpha(#2ec27e, 0.52);
            }
            .list-presence-avatar-ring {
                margin-left: -4px;
            }
            .message-sender {
                font-weight: bold;
                font-size: small;
                color: @view_fg_color;
            }
            .message-time {
                font-size: x-small;
                opacity: 0.55;
                margin-top: 2px;
            }
            .message-forwarded {
                font-size: small;
                font-style: italic;
                opacity: 0.7;
            }
            .message-edited {
                font-size: x-small;
                font-style: italic;
                opacity: 0.55;
                margin-top: 2px;
            }
            .message-big-emoji {
                font-size: 500%;
            }
            .message-medium-emoji {
                font-size: 300%;
            }
            .message-irc {
                padding: 1px 0;
            }
            .message-irc .message-sender {
                font-weight: bold;
                font-size: inherit;
            }
            .message-irc .message-sender-other {
                color: @accent_color;
            }
            .message-irc .message-sender-self {
                color: @view_fg_color;
            }
            .message-irc .irc-time {
                font-size: x-small;
                opacity: 0.55;
                margin-top: 0;
                min-width: 40px;
            }
            .message-image-irc {
                border-radius: 8px;
                margin-top: 2px;
                margin-bottom: 2px;
            }
            .message-workspace {
                padding: 3px 6px;
                border-radius: 6px;
            }
            .message-workspace:hover {
                background-color: alpha(@view_fg_color, 0.06);
            }
            .message-workspace .message-sender {
                font-size: inherit;
            }
            .message-workspace .message-time {
                margin-top: 0;
            }
            /* Quick actions floated over a hovered Workspace row. Kept
               compact so the bar fits even a grouped one-line row. */
            .message-actions-bar {
                padding: 0 1px;
                border-radius: 8px;
                background-color: @view_bg_color;
                box-shadow: 0 1px 4px alpha(black, 0.3);
            }
            .message-actions-bar > button {
                min-width: 20px;
                min-height: 20px;
                padding: 2px 5px;
            }
            .message-attachment { padding: 4px 0; }
            .poll-card {
                min-width: 220px;
                padding: 4px 2px 0;
            }
            .message-irc .poll-card, .message-workspace .poll-card {
                background: alpha(@view_fg_color, 0.045);
                border: 1px solid alpha(@view_fg_color, 0.12);
                border-radius: 14px;
                padding: 12px;
            }
            .poll-question {
                font-size: 1.12em;
                font-weight: bold;
            }
            .poll-card .dim-label {
                opacity: 0.8;
                font-size: 0.9em;
            }
            .poll-card .poll-option {
                min-height: 34px;
                padding: 3px 10px;
                border-radius: 10px;
                background-color: alpha(@view_bg_color, 0.58);
                box-shadow: inset 0 0 0 1px alpha(@view_fg_color, 0.10);
            }
            .poll-card .poll-option:hover { background-color: alpha(@view_bg_color, 0.86); }
            .poll-card .poll-option:checked {
                background-color: alpha(@view_bg_color, 0.9);
                box-shadow: inset 0 0 0 2px @accent_bg_color;
            }
            .poll-card .poll-score {
                font-size: 0.92em;
                font-weight: bold;
                font-feature-settings: "tnum";
            }
            .poll-card progressbar trough, .poll-card progressbar progress {
                min-height: 6px;
                border-radius: 4px;
            }
            .poll-card progressbar trough { background-color: alpha(currentColor, 0.1); }
            .poll-card progressbar.unselected progress { background-color: alpha(@view_fg_color, 0.52); }
            .poll-card progressbar.correct progress { background: @success_bg_color; }
            .poll-card progressbar.incorrect progress { background: @error_bg_color; }
            .poll-explanation {
                padding: 8px 10px;
                border-radius: 8px;
                background-color: alpha(@view_bg_color, 0.55);
            }
            .webxdc-card {
                background: alpha(@accent_bg_color, 0.12);
                border: 1px solid alpha(@accent_bg_color, 0.4);
                border-radius: 12px;
                padding: 10px 14px;
            }
            .webxdc-card:hover {
                background: alpha(@accent_bg_color, 0.22);
            }
            .webxdc-card-icon {
                border-radius: 10px;
                color: @accent_bg_color;
            }
            .webxdc-card-title { font-weight: bold; font-size: 1.05em; }
            .webxdc-card-subtitle { font-size: 0.85em; opacity: 0.75; }
            .message-transcription {
                /* Relative so it tracks the conversation font-size setting;
                   absolute keywords like "small" ignore the inherited size. */
                font-size: 85%;
                opacity: 0.85;
            }
            .message-transcribe-button {
                min-width: 20px;
                min-height: 20px;
                padding: 2px 6px;
                font-weight: bold;
            }
            .message-full-text-button {
                font-size: small;
                padding: 2px 0;
            }
            .message-full-text-status {
                font-size: small;
                opacity: 0.65;
            }
            .markdown-table {
                margin-top: 4px;
                margin-bottom: 4px;
                border-radius: 6px;
                background-color: alpha(@view_fg_color, 0.04);
            }
            .markdown-table-cell {
                padding: 4px 6px;
                border-bottom: 1px solid alpha(@view_fg_color, 0.12);
                border-right: 1px solid alpha(@view_fg_color, 0.10);
            }
            .markdown-table-header {
                font-weight: bold;
                background-color: alpha(@view_fg_color, 0.06);
            }
            .markdown-task-line {
                margin-top: 1px;
                margin-bottom: 1px;
            }
            .markdown-task-toggle {
                min-width: 20px;
                min-height: 20px;
                padding: 0;
                margin: 0;
                font-size: inherit;
            }
            .markdown-task-glyph {
                min-width: 20px;
                opacity: 0.9;
            }
            .message-image { border-radius: 12px; margin-top: 4px; }
            .photo-mosaic { margin-top: 4px; }
            .photo-mosaic-preview {
                margin-top: 0;
                border-radius: 6px;
                background-color: alpha(@view_fg_color, 0.06);
            }
            .photo-mosaic-preview:focus-visible,
            .photo-mosaic-preview.message-new {
                outline: 2px solid @accent_bg_color;
                outline-offset: -2px;
            }
            .photo-mosaic-check {
                margin: 4px;
                border-radius: 6px;
                background-color: @view_bg_color;
            }
            .message-sticker { margin-top: 4px; }
            .message-bubble.sticker.incoming,
            .message-bubble.sticker.outgoing {
                background-color: transparent;
                padding: 4px 0;
            }
            .message-video-frame {
                border-radius: 12px;
                margin-top: 4px;
                background-color: alpha(black, 0.72);
            }
            .message-video-bg {
                background-color: alpha(black, 0.72);
            }
            .message-video-play {
                min-width: 36px;
                min-height: 36px;
                border-radius: 9999px;
                background-color: alpha(black, 0.48);
                color: white;
            }
            .message-video-name {
                color: white;
                font-size: small;
                padding: 2px 6px;
                border-radius: 6px;
                background-color: alpha(black, 0.45);
                text-shadow: 0 1px alpha(black, 0.55);
            }
            .image-viewer-overlay {
                background-color: alpha(black, 0.75);
            }
            .gallery-grid {
                padding: 6px;
            }
            .gallery-grid > child {
                margin: 2px;
            }
            .gallery-thumb {
                border-radius: 10px;
                background-color: alpha(currentColor, 0.08);
            }
            .gallery-thumb-checker {
                background-image:
                    linear-gradient(45deg, alpha(currentColor, 0.10) 25%,
                        transparent 25%, transparent 75%,
                        alpha(currentColor, 0.10) 75%),
                    linear-gradient(45deg, alpha(currentColor, 0.10) 25%,
                        transparent 25%, transparent 75%,
                        alpha(currentColor, 0.10) 75%);
                background-size: 16px 16px;
                background-position: 0 0, 8px 8px;
            }
            .gallery-list > row {
                border-radius: 8px;
            }
            /* Remove spare width so the gallery tabs fit narrow dialogs. */
            .gallery-tabs button {
                min-width: 0;
                padding-left: 3px;
                padding-right: 3px;
            }
            /* Match the "More" button to the adjacent view-switcher tabs. */
            .gallery-more > button {
                min-height: 0;
                padding: 4px 6px;
                border-radius: 9px;
            }
            .gallery-more-active > button {
                background: alpha(currentColor, 0.1);
            }
            .compose-bar { border-top: none; }
            .selection-action-bar {
                padding: 4px 8px;
            }
            .compose-entry {
                border-radius: 18px;
                transition: background-color 120ms ease-out, box-shadow 120ms ease-out;
            }
            .compose-entry-active {
                background-color: alpha(@accent_bg_color, 0.10);
                box-shadow: inset 0 0 0 2px alpha(@accent_bg_color, 0.70);
            }
            .attachment-bar {
                padding: 6px 10px;
                margin-bottom: 6px;
                border-left: 3px solid @accent_bg_color;
                background-color: alpha(@view_fg_color, 0.05);
                border-radius: 4px;
                min-height: 56px;
            }
            .attachment-preview-image {
                border-radius: 6px;
                background-color: alpha(@view_fg_color, 0.08);
            }
            .attachment-preview-icon {
                color: @accent_color;
            }
            .attachment-preview-name {
                font-weight: bold;
            }
            .attachment-preview-meta {
                font-size: x-small;
                opacity: 0.65;
            }
            .chat-drop-active {
                background-color: alpha(@accent_bg_color, 0.08);
                box-shadow: inset 0 0 0 2px alpha(@accent_bg_color, 0.45);
            }
            .chat-row { border-radius: 8px; padding: 4px; }
            /* The selected state marks the chat already open. Keep a clear,
               separate focus ring for a chat being browsed with the keyboard
               (for example Ctrl+Page Up/Down) before Enter opens it. */
            list.navigation-sidebar > row:focus {
                box-shadow: inset 0 0 0 2px @accent_bg_color;
                border-radius: 10px;
            }
            .chat-row-mention {
                background-color: alpha(@accent_bg_color, 0.16);
            }
            .mention-marker {
                color: @accent_bg_color;
                font-weight: bold;
            }
            .chat-row-compact {
                margin-left: 0;
                margin-right: 0;
                padding: 2px;
            }
            .sidebar-compact .chat-row {
                margin-left: 0;
                margin-right: 0;
            }
            .compact-unread-badge {
                background-color: @accent_bg_color;
                color: @accent_fg_color;
                border-radius: 9px;
                padding: 0 5px;
                min-width: 16px;
                min-height: 16px;
                font-size: 9pt;
                font-weight: bold;
                margin-top: -2px;
                margin-right: -4px;
                box-shadow: 0 0 0 2px @view_bg_color;
            }
            .compact-unread-badge-muted {
                background-color: alpha(@view_fg_color, 0.55);
                color: @view_bg_color;
                border-radius: 9px;
                padding: 0 5px;
                min-width: 16px;
                min-height: 16px;
                font-size: 9pt;
                font-weight: bold;
                margin-top: -2px;
                margin-right: -4px;
                box-shadow: 0 0 0 2px @view_bg_color;
            }
            .compact-request-marker {
                background-color: @warning_color;
                color: @view_bg_color;
                border-radius: 9px;
                padding: 0 5px;
                min-width: 16px;
                min-height: 16px;
                font-size: 9pt;
                font-weight: bold;
                margin-top: -2px;
                margin-right: -4px;
                box-shadow: 0 0 0 2px @view_bg_color;
            }
            .compact-pin-marker {
                background-color: @view_bg_color;
                color: alpha(@view_fg_color, 0.7);
                border-radius: 8px;
                padding: 1px;
                margin-bottom: -2px;
                margin-right: -2px;
                box-shadow: 0 0 0 1px alpha(@view_fg_color, 0.15);
            }
            .current-account-row {
                background-color: alpha(@accent_bg_color, 0.10);
                border-radius: 8px;
            }
            .account-unread-dot {
                background-color: @error_bg_color;
                border-radius: 9999px;
                min-width: 14px;
                min-height: 14px;
                margin-bottom: -2px;
                margin-right: -2px;
                box-shadow: 0 0 0 2px @headerbar_bg_color;
            }
            .account-unread-badge {
                background-color: @error_bg_color;
                color: @error_fg_color;
                border-radius: 9px;
                padding: 0 4px;
                min-width: 16px;
                min-height: 16px;
                font-size: 8pt;
                font-weight: bold;
                margin-bottom: -3px;
                margin-right: -3px;
                box-shadow: 0 0 0 2px @view_bg_color;
            }
            .unread-dot {
                color: @accent_bg_color;
                font-size: 12px;
            }
            .unread-dot-muted {
                color: alpha(@view_fg_color, 0.4);
                font-size: 12px;
            }
            .unread-name {
                font-weight: 800;
            }
            .unread-badge {
                background-color: @accent_bg_color;
                color: @accent_fg_color;
                border-radius: 10px;
                padding: 0 6px;
                min-width: 20px; min-height: 20px;
                font-size: small; font-weight: bold;
            }
            .unread-badge-muted {
                background-color: alpha(@view_fg_color, 0.35);
                color: @view_bg_color;
                border-radius: 10px;
                padding: 0 6px;
                min-width: 20px; min-height: 20px;
                font-size: small; font-weight: bold;
            }
            .contact-request-badge {
                background-color: @warning_bg_color;
                color: @warning_fg_color;
                border-radius: 10px;
                padding: 0 6px;
                min-width: 20px; min-height: 20px;
                font-size: small; font-weight: bold;
            }
            .contact-request-bar {
                padding: 4px 8px;
            }
            .message-select-check {
                margin-left: 2px;
            }
            .message-new {
                background-color: alpha(@accent_bg_color, 0.15);
                transition: background-color 2s ease-out;
            }
            .quote-block {
                border-left: 3px solid @accent_bg_color;
                padding: 4px 8px;
                margin-bottom: 4px;
                background-color: alpha(@view_fg_color, 0.05);
                border-radius: 4px;
            }
            .quote-sender {
                font-size: 0.85em;
                font-weight: bold;
                color: @accent_color;
            }
            .quote-text {
                font-size: 0.85em;
                opacity: 0.75;
            }
            .reply-bar {
                padding: 4px 8px;
                margin-bottom: 4px;
                border-left: 3px solid @accent_bg_color;
                background-color: alpha(@view_fg_color, 0.05);
                border-radius: 4px;
            }
            .reply-label {
                font-size: 0.85em;
                opacity: 0.8;
            }
            .compose-entry-scroll scrollbar slider {
                min-height: 16px;
            }
            .long-message-bar {
                padding: 4px 8px;
                margin-bottom: 4px;
                border-left: 3px solid @warning_bg_color;
                background-color: alpha(@warning_bg_color, 0.12);
                border-radius: 4px;
            }
            .long-message-label {
                font-size: 0.85em;
                opacity: 0.8;
            }
            .pinned-bar {
                background-color: alpha(@accent_bg_color, 0.08);
                border-bottom: 1px solid alpha(@view_fg_color, 0.12);
            }
            .webxdc-bar {
                background-color: alpha(@accent_bg_color, 0.08);
                border-bottom: 1px solid alpha(@view_fg_color, 0.12);
            }
            .conversation-media-bar {
                background-color: alpha(@accent_bg_color, 0.14);
                border-bottom: 1px solid alpha(@view_fg_color, 0.16);
            }
            .conversation-media-sender {
                font-weight: bold;
                font-size: small;
            }
            .conversation-media-time {
                font-family: monospace;
                font-size: small;
                opacity: 0.78;
            }
            dropdown.conversation-media-speed button {
                min-height: 24px;
                padding: 2px 6px;
            }
            scale.conversation-media-progress {
                padding: 0;
                margin: 0;
            }
            /* Delivery / read ticks next to the timestamp. */
            .message-tick {
                font-size: small;
                opacity: 0.60;
                margin-left: 2px;
            }
            .message-tick-read {
                font-size: small;
                color: @success_color;
                opacity: 1;
                margin-left: 2px;
            }
            .message-tick-failed {
                font-size: small;
                color: @error_color;
                opacity: 1;
                margin-left: 2px;
            }
            .message-pin {
                font-size: small;
                margin-left: 2px;
            }
            .reaction-bar {
                margin-top: 2px;
            }
            button.reaction-badge {
                min-height: 22px;
                min-width: 0;
                padding: 1px 8px;
                border-radius: 9999px;
                background-color: alpha(@view_fg_color, 0.10);
                color: @view_fg_color;
            }
            button.reaction-badge:hover {
                background-color: alpha(@accent_bg_color, 0.22);
            }
            .reaction-users-pill {
                padding: 7px 10px;
                border-radius: 18px;
                background-color: alpha(@view_fg_color, 0.88);
                color: @view_bg_color;
                box-shadow: 0 2px 8px alpha(@view_fg_color, 0.25);
            }
            .reaction-user-row {
                min-height: 24px;
            }
            .reaction-user-name {
                font-size: small;
            }
            .message-details-sender {
                padding: 8px;
                border-radius: 8px;
            }
            .message-details-edit-view {
                background-color: alpha(@view_fg_color, 0.04);
                border-radius: 8px;
            }
            .message-details-reaction-emoji {
                font-size: 1.4em;
                min-width: 36px;
            }
            .low-disk-space {
                background-color: @warning_bg_color;
                color: @warning_fg_color;
            }
            .storage-disk-bar.storage-quota-warning progress {
                background-color: @warning_bg_color;
            }

            /* Floating "disconnected" pill over the chat area. */
            .connection-banner {
                background-color: alpha(@view_fg_color, 0.80);
                color: @view_bg_color;
                padding: 6px 14px;
                border-radius: 18px;
                box-shadow: 0 2px 8px alpha(@view_fg_color, 0.25);
            }
            .connection-banner-label {
                font-size: small;
            }
            /* Floating "Loading…" pill shown while older messages are
               fetched from the JSON-RPC server. */
            .loading-pill {
                padding: 5px 14px;
                border-radius: 16px;
                opacity: 0.95;
            }
            /* Destructive entry in a flat popover menu. Uses the red text
               color (not @destructive_fg_color, which is white and meant for
               a solid red button — on a flat item that leaves white text). */
            .menu-destructive {
                color: @destructive_color;
            }
        """;
    }
}
