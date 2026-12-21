namespace Dc {

    /**
     * Curated list of public chatmail relays derived from the human-readable
     * directory at https://chatmail.at/relays. The first entry is always the
     * default. Locations follow the form "City, Country" or a language hint
     * if the operators only document the audience.
     */
    public struct ChatmailRelay {
        public unowned string domain;
        public unowned string location;
    }

    public const ChatmailRelay[] CHATMAIL_RELAYS = {
        { DEFAULT_CHATMAIL_RELAY,             N_("Default") },
        { "mehl.cloud",                      N_("German") },
        { "mailchat.pl",                     N_("Poland") },
        { "chatmail.woodpeckersnest.space",  N_("Italy") },
        { "chatmail.culturanerd.it",         N_("Italy") },
        { "chat.adminforge.de",              N_("Falkenstein, Germany") },
        { "chika.aangat.lahat.computer",     N_("Santa Clara, USA") },
        { "tarpit.fun",                      N_("Nuremberg, Germany") },
        { "d.gaufr.es",                      N_("Roubaix, France") },
        { "chtml.ca",                        N_("Quebec, Canada") },
        { "chatmail.au",                     N_("Melbourne, Australia") },
        { "e2ee.wang",                       N_("Johannesburg, South Africa") },
        { "chat.privittytech.com",           N_("Bangalore, India") },
        { "e2ee.im",                         N_("Orastie, Romania") },
        { "chatmail.email",                  N_("Warsaw, Poland") },
        { "danneskjold.de",                  N_("Helsinki, Finland") },
        { "chat.in-the.eu",                  N_("Falkenstein, Germany") },
        { "chat.nuvon.app",                  N_("Prague, Czechia") },
        { "nibblehole.com",                  N_("Zug, Switzerland") },
        { "chat.zashm.org",                  N_("Lviv, Ukraine") },
        { "chat.sus.fr",                     N_("Iceland/Japan/Kenya/South Africa") },
        { "delta.thelab.uno",                N_("Gravelines, France") },
        { "chat.vim.wtf",                    N_("Frankfurt, Germany") },
        { "uninterest.ing",                  N_("Elk Grove Village, USA") },
        { "sweetfern.net",                   N_("Ashburn, USA") },
        { "delta.disobey.net",               N_("Roon, Netherlands") }
    };

    /**
     * Reusable widget that lets the user pick a chatmail relay from the
     * curated list or type a custom server name. Used both during account
     * creation and when adding extra transports to an existing profile.
     */
    public class RelayPicker : Gtk.Box {

        private Gtk.DropDown dropdown;
        private Gtk.StringList model;
        private Gtk.Entry custom_entry;
        private GenericArray<string> domains;
        private RpcClient? rpc = null;
        private Gtk.Button? discover_btn = null;
        private bool discovered = false;

        /* Pass an RpcClient to include the built-in "Discover from Contacts"
           button; omit it for a plain relay list. */
        public RelayPicker (RpcClient? rpc = null, bool allow_automatic = false) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
            this.rpc = rpc;

            domains = new GenericArray<string> ();
            model = new Gtk.StringList (null);
            if (allow_automatic) {
                model.append (_("Automatic (recommended)"));
                domains.add ("");
            }
            for (int i = 0; i < CHATMAIL_RELAYS.length; i++) {
                model.append ("%s (%s)".printf (
                    CHATMAIL_RELAYS[i].domain,
                    _(CHATMAIL_RELAYS[i].location)));
                domains.add (CHATMAIL_RELAYS[i].domain);
            }
            dropdown = new Gtk.DropDown (model, null);
            dropdown.selected = 0;
            dropdown.hexpand = true;

            custom_entry = new Gtk.Entry ();
            custom_entry.placeholder_text = _("Custom server name");
#if A11Y
            dropdown.update_property (Gtk.AccessibleProperty.LABEL, _("Server"));
            custom_entry.update_property (Gtk.AccessibleProperty.LABEL, custom_entry.placeholder_text);
#endif
            custom_entry.activates_default = true;
            custom_entry.hexpand = true;
            custom_entry.changed.connect (() => {
                dropdown.sensitive = custom_entry.text.strip ().length == 0;
            });

            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            row.append (dropdown);
            row.append (custom_entry);
            this.append (row);

            if (rpc != null) {
                discover_btn = new Gtk.Button.with_label (_("Discover from Contacts"));
                discover_btn.halign = Gtk.Align.START;
                discover_btn.add_css_class ("flat");
                discover_btn.tooltip_text =
                    _("Scan contacts on your other profiles and add the relays they use.");
                discover_btn.clicked.connect (() => { run_discover.begin (); });
                this.append (discover_btn);
            }
        }

        /* Drives the built-in Discover button: scans once, then reports the
           outcome in the button label and leaves it disabled. */
        private async void run_discover () {
            if (rpc == null || discovered) return;
            discover_btn.sensitive = false;
            string original = discover_btn.label;
            discover_btn.label = _("Scanning…");

            int added = 0;
            try {
                added = yield discover_from_contacts (rpc);
            } catch (Error e) {
                discover_btn.label = original;
                discover_btn.sensitive = true;
                show_error (this, _("Failed to scan contacts: ") + e.message);
                return;
            }

            discovered = true;
            discover_btn.label = added > 0
                ? ngettext ("Found %d new relay", "Found %d new relays", added)
                    .printf (added)
                : _("No new relays");
        }

        public string get_selected_domain () {
            string custom = custom_entry.text.strip ();
            if (custom.length > 0) return custom;

            int idx = (int) dropdown.selected;
            if (idx < 0 || idx >= (int) domains.length) idx = 0;
            return domains[idx];
        }

        public string? get_chatmail_qr () {
            string domain = get_selected_domain ();
            return domain.length > 0 ? build_chatmail_qr (domain) : null;
        }

        /**
         * Append a domain entry to the dropdown if it isn't already present.
         * `note` is shown in parentheses after the domain.
         * Returns true when a new entry was added.
         */
        public bool add_domain (string domain, string note) {
            if (domain.length == 0) return false;
            for (int i = 0; i < (int) domains.length; i++) {
                if (domains[i] == domain) return false;
            }
            model.append ("%s (%s)".printf (domain, note));
            domains.add (domain);
            return true;
        }

        /**
         * Scan known contacts across every configured account (purely local,
         * no network round-trips), pull the domain out of each address, and
         * append the unique ones to the dropdown. Returns how many new
         * domains were added.
         */
        public async int discover_from_contacts (RpcClient rpc) throws Error {
            var counts = new HashTable<string, int> (str_hash, str_equal);

            var accounts_node = yield rpc.get_all_accounts ();
            if (accounts_node != null
                && accounts_node.get_node_type () == Json.NodeType.ARRAY) {
                var accounts = accounts_node.get_array ();
                for (uint a = 0; a < accounts.get_length (); a++) {
                    var acct = accounts.get_object_element (a);
                    if (acct == null) continue;
                    int aid = (int) acct.get_int_member ("id");
                    if (aid <= 0) continue;
                    yield collect_contact_domains (rpc, aid, counts);
                }
            }

            int added = 0;
            counts.foreach ((domain, count) => {
                string note = ngettext ("%d contact", "%d contacts", count)
                    .printf (count);
                if (add_domain (domain, note)) added++;
            });
            return added;
        }

        private async void collect_contact_domains (RpcClient rpc, int aid,
                                                    HashTable<string, int> counts) throws Error {
            var ids = yield rpc.get_contact_ids_for (aid, null);
            if (ids == null) return;
            for (uint i = 0; i < ids.get_length (); i++) {
                int cid = (int) ids.get_int_element (i);
                if (cid <= 1) continue; /* skip self / special ids */
                var obj = yield rpc.get_contact_for (aid, cid);
                if (obj == null) continue;
                string addr = json_str (obj, "address") ?? "";
                int at = addr.index_of_char ('@');
                if (at <= 0 || at >= addr.length - 1) continue;
                string domain = addr.substring (at + 1).down ().strip ();
                if (domain.length == 0) continue;
                int prev = counts.lookup (domain);
                counts.insert (domain, prev + 1);
            }
        }

    }

    /**
     * Lists all transports configured for an account and lets the user
     * remove existing ones (with a confirmation prompt) or add a new one
     * by picking a relay from the curated list.
     */
    public class RelaysDialog : Adw.Dialog {

        private RpcClient rpc;
        private EventHandler events;
        private int account_id;
        private Gtk.ListBox list_box;
        private Gtk.Stack list_stack;
        private Gtk.Label empty_label;
        private RelayPicker picker;
        private Gtk.Button add_btn;
        private bool busy = false;
        private uint refresh_generation = 0;

        public RelaysDialog (RpcClient rpc, EventHandler events, int acct_id) {
            this.rpc = rpc;
            this.events = events;
            this.account_id = acct_id;
            this.title = _("Relays");
            this.content_width = 480;
            this.content_height = 520;
            this.can_close = true;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            box.append (new Adw.HeaderBar ());

            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            content.margin_start = 18;
            content.margin_end = 18;
            content.margin_top = 12;
            content.margin_bottom = 18;
            content.vexpand = true;

            var intro = new Gtk.Label (
                _("Transports configured for this profile. " +
                "Add more relays to receive messages on additional addresses."));
            intro.wrap = true;
            intro.xalign = 0;
            intro.add_css_class ("dim-label");
            content.append (intro);

            list_box = new Gtk.ListBox ();
            list_box.selection_mode = Gtk.SelectionMode.NONE;
            list_box.add_css_class ("boxed-list");

            empty_label = new Gtk.Label (_("No transports configured."));
            empty_label.add_css_class ("dim-label");
            empty_label.margin_top = 24;
            empty_label.margin_bottom = 24;

            list_stack = new Gtk.Stack ();
            list_stack.add_named (list_box, "list");
            list_stack.add_named (empty_label, "empty");

            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.vexpand = true;
            scroll.child = list_stack;
            content.append (scroll);

            var add_label = new Gtk.Label (_("Add Relay"));
            add_label.add_css_class ("heading");
            add_label.xalign = 0;
            content.append (add_label);

            picker = new RelayPicker (rpc);
            content.append (picker);

            var add_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            add_row.halign = Gtk.Align.END;
            add_btn = new Gtk.Button.with_label (_("Add Relay"));
            add_btn.add_css_class ("suggested-action");
            add_btn.clicked.connect (() => { do_add_relay.begin (); });
            add_row.append (add_btn);
            content.append (add_row);

            box.append (content);
            this.child = box;

            install_escape_close (this);
            ulong transports_handler = events.transports_changed.connect ((id) => {
                if (id == account_id) refresh_list.begin ();
            });
            this.closed.connect (() => {
                refresh_generation++;
                if (transports_handler != 0) {
                    events.disconnect (transports_handler);
                    transports_handler = 0;
                }
            });
            refresh_list.begin ();
        }

        private async void refresh_list () {
            uint generation = ++refresh_generation;

            Json.Node? result = null;
            try {
                result = yield rpc.list_transports (account_id);
            } catch (Error e) {
                if (generation != refresh_generation) return;
                show_error (this, _("Failed to load transports: ") + e.message);
                list_stack.visible_child_name = "empty";
                return;
            }

            if (generation != refresh_generation) return;
            clear_listbox (list_box);
            if (result == null || result.get_node_type () != Json.NodeType.ARRAY) {
                list_stack.visible_child_name = "empty";
                return;
            }

            var arr = result.get_array ();
            if (arr.get_length () == 0) {
                list_stack.visible_child_name = "empty";
                return;
            }

            for (uint i = 0; i < arr.get_length (); i++) {
                var node = arr.get_element (i);
                if (node == null || node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var obj = node.get_object ();
                string addr = json_str (obj, "addr") ?? "";
                if (addr.length == 0) continue;
                list_box.append (build_relay_row (addr,
                    EnteredLoginParams.from_json (obj)));
            }
            list_stack.visible_child_name = "list";
        }

        private Gtk.Widget build_relay_row (string addr,
                                            EnteredLoginParams params) {
            var row = new Adw.ActionRow ();
            row.title = addr;

            var edit_btn = new Gtk.Button.from_icon_name (
                "document-edit-symbolic");
            edit_btn.add_css_class ("flat");
            edit_btn.valign = Gtk.Align.CENTER;
            edit_btn.tooltip_text = _("Edit password and server settings");
            edit_btn.clicked.connect (() => {
                show_edit_transport_dialog (params);
            });
            row.add_suffix (edit_btn);

            var trash_btn = new Gtk.Button.from_icon_name ("user-trash-symbolic");
            trash_btn.add_css_class ("flat");
            trash_btn.valign = Gtk.Align.CENTER;
            trash_btn.tooltip_text = _("Remove this relay");
            trash_btn.clicked.connect (() => {
                confirm_delete_relay.begin (addr);
            });
            row.add_suffix (trash_btn);

            return row;
        }

        private void show_edit_transport_dialog (EnteredLoginParams params) {
            var dialog = new ClassicEmailDialog.for_edit (rpc, events,
                account_id, params);
            dialog.transport_updated.connect (() => {
                refresh_list.begin ();
            });
            dialog.present (this);
        }

        private async void confirm_delete_relay (string addr) {
            if (yield confirm_action (this, _("Remove Relay"),
                _("Remove transport \"%s\"? The profile will no longer receive messages on this address.").printf (addr),
                "remove", _("Remove")))
                do_delete_relay.begin (addr);
        }

        private async void do_delete_relay (string addr) {
            if (busy) return;
            busy = true;
            try {
                yield rpc.delete_transport (account_id, addr);
            } catch (Error e) {
                show_error (this, _("Failed to remove relay: ") + e.message);
                busy = false;
                return;
            }
            busy = false;
            yield refresh_list ();
        }

        private async void do_add_relay () {
            if (busy) return;
            string? qr = picker.get_chatmail_qr ();
            if (qr == null) return;
            busy = true;
            add_btn.sensitive = false;
            try {
                yield rpc.add_transport_from_qr (account_id, qr);
            } catch (Error e) {
                show_error (this, _("Failed to add relay: ") + e.message);
                add_btn.sensitive = true;
                busy = false;
                return;
            }
            add_btn.sensitive = true;
            busy = false;
            yield refresh_list ();
        }

    }
}
