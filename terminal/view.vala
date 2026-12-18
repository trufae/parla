namespace Parla.Terminal {
    public class MessageSelection : Object {
        internal GenericSet<string> ids = new GenericSet<string> (str_hash, str_equal);
        internal string anchor;
        internal string focus;

        internal MessageSelection (string anchor = "", string focus = "") {
            this.anchor = anchor;
            this.focus = focus;
        }
    }

    /** One tab, including its independent draft and scroll position. */
    public class Buffer : Object {
        private class Entry : Object {
            public Text text;
            public int bytes;
            public string message_id;
            public Entry (Text text, int bytes, string message_id) { this.text = text; this.bytes = bytes; this.message_id = message_id; }
        }
        public string id { get; construct; }
        public string title { get; private set; }
        public bool prompt_with_title { get; construct; }
        public Editor editor { get; private set; }
        private string _input_hint = "";
        public string input_hint {
            get { return _input_hint; }
            set { if (_input_hint != value) { _input_hint = value; changed (); } }
        }
        private bool _secret_input;
        public bool secret_input {
            get { return _secret_input; }
            set { if (_secret_input != value) { _secret_input = value; changed (); } }
        }
        private string _input_mode = "";
        public string input_mode {
            get { return _input_mode; }
            set { if (_input_mode != value) { _input_mode = value; changed (); } }
        }
        private string _input_attachment = "";
        public string input_attachment {
            get { return _input_attachment; }
            set { if (_input_attachment != value) { _input_attachment = value; changed (); } }
        }
        public bool closable { get; set; default = true; }
        public int scroll_offset { get; internal set; default = 0; }
        public int unread_count { get; private set; default = 0; }
        public MessageSelection message_selection { get; private set; default = new MessageSelection (); }
        public string selected_message_id { get { return message_selection.focus; } }
        public uint selected_message_count { get { return message_selection.ids.length; } }
        public signal void changed ();
        public signal void activity_changed ();
        private GenericArray<Entry> entries = new GenericArray<Entry> ();
        private GenericArray<Row> rows = new GenericArray<Row> ();
        private int columns = 0;
        private int retained_bytes = 0;
        private uint skipped_rows = 0;
        // Bound both parsing work per message and retained scrollback.
        public const int MAX_ENTRIES = 300;
        public const int MAX_ENTRY_BYTES = 16384;
        public const int MAX_HISTORY_BYTES = 1048576;
        private const uint MAX_ROWS = 4000;

        public Buffer (string id, string title, bool prompt_with_title = false) {
            Object (id: id, prompt_with_title: prompt_with_title);
            this.title = title;
            editor = new Editor ();
        }

        public void append (string markdown) { add (markdown, true); }
        public void append_text (string text) { add (text, false); }

        public void append_notice (string time, string label, string text, Style style = Style.INFO) {
            string clock = limited (time, 64);
            string name = limited (label, 64);
            string body = limited (text, MAX_ENTRY_BYTES);
            add_text (new Text.notice (clock, name, body, style), clock.length + name.length + body.length);
        }

        internal void rename (string title) {
            if (this.title == title) return;
            this.title = title;
            activity_changed ();
        }

        public void append_block (string text, int minimum_columns, Style style = Style.NORMAL) {
            string value = limited (text, 65536);
            add_text (new Text.block (value, minimum_columns, style), value.length);
        }

        public void append_separator (string label) {
            string value = limited (label, 1024);
            add_text (new Text.separator (value), value.length);
        }

        public void set_unread (int count) {
            count = int.max (0, count);
            if (unread_count == count) return;
            unread_count = count;
            activity_changed ();
        }

        private static string limited (string value, int maximum) {
            if (value.length <= maximum) return value;
            int end = maximum;
            while (end > 0 && (value[end] & 0xc0) == 0x80) end--;
            return value.substring (0, end) + "…";
        }

        public void append_message (string time, string nick, string markdown,
                                    string state = "", string color_key = "", bool outgoing = false,
                                    bool render_markdown = true, bool nick_colors = true, bool compact = true,
                                    string message_id = "", string attachment_label = "", string attachment_uri = "",
                                    bool action = false) {
            string body = limited (markdown, MAX_ENTRY_BYTES);
            string name = limited (nick, 80);
            string clock = limited (time, 64);
            string suffix = limited (state, 1024);
            string label = limited (attachment_label, 1024);
            add_text (new Text.message (clock, name, body, suffix, color_key, outgoing, render_markdown, nick_colors, compact, label, attachment_uri, action),
                body.length + name.length + clock.length + suffix.length + label.length + attachment_uri.length, message_id);
        }

        private void add (owned string value, bool markdown) {
            value = limited (value, MAX_ENTRY_BYTES);
            var entry = markdown ? new Text.markdown (value) : new Text.plain (value);
            add_text (entry, value.length);
        }

        private void add_text (Text entry, int bytes, string message_id = "") {
            entries.add (new Entry (entry, bytes, message_id));
            retained_bytes += bytes;
            if (columns > 0) {
                int count = entry.line_count (columns);
                var added = entry.wrap (columns, int.max (0, count - (int) MAX_ROWS), (int) MAX_ROWS);
                skipped_rows += count - added.length;
                foreach (var row in added) { row.message_id = message_id; rows.add (row); }
                if (scroll_offset > 0) scroll_offset += count;
            }
            while (entries.length > MAX_ENTRIES || retained_bytes > MAX_HISTORY_BYTES) {
                var removed = entries.get (0);
                if (columns > 0) {
                    uint count = (uint) removed.text.line_count (columns);
                    uint skipped = uint.min (count, skipped_rows);
                    skipped_rows -= skipped;
                    rows.remove_range (0, uint.min (count - skipped, rows.length));
                }
                retained_bytes -= removed.bytes;
                bool selected = message_selection.ids.contains (removed.message_id);
                entries.remove_index (0);
                if (selected) restore_message_selection (message_selection);
            }
            trim ();
            changed ();
        }

        private void trim () {
            if (rows.length > MAX_ROWS) {
                uint count = rows.length - MAX_ROWS;
                skipped_rows += count;
                rows.remove_range (0, count);
            }
            scroll_offset = int.min (scroll_offset, int.max (0, (int) rows.length - 1));
        }

        public void clear () {
            entries.remove_range (0, entries.length);
            rows.remove_range (0, rows.length);
            retained_bytes = 0;
            skipped_rows = 0;
            scroll_offset = 0;
            message_selection = new MessageSelection ();
            changed ();
        }

        internal unowned GenericArray<Row> layout (int width) {
            width = int.max (1, width);
            if (columns != width) {
                columns = width;
                rows = new GenericArray<Row> ();
                skipped_rows = 0;
                foreach (var entry in entries) {
                    int count = entry.text.line_count (width);
                    var wrapped = entry.text.wrap (width, int.max (0, count - (int) MAX_ROWS), (int) MAX_ROWS);
                    skipped_rows += count - wrapped.length;
                    foreach (var row in wrapped) { row.message_id = entry.message_id; rows.add (row); }
                    // Bound the temporary cache during reflow as well as at rest.
                    if (rows.length > MAX_ROWS) {
                        skipped_rows += rows.length - MAX_ROWS;
                        rows.remove_range (0, rows.length - MAX_ROWS);
                    }
                }
                trim ();
            }
            return rows;
        }

        public string[] get_selected_message_ids () {
            string[] ids = {};
            foreach (var entry in entries)
                if (message_selection.ids.contains (entry.message_id)) ids += entry.message_id;
            return ids;
        }

        public void restore_message_selection (MessageSelection previous) {
            var selection = new MessageSelection (previous.anchor, previous.focus);
            string last = "";
            foreach (var entry in entries) {
                if (!previous.ids.contains (entry.message_id)) continue;
                last = entry.message_id;
                selection.ids.add (last);
            }
            if (!selection.ids.contains (selection.focus)) selection.focus = last;
            if (!selection.ids.contains (selection.anchor)) selection.anchor = selection.focus;
            message_selection = selection;
            changed ();
        }

        private int message_index (string id) {
            if (id != "") for (int i = 0; i < entries.length; i++)
                if (entries.get (i).message_id == id) return i;
            return -1;
        }

        public bool select_message (string id, bool extend = false) {
            if (id == selected_message_id && (extend || selected_message_count <= 1)) return true;
            int end = message_index (id);
            if (id != "" && end < 0) return false;
            int start = extend && end >= 0 ? message_index (message_selection.anchor) : -1;
            if (start < 0) start = end;
            var selection = new MessageSelection (start < 0 ? "" : entries.get (start).message_id, id);
            for (int i = int.max (0, int.min (start, end)); i <= int.max (start, end); i++) {
                string message_id = entries.get (i).message_id;
                if (message_id != "") selection.ids.add (message_id);
            }
            message_selection = selection;
            changed ();
            return true;
        }

        internal bool move_message_selection (int step, bool extend = false) {
            string[] ids = {};
            int selected = -1;
            foreach (var entry in entries) if (entry.message_id != "") {
                if (entry.message_id == selected_message_id) selected = ids.length;
                ids += entry.message_id;
            }
            if (ids.length == 0) return false;
            return select_message (ids[selected < 0 ? ids.length - 1 : (selected + step).clamp (0, ids.length - 1)], extend);
        }

        internal void reveal_selected_message (int height) {
            int first = -1, last = -1;
            for (int i = 0; i < rows.length; i++) if (rows.get (i).message_id == selected_message_id) {
                if (first < 0) first = i;
                last = i;
            }
            if (first < 0) return;
            int start = int.max (0, (int) rows.length - height - scroll_offset);
            if (first < start || last - first >= height) scroll_offset = int.max (0, (int) rows.length - height - first);
            else if (last >= start + height) scroll_offset = int.max (0, (int) rows.length - last - 1);
        }
    }

    public enum ContactKind { OTHER, DIRECT, GROUP }
    public enum ContactSort { RECENT, ALPHABETICAL }

    public class Contact : Object {
        public string id { get; construct; }
        public string name { get; construct; }
        public string status { get; construct; }
        public int unread_count { get; construct; }
        public ContactKind kind { get; construct; }
        public bool pinned { get; construct; }
        public int64 timestamp { get; construct; }
        public string time { get; construct; }
        public string preview { get; construct; }
        internal string search_name;
        internal string sort_key;
        internal int order;
        public Contact (string id, string name, string status = "", int unread_count = 0,
                        ContactKind kind = ContactKind.OTHER, bool pinned = false,
                        int64 timestamp = 0, string time = "", string preview = "") {
            string snippet = preview.make_valid ().replace ("\r", " ").replace ("\n", " ");
            if (snippet.length > 1024) {
                int end = 1024;
                while ((snippet[end] & 0xc0) == 0x80) end--;
                snippet = snippet.substring (0, end);
            }
            Object (id: id, name: name, status: status, unread_count: int.max (0, unread_count),
                kind: kind, pinned: pinned, timestamp: timestamp, time: time, preview: snippet);
            search_name = name.casefold ();
            sort_key = (name.has_prefix ("@") || name.has_prefix ("#") ? search_name.substring (1) : search_name).collate_key ();
        }
    }

    public class AccountChoice : Object {
        public int id { get; construct; }
        public string address { get; construct; }

        public AccountChoice (int id, string address) {
            Object (id: id, address: address);
        }
    }

    /** BitchX-style layout and interaction, independent of terminal IO and RPC.
     * All methods and signals belong to the default GLib main context. */
    public class View : Object {
        public const string CONTACTS_TAB = "__contacts";
        private const string CONTACTS_HELP = """Contacts keys (? or Esc hides this help)
j/k or Up/Down: select · Enter or click: open
g: group private/group chats · a: A–Z/recent
p: pin/unpin · Mouse wheel: move one row
Ctrl-B/F or Page Up/Down: page through contacts
/: filter by name · Ctrl-G: switch between list and command input
In the filter, Up/Down moves and Esc clears. /close closes the tab.
Esc+1..9 (0 for 10): switch tab · Ctrl-P/N or Alt-Left/Right: previous/next
""";
        public InputHistory input_history { get; set; default = new InputHistory (); }
        public signal void invalidated ();
        public signal void submitted (Buffer buffer, string text);
        public signal bool private_submission (Buffer buffer, string text);
        public signal bool pasted (Buffer buffer, string text);
        public signal void input_cancelled (Buffer buffer);
        public signal void contact_activated (Contact contact);
        public signal void contact_pin_requested (Contact contact, bool pinned);
        public signal void account_activated (int id);
        public signal void quit_requested ();
        public signal void redraw_requested ();
        public signal void tab_changed (Buffer buffer);
        public signal void completion_requested (Buffer buffer, bool backwards);
        public signal void option_changed (string name, string value);
        public signal void message_selected (Buffer buffer);
        public signal void message_selection_confirmed (Buffer buffer, string action);
        private GenericArray<Buffer> tabs = new GenericArray<Buffer> ();
        private HashTable<string, Buffer> closed_tabs = new HashTable<string, Buffer> (str_hash, str_equal);
        private Contact[] contacts = {};
        private Contact[] source_contacts = {};
        private Contact[] ordered_contacts = {};
        private int[] contact_rows = {};
        private int[] contact_positions = {};
        private Editor contact_filter = new Editor ();
        private bool _contacts_grouped = false;
        private ContactSort _contacts_sort = ContactSort.RECENT;
        public bool contacts_grouped { get { return _contacts_grouped; } }
        public ContactSort contacts_sort { get { return _contacts_sort; } }
        private int selected_contact = 0;
        private int selected_tab = 0;
        private bool contacts_focus = false;
        private bool contacts_filtering = false;
        private bool contacts_help_visible = false;
        private AccountChoice[]? account_choices;
        private int current_account;
        private int selected_account;
        private int first_painted_account;
        private bool escape_pending = false;
        private string selection_action = "";
        private MessageSelection? previous_message_selection;
        private bool selection_allows_range;
        private bool dragging_messages;
        private Buffer? painted_buffer;
        private string[] message_hits = {};
        public bool selecting_messages { get { return selection_action != ""; } }
        private string status = "";
        private string completion_hint = "";
        private Frame? frame;
        private bool body_dirty = true;
        private bool tabs_dirty = true;
        private bool footer_dirty = true;
        private int input_height = 1;
        private int input_column = 2;
        private int body_height = 1;
        private int[] tab_hits = {};
        private int[] contact_hits = {};
        private bool _info_visible = false;
        public bool info_visible { get { return _info_visible; } }
        private string info_title = "Chat information";
        private string info_text = "Select a conversation";
        private int info_width = 0;
        private int info_offset = 0;
        private GenericArray<Row>? info_rows;
        private int info_columns = 0;

        public Buffer? active_buffer { get { return tabs.length > 0 ? tabs.get (selected_tab) : null; } }
        private bool contacts_tab_active { get { return active_buffer != null && active_buffer.id == CONTACTS_TAB; } }
        private bool close_contacts_on_enter {
            get {
                return contacts_filtering && tabs.length > 1 && active_buffer.closable &&
                    contact_filter.text.strip ().down () == "close";
            }
        }

        public Buffer add_tab (string id, string title, bool prompt_with_title = false) {
            foreach (var existing in tabs) if (existing.id == id) return existing;
            Buffer? buffer = closed_tabs[id];
            if (buffer != null) closed_tabs.remove (id);
            else {
                buffer = new Buffer (id, title, prompt_with_title);
                buffer.changed.connect (buffer_changed);
                buffer.activity_changed.connect (activity_changed);
                buffer.editor.changed.connect (draft_changed);
            }
            tabs.add (buffer);
            foreach (var contact in source_contacts) if (contact.id == id) buffer.set_unread (contact.unread_count);
            update_contacts_badge ();
            tabs_dirty = body_dirty = footer_dirty = true;
            invalidated ();
            return buffer;
        }

        private bool tab_open (string id) {
            foreach (var tab in tabs) if (tab.id == id) return true;
            return false;
        }

        private void update_contacts_badge () {
            Buffer? contact_tab = null;
            foreach (var tab in tabs) if (tab.id == CONTACTS_TAB) contact_tab = tab;
            if (contact_tab == null) return;
            int64 unread = 0;
            foreach (var contact in source_contacts) if (!tab_open (contact.id)) unread += contact.unread_count;
            contact_tab.set_unread ((int) int64.min (unread, int.MAX));
        }

        private void activity_changed (Buffer buffer) {
            if (!tab_open (buffer.id)) return;
            tabs_dirty = true;
            if (buffer == active_buffer && buffer.prompt_with_title) footer_dirty = true;
            invalidated ();
        }

        public bool close_tab (string id) {
            if (tabs.length <= 1) return false;
            for (int i = 0; i < tabs.length; i++) {
                var buffer = tabs.get (i);
                if (buffer.id != id) continue;
                if (!buffer.closable) return false;
                bool active = i == selected_tab;
                if (active) {
                    end_contact_filter ();
                    cancel_message_selection (buffer);
                }
                closed_tabs.insert (id, buffer);
                tabs.remove_index (i);
                update_contacts_badge ();
                if (i < selected_tab) selected_tab--;
                selected_tab = int.min (selected_tab, (int) tabs.length - 1);
                if (active) { contacts_focus = contacts_tab_active; input_history.reset (); }
                tabs_dirty = body_dirty = footer_dirty = true;
                invalidated ();
                if (active) tab_changed (active_buffer);
                return true;
            }
            return false;
        }

        private bool in_contacts (int x, int y) {
            return contacts_tab_active && y >= 1 && y <= body_height && x < frame.width;
        }

        public void set_info_visible (bool visible) {
            if (_info_visible == visible) return;
            _info_visible = visible;
            body_dirty = footer_dirty = true;
            invalidated ();
            option_changed ("chat_info", visible ? "on" : "off");
        }

        public void set_info (string title, string text) {
            if (info_title == title && info_text == text) return;
            info_title = title;
            info_text = text;
            info_rows = null;
            info_offset = 0;
            body_dirty = true;
            invalidated ();
        }

        private void buffer_changed (Buffer buffer) {
            if (active_buffer != buffer) return;
            body_dirty = footer_dirty = true;
            invalidated ();
        }

        private void draft_changed (Editor editor) {
            if (active_buffer == null || active_buffer.editor != editor) return;
            footer_dirty = true;
            invalidated ();
        }

        public void select_tab (string id) {
            for (int i = 0; i < tabs.length; i++) {
                if (tabs.get (i).id != id) continue;
                if (selected_tab == i) return;
                end_contact_filter ();
                cancel_message_selection (active_buffer);
                selected_tab = i;
                contacts_focus = contacts_tab_active;
                input_history.reset ();
                set_completion_hint ("");
                tabs_dirty = body_dirty = footer_dirty = true;
                invalidated ();
                tab_changed (tabs.get (i));
                return;
            }
        }

        public void focus_contacts () {
            add_tab (CONTACTS_TAB, "Contacts");
            if (!contacts_tab_active) { select_tab (CONTACTS_TAB); return; }
            if (contacts_focus) return;
            contacts_focus = true;
            body_dirty = footer_dirty = true;
            invalidated ();
        }

        public void show_accounts (owned AccountChoice[] items, int current_id) {
            account_choices = (owned) items;
            current_account = current_id;
            selected_account = 0;
            first_painted_account = -1;
            for (int i = 0; i < account_choices.length; i++) {
                if (account_choices[i].id == current_id) {
                    selected_account = i;
                    break;
                }
            }
            dragging_messages = escape_pending = false;
            set_completion_hint ("");
            body_dirty = footer_dirty = true;
            invalidated ();
        }

        private void close_accounts () {
            account_choices = null;
            body_dirty = footer_dirty = true;
            invalidated ();
        }

        private void activate_account () {
            if (account_choices.length == 0) return;
            int id = account_choices[selected_account].id;
            close_accounts ();
            if (id != current_account) account_activated (id);
        }

        private void move_account_selection (int step) {
            selected_account = (selected_account + step).clamp (0, int.max (0, account_choices.length - 1));
            body_dirty = true;
            invalidated ();
        }

        public void set_contacts (Contact[] items) {
            if (!closed_tabs.contains (CONTACTS_TAB)) add_tab (CONTACTS_TAB, "Contacts");
            bool same = source_contacts.length == items.length;
            for (int i = 0; same && i < source_contacts.length; i++) {
                var old = source_contacts[i]; var item = items[i];
                if (old.id != item.id || old.name != item.name || old.status != item.status ||
                    old.unread_count != item.unread_count || old.kind != item.kind || old.pinned != item.pinned ||
                    old.timestamp != item.timestamp || old.time != item.time || old.preview != item.preview) same = false;
            }
            if (same) return;
            source_contacts = items;
            foreach (var contact in items) {
                foreach (var tab in tabs) if (tab.id == contact.id) {
                    tab.set_unread (contact.unread_count);
                    tab.rename (contact.name);
                }
                var closed = closed_tabs[contact.id];
                if (closed != null) { closed.set_unread (contact.unread_count); closed.rename (contact.name); }
            }
            reorder_contacts ();
        }

        public void set_contacts_grouped (bool grouped) {
            if (contacts_grouped == grouped) return;
            _contacts_grouped = grouped;
            reorder_contacts ();
            option_changed ("contacts_grouped", grouped ? "on" : "off");
        }

        public void set_contacts_sort (ContactSort sort) {
            if (contacts_sort == sort) return;
            _contacts_sort = sort;
            reorder_contacts ();
            option_changed ("contacts_sort", sort == ContactSort.ALPHABETICAL ? "alphabetical" : "recent");
        }

        private int contact_group (Contact contact) {
            return contact.pinned ? 0 : contact.kind == ContactKind.DIRECT ? 1 : contact.kind == ContactKind.GROUP ? 2 : 3;
        }

        private void reorder_contacts () {
            var ordered = new GenericArray<Contact> ();
            for (int i = 0; i < source_contacts.length; i++) {
                source_contacts[i].order = i;
                ordered.add (source_contacts[i]);
            }
            ordered.sort_with_data ((a, b) => {
                if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
                if (contacts_grouped && contact_group (a) != contact_group (b)) return contact_group (a) - contact_group (b);
                if (contacts_sort == ContactSort.ALPHABETICAL) {
                    int compare = strcmp (a.sort_key, b.sort_key);
                    if (compare != 0) return compare;
                } else if (a.timestamp != b.timestamp) return a.timestamp > b.timestamp ? -1 : 1;
                return a.order - b.order;
            });
            ordered_contacts = new Contact[ordered.length];
            for (int i = 0; i < ordered.length; i++) ordered_contacts[i] = ordered.get (i);
            update_contacts_badge ();
            filter_contacts ();
        }

        private void filter_contacts () {
            string selected_id = contacts.length > 0 ? contacts[selected_contact].id : "";
            string query = contact_filter.text.strip ().casefold ();
            if (query == "") {
                contacts = ordered_contacts;
            } else {
                contacts = {};
                foreach (var contact in ordered_contacts)
                    if (contact.search_name.contains (query)) contacts += contact;
            }
            selected_contact = 0;
            contact_rows = {};
            contact_positions = new int[contacts.length];
            int previous_group = -1;
            for (int i = 0; i < contacts.length; i++) {
                int group = contact_group (contacts[i]);
                if (contacts_grouped && previous_group != group) contact_rows += -group - 1;
                previous_group = group;
                contact_positions[i] = contact_rows.length;
                contact_rows += i;
                if (contacts[i].id == selected_id) selected_contact = i;
            }
            if (contacts_tab_active) {
                // A click before repaint must not open a different contact at an old index.
                for (int i = 0; i < contact_hits.length; i++) contact_hits[i] = -1;
                body_dirty = footer_dirty = true;
            }
            invalidated ();
        }

        private void end_contact_filter () {
            if (!contacts_filtering) return;
            contacts_filtering = false;
            contact_filter.clear ();
            filter_contacts ();
        }

        private void open_selected_contact () {
            if (contacts.length == 0) return;
            var contact = contacts[selected_contact];
            end_contact_filter ();
            contacts_focus = false;
            body_dirty = footer_dirty = true;
            contact_activated (contact);
            invalidated ();
        }

        private bool handle_contact_filter_key (Key key, string text) {
            switch (key) {
            case Key.ESCAPE:
                end_contact_filter ();
                escape_pending = true;
                return true;
            case Key.ENTER:
                if (close_contacts_on_enter) close_tab (CONTACTS_TAB);
                else open_selected_contact ();
                return true;
            case Key.UP: case Key.DOWN:
                scroll (key == Key.UP ? 1 : -1);
                return true;
            case Key.TEXT: case Key.CLEAR_INPUT: case Key.LEFT: case Key.RIGHT:
            case Key.HOME: case Key.END: case Key.BACKSPACE: case Key.DELETE: case Key.DELETE_WORD:
                string previous = contact_filter.text;
                if (key == Key.TEXT) contact_filter.insert (text.replace ("\n", " "));
                else if (key == Key.CLEAR_INPUT) contact_filter.clear ();
                else contact_filter.handle (key, frame == null ? 80 : frame.width - input_column);
                if (contact_filter.text != previous) filter_contacts ();
                else { footer_dirty = true; invalidated (); }
                return true;
            default:
                return false;
            }
        }

        public void set_status (string text) {
            if (status == text) return;
            status = text;
            footer_dirty = true;
            invalidated ();
        }

        public void set_completion_hint (string text) {
            if (completion_hint == text) return;
            completion_hint = text;
            body_dirty = footer_dirty = true;
            invalidated ();
        }

        public void scroll (int lines) {
            if (contacts_tab_active || contacts_focus) {
                selected_contact = (int) ((int64) selected_contact - lines).clamp (0, int.max (0, contacts.length - 1));
                body_dirty = footer_dirty = true;
                invalidated ();
                return;
            }
            var buffer = active_buffer;
            if (buffer == null) return;
            int count = (int) buffer.layout (frame == null ? 80 : frame.width - info_width).length;
            int offset = (int) ((int64) buffer.scroll_offset + lines).clamp (0, int.max (0, count - body_height));
            if (offset == buffer.scroll_offset) return;
            buffer.scroll_offset = offset;
            body_dirty = footer_dirty = true;
            invalidated ();
        }

        public void handle_key (Key key, string text = "") {
            if (account_choices != null && key != Key.QUIT && key != Key.REDRAW) {
                if (key == Key.ESCAPE || key == Key.CLOSE_TAB) close_accounts ();
                else if (key == Key.ENTER) activate_account ();
                else if (key == Key.UP || (key == Key.TEXT && text == "k")) move_account_selection (-1);
                else if (key == Key.DOWN || (key == Key.TEXT && text == "j")) move_account_selection (1);
                else if (key == Key.PAGE_UP || key == Key.PAGE_DOWN) {
                    int page = frame == null ? 1 : int.max (1, frame.height - 3);
                    move_account_selection (key == Key.PAGE_UP ? -page : page);
                }
                return;
            }
            var buffer = active_buffer;
            dragging_messages = false;
            // Also accept a deliberate Esc then digit, after the input timeout.
            bool escaped = escape_pending;
            escape_pending = false;
            if (escaped && key == Key.TEXT && text.length == 1) {
                if (text[0] >= '0' && text[0] <= '9') key = Key.SELECT_TAB;
                else if (text == "x") key = Key.CLOSE_TAB;
            }
            if (key != Key.COMPLETE && key != Key.COMPLETE_PREVIOUS) set_completion_hint ("");
            if (contacts_filtering && handle_contact_filter_key (key, text)) return;
            if (selecting_messages && buffer != null) {
                bool extend = key == Key.SHIFT_UP || key == Key.SHIFT_DOWN || (key == Key.TEXT && (text == "J" || text == "K"));
                bool up = key == Key.UP || key == Key.SHIFT_UP || (key == Key.TEXT && (text == "k" || text == "K"));
                if ((extend && selection_allows_range) || key == Key.UP || key == Key.DOWN ||
                    (key == Key.TEXT && (text == "j" || text == "k"))) {
                    buffer.move_message_selection (up ? -1 : 1, extend);
                    reveal_message_selection (buffer);
                    return;
                }
                if (key == Key.ENTER) {
                    string action = selection_action;
                    selection_action = "";
                    previous_message_selection = null;
                    body_dirty = footer_dirty = true;
                    message_selection_confirmed (buffer, action);
                    invalidated ();
                    return;
                }
                if (key == Key.ESCAPE) {
                    cancel_message_selection (buffer);
                    message_selected (buffer);
                    body_dirty = footer_dirty = true;
                    invalidated ();
                    return;
                }
                if (key != Key.QUIT && key != Key.REDRAW && key != Key.CLOSE_TAB && key != Key.SELECT_TAB &&
                    key != Key.NEXT_TAB && key != Key.PREVIOUS_TAB && key != Key.FOCUS &&
                    key != Key.PAGE_UP && key != Key.PAGE_DOWN) return;
            }
            switch (key) {
            case Key.COMPLETE: case Key.COMPLETE_PREVIOUS:
                if (buffer != null && !buffer.secret_input && !contacts_focus)
                    completion_requested (buffer, key == Key.COMPLETE_PREVIOUS);
                return;
            case Key.QUIT: quit_requested (); return;
            case Key.CLEAR_INPUT:
                if (buffer != null && !contacts_focus) buffer.editor.clear ();
                return;
            case Key.REDRAW: redraw_requested (); return;
            case Key.CLOSE_TAB:
                if (buffer != null) close_tab (buffer.id);
                return;
            case Key.FOCUS:
                if (!contacts_tab_active) { focus_contacts (); return; }
                end_contact_filter ();
                contacts_focus = !contacts_focus; body_dirty = footer_dirty = true; break;
            case Key.ESCAPE:
                if (contacts_tab_active && contacts_help_visible) {
                    contacts_help_visible = false;
                    body_dirty = true;
                    break;
                }
                escape_pending = true;
                if (buffer != null) {
                    buffer.select_message ("");
                    input_cancelled (buffer);
                    message_selected (buffer);
                }
                contacts_focus = false; body_dirty = footer_dirty = true; break;
            case Key.SELECT_TAB:
                int number;
                if (!int.try_parse (text, out number)) return;
                int index = number == 0 ? 9 : number - 1;
                if (index >= 0 && index < tabs.length)
                    select_tab (tabs.get (index).id);
                return;
            case Key.NEXT_TAB: case Key.PREVIOUS_TAB:
                if (tabs.length > 0) {
                    int next = (selected_tab + (key == Key.NEXT_TAB ? 1 : (int) tabs.length - 1)) % (int) tabs.length;
                    select_tab (tabs.get (next).id);
                }
                return;
            case Key.PAGE_UP: scroll (int.max (1, body_height - 1)); return;
            case Key.PAGE_DOWN: scroll (-int.max (1, body_height - 1)); return;
            case Key.HISTORY_PREVIOUS: case Key.HISTORY_NEXT:
                if (buffer != null && !buffer.secret_input) {
                    end_contact_filter ();
                    contacts_focus = false; body_dirty = true;
                    input_history.recall (buffer.editor, key == Key.HISTORY_PREVIOUS);
                }
                return;
            default:
                if (contacts_focus && key == Key.TEXT && text.has_prefix ("/")) {
                    contacts_filtering = true;
                    contacts_help_visible = false;
                    body_dirty = footer_dirty = true;
                    if (text.length > 1) {
                        handle_contact_filter_key (Key.TEXT, text.substring (1));
                        return;
                    }
                    break;
                }
                if (contacts_focus) {
                    if (key == Key.TEXT && text == "?") {
                        contacts_help_visible = !contacts_help_visible;
                        body_dirty = true;
                        break;
                    }
                    if (key == Key.TEXT && text == "g") { set_contacts_grouped (!contacts_grouped); return; }
                    if (key == Key.TEXT && text == "a") {
                        set_contacts_sort (contacts_sort == ContactSort.RECENT ? ContactSort.ALPHABETICAL : ContactSort.RECENT); return;
                    }
                    if (key == Key.TEXT && text == "p") {
                        if (contacts.length > 0) contact_pin_requested (contacts[selected_contact], !contacts[selected_contact].pinned);
                        return;
                    }
                    if (key == Key.UP || (key == Key.TEXT && text == "k"))
                        selected_contact = int.max (0, selected_contact - 1);
                    if (key == Key.DOWN || (key == Key.TEXT && text == "j"))
                        selected_contact = int.max (0, int.min (contacts.length - 1, selected_contact + 1));
                    if (key == Key.ENTER) { open_selected_contact (); return; }
                    body_dirty = footer_dirty = true;
                } else if (buffer != null) {
                    if (key == Key.ENTER) {
                        if (buffer.editor.text.strip () != "" || (!buffer.secret_input && buffer.input_attachment != "")) {
                            string draft = buffer.editor.text;
                            if (draft.strip () != "" && !buffer.secret_input && !private_submission (buffer, draft))
                                input_history.remember (draft);
                            buffer.editor.clear ();
                            submitted (buffer, draft);
                        }
                    } else if (key == Key.UP || key == Key.DOWN) {
                        if (!buffer.secret_input) input_history.recall (buffer.editor, key == Key.UP);
                    }
                    else if (key == Key.TEXT) buffer.editor.insert (text);
                    else if (key == Key.NEWLINE) buffer.editor.insert ("\n");
                    else buffer.editor.handle (key, frame == null ? 80 : frame.width - input_column);
                    footer_dirty = true;
                }
                break;
            }
            invalidated ();
        }

        internal bool handle_paste (string text) {
            var buffer = active_buffer;
            if (buffer == null || account_choices != null || contacts_focus || selecting_messages ||
                buffer.secret_input || !pasted (buffer, text)) return false;
            escape_pending = false;
            dragging_messages = false;
            set_completion_hint ("");
            return true;
        }

        public bool begin_message_selection (string action, bool multiple = false) {
            var buffer = active_buffer;
            if (buffer == null) return false;
            var previous = buffer.message_selection;
            if (!buffer.move_message_selection (0, multiple)) return false;
            previous_message_selection = previous;
            contacts_focus = false;
            dragging_messages = false;
            selection_action = action;
            selection_allows_range = multiple;
            reveal_message_selection (buffer);
            return true;
        }

        private void cancel_message_selection (Buffer buffer) {
            dragging_messages = false;
            selection_action = "";
            if (previous_message_selection != null) {
                buffer.restore_message_selection (previous_message_selection);
                previous_message_selection = null;
            }
        }

        private void reveal_message_selection (Buffer buffer) {
            buffer.layout (frame == null ? 80 : frame.width - info_width);
            buffer.reveal_selected_message (body_height);
            message_selected (buffer);
            body_dirty = footer_dirty = true;
            invalidated ();
        }

        public void handle_mouse (MouseEvent event) {
            if (frame == null) return;
            bool in_frame = event.x >= 0 && event.y >= 0 && event.x < frame.width && event.y < frame.height;
            if (account_choices != null) {
                if (!in_frame || !event.pressed || event.motion) return;
                if (event.button == MouseButton.WHEEL_UP) move_account_selection (-1);
                else if (event.button == MouseButton.WHEEL_DOWN) move_account_selection (1);
                else if (event.button == MouseButton.LEFT && first_painted_account >= 0 && event.y >= 2 && event.y < frame.height - 1) {
                    int index = first_painted_account + event.y - 2;
                    if (index < account_choices.length) {
                        selected_account = index;
                        activate_account ();
                    }
                }
                return;
            }
            var buffer = active_buffer;
            string hit = in_frame && buffer != null && buffer == painted_buffer && event.y >= 1 && event.y <= body_height &&
                event.x < frame.width - info_width ? message_hits[event.y] : "";
            if (event.button == MouseButton.LEFT && (event.motion || !event.pressed)) {
                if (dragging_messages && hit != "" && hit != buffer.selected_message_id &&
                    buffer.select_message (hit, true)) message_selected (buffer);
                if (!event.pressed) dragging_messages = false;
                return;
            }
            if (!in_frame || !event.pressed || event.motion) return;
            if (event.button == MouseButton.WHEEL_UP || event.button == MouseButton.WHEEL_DOWN) {
                int step = event.button == MouseButton.WHEEL_UP ? -1 : 1;
                if (event.y == 0 && tabs.length > 0) {
                    handle_key (step < 0 ? Key.PREVIOUS_TAB : Key.NEXT_TAB);
                } else if (info_width > 0 && event.x >= frame.width - info_width && event.y <= body_height) {
                    info_offset = (info_offset + step).clamp (0, info_rows == null ? 0 : int.max (0, (int) info_rows.length - body_height + 1));
                    body_dirty = true;
                    invalidated ();
                } else if (in_contacts (event.x, event.y)) {
                    contacts_focus = true;
                    selected_contact = (selected_contact + step).clamp (0, int.max (0, contacts.length - 1));
                    body_dirty = footer_dirty = true;
                    invalidated ();
                } else if (event.y >= 1 && event.y <= body_height) scroll (-step);
                return;
            }
            if (event.button == MouseButton.MIDDLE && event.y == 0 && tab_hits[event.x] >= 0) {
                close_tab (tabs.get (tab_hits[event.x]).id);
                return;
            }
            if (event.button != MouseButton.LEFT) return;
            dragging_messages = false;
            if (event.y == 0 && event.x < tab_hits.length && tab_hits[event.x] >= 0) {
                string id = tabs.get (tab_hits[event.x]).id;
                if (id == CONTACTS_TAB) focus_contacts ();
                else select_tab (id);
            } else if (in_contacts (event.x, event.y)) {
                contacts_focus = true;
                int index = contact_hits[event.y];
                if (index >= 0 && index < contacts.length) {
                    selected_contact = index;
                    open_selected_contact ();
                }
                body_dirty = footer_dirty = true;
            } else if (event.y >= frame.height - input_height && buffer != null) {
                cancel_message_selection (buffer);
                message_selected (buffer);
                contacts_focus = contacts_filtering;
                var editor = contacts_filtering ? contact_filter : buffer.editor;
                editor.place_cursor (int.max (1, frame.width - input_column), int.max (0, event.x - input_column),
                    event.y - (frame.height - input_height) + editor.first_visible_row);
                body_dirty = footer_dirty = true;
            } else if (hit != "") {
                contacts_focus = false;
                dragging_messages = !selecting_messages || selection_allows_range;
                buffer.select_message (hit, dragging_messages && event.shift);
                message_selected (buffer);
                body_dirty = footer_dirty = true;
            } else return;
            invalidated ();
        }

        private string prompt_label (Buffer? buffer, int width) {
            if (selecting_messages)
                return selection_action.has_prefix ("/") ? selection_action.substring (1) : selection_action;
            if (contacts_filtering) return "filter";
            if (buffer == null || buffer.input_mode != "" || !buffer.prompt_with_title)
                return buffer == null ? "" : buffer.input_mode;

            int limit = width / 2 - 2;
            if (limit <= 0) return "";
            string title = buffer.title.replace ("\n", " ").strip ();
            var name = new Text.plain (title);
            int columns = 0;
            foreach (var cell in name.glyphs) columns += cell.width;
            if (columns <= limit) return title;

            var label = new StringBuilder ();
            columns = 0;
            foreach (var cell in name.glyphs) {
                if (columns + cell.width >= limit) break;
                label.append (cell.text);
                columns += cell.width;
            }
            return label.str + "…";
        }

        public Frame draw (int width, int height) {
            width = int.max (1, width); height = int.max (1, height);
            if (frame == null || frame.width != width || frame.height != height) {
                frame = new Frame (width, height);
                tab_hits = new int[width];
                contact_hits = new int[height];
                message_hits = new string[height];
                tabs_dirty = body_dirty = footer_dirty = true;
            }
            if (tabs_dirty) {
                frame.set_row (0, draw_tabs (width));
                tabs_dirty = false;
            }
            if (account_choices != null) {
                if (body_dirty || footer_dirty) paint_accounts ();
                body_dirty = footer_dirty = false;
                return frame;
            }
            var buffer = active_buffer;
            int new_info = info_visible && buffer != null && buffer.closable && !contacts_tab_active && width >= 72 ?
                int.min (28, width / 3) : 0;
            if (info_width != new_info) { info_width = new_info; body_dirty = true; }
            if (!footer_dirty && !body_dirty) return frame;
            int cx = 0, cy = 0;
            int available = int.max (1, height - 3);
            string prompt = prompt_label (buffer, width) + "› ";
            int prompt_width = 0;
            var prompt_text = new Text.plain (prompt);
            foreach (var cell in prompt_text.glyphs) prompt_width += cell.width;
            prompt_width = int.min (prompt_width, int.max (0, width - 1));
            bool secret = buffer != null && buffer.secret_input && !contacts_filtering;
            string attachment = buffer == null || contacts_filtering || secret ? "" : buffer.input_attachment;
            int attachment_width = 0;
            if (attachment != "") {
                var label = new Text.plain (attachment);
                foreach (var cell in label.glyphs) attachment_width += cell.width;
                attachment_width = int.min (attachment_width + 1, width - prompt_width - 1);
            }
            input_column = prompt_width + attachment_width;
            int input_columns = int.max (1, width - input_column);
            var editor = contacts_filtering ? contact_filter : (buffer == null ? null : buffer.editor);
            GenericArray<Row> input_rows;
            if (editor == null) input_rows = new Text.plain ("").wrap (input_columns);
            else if (secret) input_rows = new Text.plain (editor.text == "" ? "" : "[hidden]").wrap (input_columns, 0, 1);
            else input_rows = editor.layout (input_columns, out cx, out cy, int.min (5, available));
            int new_height = int.min (int.min (5, available), (int) input_rows.length);
            if (input_height != new_height) { input_height = new_height; body_dirty = footer_dirty = true; }
            int hint_height = completion_hint != "" && height > input_height + 3 ? 1 : 0;
            body_height = int.max (0, height - input_height - 2 - hint_height);
            bool paint_contact_list = body_dirty || (contacts_focus && footer_dirty);
            bool input_inactive = contacts_focus && !contacts_filtering;
            frame.cursor_visible = !input_inactive && selection_action == "";
            if (body_dirty) {
                painted_buffer = buffer;
                for (int i = 0; i < message_hits.length; i++) message_hits[i] = "";
                for (int i = 0; i < contact_hits.length; i++) contact_hits[i] = -1;
                unowned GenericArray<Row>? messages = buffer == null ? null : buffer.layout (width - info_width);
                int count = messages == null ? 0 : (int) messages.length;
                if (buffer != null) buffer.scroll_offset = buffer.scroll_offset.clamp (0, int.max (0, count - body_height));
                int start = int.max (0, count - body_height - (buffer == null ? 0 : buffer.scroll_offset));
                for (int y = 0; y < body_height; y++) {
                    var row = new Row (width);
                    if (messages != null && start + y < count) {
                        var message = messages.get (start + y);
                        message_hits[y + 1] = message.message_id;
                        bool selected = buffer.message_selection.ids.contains (message.message_id);
                        for (int x = 0; x < message.width; x++) {
                            var cell = message.cells[x];
                            if (selected) cell.style |= Style.SELECTED | Style.MESSAGE;
                            row.put (x, cell);
                        }
                    }
                    frame.set_row (y + 1, row);
                }
                if (info_width > 0) {
                    if (info_rows == null || info_columns != info_width - 2) {
                        info_columns = info_width - 2;
                        info_rows = new Text.plain (info_text).wrap (info_columns, 0, 2000);
                    }
                    for (int y = 1; y <= body_height; y++) {
                        var row = new Row (width);
                        var old = frame.get_row (y);
                        for (int x = 0; x < width; x++) row.put (x, old.cells[x]);
                        int info_start = width - info_width;
                        row.text (info_start, "│", Style.SEPARATOR);
                        if (y == 1) row.text (info_start + 1, info_title, Style.INFO | Style.BOLD, info_width - 1);
                        else if (y - 2 + info_offset < info_rows.length) {
                            var info = info_rows.get (y - 2 + info_offset);
                            for (int x = 0; x < info.width; x++) {
                                var cell = info.cells[x]; cell.style |= Style.INFO;
                                row.put (info_start + 2 + x, cell);
                            }
                        }
                        frame.set_row (y, row);
                    }
                }
                body_dirty = false;
            }
            if (footer_dirty) {
                if (hint_height > 0) {
                    var hint_row = new Row (width);
                    hint_row.text (0, completion_hint, Style.COMPLETION);
                    frame.set_row (height - input_height - 2, hint_row);
                }
                int status_y = height - input_height - 1;
                var row = new Row (width, Style.STATUS);
                string prefix = buffer != null && buffer.scroll_offset > 0 ? "[scroll %d] ".printf (buffer.scroll_offset) : "";
                string footer_status = prefix + status;
                if (close_contacts_on_enter) footer_status = "Contacts · Enter closes this tab";
                else if (contacts_focus) footer_status = "Contacts · " +
                    (contacts.length > 0 ? contacts[selected_contact].name : contacts_filtering ? "No matches" : "empty");
                row.text (1, footer_status, contacts_focus ? Style.STATUS | Style.DIM : Style.STATUS);
                frame.set_row (status_y, row);
                int input_start = int.max (0, cy - input_height + 1);
                for (int y = 0; y < input_height; y++) {
                    row = new Row (width, Style.INPUT);
                    if (selecting_messages) {
                        if (y == 0) {
                            row.text (0, prompt, Style.INPUT | Style.BOLD, prompt_width);
                            row.text (prompt_width, selection_allows_range ? "j/k move · J/K extend · Enter confirm · Esc cancel" :
                                "j/k move · Enter confirm · Esc cancel", Style.INPUT | Style.DIM);
                        }
                        frame.set_row (height - input_height + y, row);
                        continue;
                    }
                    if (y == 0) {
                        if (input_inactive)
                            row.text (0, "[input inactive] · / filter · j/k move · Enter open · ? keys", Style.INPUT | Style.DIM);
                        else
                            row.text (0, prompt, Style.INPUT | Style.BOLD, prompt_width);
                    }
                    if (!input_inactive && input_start + y < input_rows.length) {
                        var input = input_rows.get (input_start + y);
                        for (int x = 0; x < input.width; x++) {
                            var cell = input.cells[x]; cell.style |= Style.INPUT;
                            row.put (x + input_column, cell);
                        }
                        if (y == 0 && attachment_width > 0)
                            row.text (prompt_width, attachment, Style.INPUT | Style.ACCENT | Style.BOLD, attachment_width - 1);
                        if (y == 0 && editor != null && editor.text == "")
                            row.text (input_column, contacts_filtering ? "Filter contacts" : buffer.input_hint, Style.INPUT | Style.DIM);
                    }
                    frame.set_row (height - input_height + y, row);
                }
                frame.cursor_x = int.min (width - 1, cx + input_column);
                frame.cursor_y = height - input_height + cy - input_start;
                footer_dirty = false;
            }
            if (paint_contact_list && contacts_tab_active) paint_contacts ();
            return frame;
        }

        private Row draw_tabs (int width) {
            for (int i = 0; i < tab_hits.length; i++) tab_hits[i] = -1;
            var row = new Row (width, Style.TAB);
            int count = (int) tabs.length;
            if (count == 0) return row;

            var labels = new Text[count];
            var widths = new int[count];
            for (int i = 0; i < count; i++) {
                var tab = tabs.get (i);
                string badge = tab.unread_count > 0 ? " (%d)".printf (tab.unread_count) : "";
                Style style = tab.unread_count > 0 ? Style.UNREAD_TAB | Style.BOLD : Style.TAB;
                if (i == selected_tab) style |= Style.ACTIVE_TAB | Style.BOLD;
                labels[i] = new Text.plain (" %d:%s%s ".printf (i + 1, tab.title.replace ("\n", " "), badge), style);
                foreach (var cell in labels[i].glyphs) widths[i] += cell.width;
            }

            // Expand around the active tab, reserving a column at each hidden edge.
            int first = selected_tab, last = selected_tab, used = widths[selected_tab];
            while (first > 0) {
                int extra = 1 + widths[first - 1];
                int markers = (first > 1 ? 1 : 0) + (last < count - 1 ? 1 : 0);
                if (used + extra + markers > width) break;
                used += extra;
                first--;
            }
            while (last < count - 1) {
                int extra = 1 + widths[last + 1];
                int markers = (first > 0 ? 1 : 0) + (last < count - 2 ? 1 : 0);
                if (used + extra + markers > width) break;
                used += extra;
                last++;
            }

            bool hidden_left = first > 0;
            bool hidden_right = last < count - 1 && (!hidden_left || width > 1);
            if (hidden_left) row.text (0, "«", Style.TAB | Style.BOLD);
            if (hidden_right) row.text (width - 1, "»", Style.TAB | Style.BOLD);
            int x = hidden_left ? 1 : 0;
            int end = hidden_right ? width - 1 : width;
            for (int i = first; i <= last; i++) {
                int start = x;
                foreach (var cell in labels[i].glyphs) {
                    if (x + cell.width > end) break;
                    row.put (x, cell);
                    x += cell.width;
                }
                for (int hit = start; hit < x; hit++) tab_hits[hit] = i;
                x++;
            }
            return row;
        }

        private void paint_accounts () {
            int visible = int.max (1, frame.height - 3);
            first_painted_account = first_painted_account.clamp (int.max (0, selected_account - visible + 1), selected_account);
            frame.cursor_visible = false;
            for (int y = 1; y < frame.height; y++) {
                Row row;
                int index = first_painted_account + y - 2;
                if (y == frame.height - 1) {
                    row = new Row (frame.width, Style.INPUT);
                    row.text (0, account_choices.length > 0 ? "↑/↓ or j/k move · Enter switch · Esc close" : "Esc close", Style.INPUT | Style.DIM);
                } else if (y == 1) {
                    row = new Row (frame.width, Style.CONTACT);
                    row.text (1, "Accounts", Style.INFO | Style.BOLD);
                } else if (index < account_choices.length) {
                    var account = account_choices[index];
                    bool active = account.id == current_account;
                    Style style = active ? Style.ACTIVE_CONTACT | Style.BOLD : Style.CONTACT;
                    if (index == selected_account) style |= Style.SELECTED;
                    row = new Row (frame.width, style);
                    row.text (1, "%s%d  %s".printf (active ? "* " : "  ", account.id, account.address), style);
                } else {
                    row = new Row (frame.width, Style.CONTACT);
                    if (y == 2 && account_choices.length == 0) row.text (1, "No configured accounts", Style.INFO | Style.BOLD);
                }
                frame.set_row (y, row);
            }
        }

        private void paint_contacts () {
            int columns = frame.width;
            int name_start = 0;
            var help_rows = contacts_help_visible ? new Text.plain (CONTACTS_HELP, Style.CONTACT).wrap (columns) : null;
            int help_height = help_rows == null ? 0 : int.min ((int) help_rows.length, body_height);
            int selected_row = contacts.length > 0 ? contact_positions[selected_contact] : 0;
            int top = int.max (0, selected_row - int.max (0, body_height - help_height - 2));
            bool details = columns >= 48;
            int name_width = details ? int.min (36, columns / 3) : columns;
            int preview_start = name_start + name_width + 11;
            for (int y = 1; y <= body_height; y++) {
                if (y <= help_height) {
                    frame.set_row (y, help_rows.get (y - 1));
                    continue;
                }
                var row = new Row (frame.width);
                var old = frame.get_row (y);
                for (int x = 0; x < frame.width; x++) row.put (x, old.cells[x]);
                row.text (0, string.nfill (columns, ' '), Style.CONTACT);
                if (y == help_height + 1) {
                    row.text (name_start, " Contacts" + (contacts_sort == ContactSort.ALPHABETICAL ? " · A–Z" : ""), Style.INFO | Style.BOLD, name_width);
                    if (details) {
                        row.text (name_start + name_width + 1, "Time", Style.INFO | Style.BOLD);
                        row.text (preview_start, "Last message", Style.INFO | Style.BOLD);
                    }
                } else if (contacts.length == 0 && y == help_height + 3) {
                    row.text (2, contacts_filtering && contact_filter.text.strip () != "" ?
                        "No matching conversations" : "No conversations yet", Style.INFO | Style.BOLD);
                } else if (contacts.length == 0 && y == help_height + 4 && !contacts_filtering) {
                    row.text (2, "Use /invite self to share your link.", Style.CONTACT | Style.PREVIEW);
                } else if (top + y - help_height - 2 < contact_rows.length) {
                    int index = contact_rows[top + y - help_height - 2];
                    if (index < 0) {
                        string[] headings = { "Pinned", "Private chats", "Group chats", "Other chats" };
                        row.text (name_start, " " + headings[-index - 1], Style.INFO | Style.BOLD, columns);
                        frame.set_row (y, row);
                        continue;
                    }
                    contact_hits[y] = index;
                    var contact = contacts[index];
                    Style style = tab_open (contact.id) ? Style.OPEN_CONTACT : Style.CONTACT;
                    if (active_buffer != null && active_buffer.id == contact.id) style |= Style.ACTIVE_CONTACT | Style.BOLD;
                    if (contacts_focus && index == selected_contact) style |= Style.SELECTED;
                    if (contact.unread_count > 0) style |= Style.BOLD;
                    row.text (name_start, string.nfill (columns, ' '), style, columns);
                    // Reserve columns for unread (1+1 space) and pin (2+1 space),
                    // including when either marker is absent.
                    row.text (name_start, contact.unread_count > 0 ? "●" : " ", style, 1);
                    row.text (name_start + 2, contact.pinned ? "📌" : "  ", style, 2);
                    row.text (name_start + 5, contact.name +
                        (contact.status == "" ? "" : " " + contact.status), style, int.max (0, name_width - 5));
                    if (details) {
                        row.text (name_start + name_width + 1, contact.time, style | Style.PREVIEW, 8);
                        row.text (preview_start, contact.preview, style | Style.PREVIEW, columns - (preview_start - name_start));
                    }
                }
                frame.set_row (y, row);
            }
        }
    }
}
