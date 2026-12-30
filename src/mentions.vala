namespace Dc {

    /**
     * A person that can be mentioned. Used both for the composer autocomplete
     * (members of the current chat) and for resolving mention tokens found in
     * message text (via the roster's address book).
     */
    public class MentionMember : Object {
        public string display_name { get; set; default = ""; }
        public string address { get; set; default = ""; }
        public int contact_id { get; set; default = 0; }
        /* True when this member is the local user (Delta Chat contact id 1). */
        public bool is_self { get; set; default = false; }
        public string? avatar_path { get; set; default = null; }

        public MentionMember (int contact_id, string display_name,
                              string address, bool is_self = false,
                              string? avatar_path = null) {
            this.contact_id = contact_id;
            this.display_name = display_name;
            this.address = address;
            this.is_self = is_self;
            this.avatar_path = avatar_path;
        }
    }

    /**
     * A single resolved mention token located inside message text.
     * Byte offsets index into the raw (unescaped) text.
     */
    public class MentionSpan : Object {
        public int start;      /* byte offset of the leading '@' */
        public int end;        /* byte offset just past the token */
        public string href;    /* "parla-mention:cid=N" or "parla-mention:addr=x" */
        public bool is_self;
        public string display;  /* text to show, without leading '@' */
    }

    /**
     * Mentions are a Parla-only convention layered on plain message text (Delta
     * Chat core has no mention feature). Two token forms are recognized, both
     * only at a word boundary (start of text or after whitespace):
     *
     *   @Display Name          — matched against the chat's member names
     *   @localpart@domain      — matched against known contact addresses
     *
     * A name may contain spaces, so name matching is a longest-prefix match
     * against the roster. Address matching resolves against every known contact
     * (the portable form other clients can resolve if they have the contact).
     * Unresolved tokens are left as plain text.
     */
    public class MentionRoster : Object {

        /* Members of the current chat, for the composer autocomplete. */
        public GenericArray<MentionMember> members =
            new GenericArray<MentionMember> ();

        private HashTable<int, MentionMember> by_id =
            new HashTable<int, MentionMember> (direct_hash, direct_equal);

        /* address(down) -> member, for resolving address mentions. Covers the
           chat members plus the account-wide contact address book. */
        private HashTable<string, MentionMember> by_address =
            new HashTable<string, MentionMember> (str_hash, str_equal);

        /* Member display names sorted longest-first, for name matching. */
        private GenericArray<MentionMember>? name_sorted = null;

        /* Down-cased self identifiers (display name + own transport addresses)
           used to flag self-mentions. */
        private GenericArray<string> self_keys = new GenericArray<string> ();

        /* The member that is the local user, when the chat has one. Its
           display name is what self-mentions render as, whichever token form
           the sender used. */
        private MentionMember? self_member = null;

        public void add_member (MentionMember m) {
            members.add (m);
            if (!by_id.contains (m.contact_id)) by_id[m.contact_id] = m;
            register_address (m);
            name_sorted = null;
        }

        /* Register an address without adding a composer-visible member. Used to
           feed the account-wide contact address book for resolution only. */
        public void register_address (MentionMember m) {
            if (m.is_self && self_member == null) self_member = m;
            if (m.address.length > 0) {
                by_address.insert (m.address.down (), m);
            }
        }

        public void add_self_key (string key) {
            string k = key.strip ().down ();
            if (k.length == 0) return;
            for (int i = 0; i < self_keys.length; i++) {
                if (self_keys[i] == k) return;
            }
            self_keys.add (k);
        }

        public bool has_members () {
            return members.length > 0;
        }

        public MentionMember? lookup_contact (int contact_id) {
            return by_id.lookup (contact_id);
        }

        private bool key_is_self (string down_value) {
            for (int i = 0; i < self_keys.length; i++) {
                if (self_keys[i] == down_value) return true;
            }
            return false;
        }

        private GenericArray<MentionMember> names_longest_first () {
            if (name_sorted != null) return name_sorted;
            name_sorted = new GenericArray<MentionMember> ();
            for (int i = 0; i < members.length; i++) {
                if (members[i].display_name.strip ().length > 0) {
                    name_sorted.add (members[i]);
                }
            }
            name_sorted.sort ((a, b) => {
                return (int) b.display_name.length - (int) a.display_name.length;
            });
            return name_sorted;
        }

        /**
         * Try to resolve a mention starting at the '@' at byte offset `at` in
         * `raw`. Returns the span (with token length) or null if nothing
         * resolves. Assumes the caller already checked the word boundary before
         * the '@'.
         */
        public MentionSpan? resolve_at (string raw, int at) {
            /* rest = text right after the '@' */
            int after = at + 1;
            if (after > raw.length) return null;
            string rest = raw.substring (after);

            /* Prefer an address interpretation when the token looks like an
               email — that is the portable form. */
            var span = resolve_address (raw, at, rest);
            if (span != null) return span;
            span = resolve_name (raw, at, rest);
            if (span != null) return span;
            /* Nothing in the roster matched: the token may still be one of the
               local user's own identifiers, e.g. a display name this chat's
               member list does not carry (the self contact is named "Me" by
               core) or a name the account used earlier. */
            return resolve_self_name (raw, at, rest);
        }

        /* Display name to show for a mention of the local user, whichever
           token form the sender typed. */
        private string self_display (string fallback) {
            if (self_member != null && self_member.display_name.length > 0)
                return self_member.display_name;
            return fallback;
        }

        private MentionSpan? resolve_address (string raw, int at, string rest) {
            /* Read localpart@domain: a run of address characters containing an
               '@'. Stop at whitespace; trim trailing punctuation. */
            int len = 0;
            bool seen_at = false;
            unichar c;
            int idx = 0;
            while (rest.get_next_char (ref idx, out c)) {
                if (c.isspace ()) break;
                if (c == '@') seen_at = true;
                len = idx;
            }
            if (!seen_at || len == 0) return null;

            string candidate = rest.substring (0, len);
            candidate = trim_trailing_punct (candidate);
            if (candidate.length == 0 || !candidate.contains ("@")) return null;

            var member = by_address.lookup (candidate.down ());
            if (member == null) return null;

            var span = new MentionSpan ();
            span.start = at;
            span.end = at + 1 + candidate.length;
            span.is_self = member.is_self || key_is_self (candidate.down ());
            span.display = span.is_self
                ? self_display (member.display_name.length > 0
                    ? member.display_name : candidate)
                : (member.display_name.length > 0
                    ? member.display_name : candidate);
            span.href = "parla-mention:cid=%d".printf (member.contact_id);
            return span;
        }

        private MentionSpan? resolve_name (string raw, int at, string rest) {
            var candidates = names_longest_first ();
            string rest_down = rest.down ();
            for (int i = 0; i < candidates.length; i++) {
                string name = candidates[i].display_name;
                if (!rest_down.has_prefix (name.down ())) continue;
                /* The char right after the name must be a boundary so "@Ann"
                   does not match a member named "Anna" mid-name. */
                int name_len = name.length;
                if (!boundary_after (rest, name_len)) continue;

                var m = candidates[i];
                var span = new MentionSpan ();
                span.start = at;
                span.end = at + 1 + name_len;
                span.is_self = m.is_self || key_is_self (name.down ());
                span.display = m.display_name;
                span.href = "parla-mention:cid=%d".printf (m.contact_id);
                return span;
            }
            return null;
        }

        /* Match `rest` against the account's own identifiers (display name and
           transport addresses). Resolves to the self contact so a mention
           written by another client — which knows the account only by its
           configured name — is still recognized and rendered like any other. */
        private MentionSpan? resolve_self_name (string raw, int at, string rest) {
            string rest_down = rest.down ();
            int best = 0;
            for (int i = 0; i < self_keys.length; i++) {
                string key = self_keys[i];
                if (key.length == 0 || key.length > rest.length) continue;
                if (key.length <= best) continue;
                if (!rest_down.has_prefix (key)) continue;
                if (!boundary_after (rest, key.length)) continue;
                best = key.length;
            }
            if (best == 0) return null;

            var span = new MentionSpan ();
            span.start = at;
            span.end = at + 1 + best;
            span.is_self = true;
            span.display = self_display (rest.substring (0, best));
            span.href = "parla-mention:cid=%d".printf (
                self_member != null ? self_member.contact_id : 1);
            return span;
        }

        /* True when position `pos` (byte offset) in `s` ends the token: end of
           string, or a character that cannot continue a name follows.

           A joiner ('-', '.', '+') only ends the token when nothing word-like
           comes after it, so "@pancake-dcg" is not truncated to a member named
           "pancake" while "@Alice." at the end of a sentence still matches. */
        public static bool boundary_after (string s, int pos) {
            if (pos >= s.length) return true;
            unichar c;
            int idx = pos;
            if (!s.get_next_char (ref idx, out c)) return true;
            if (c.isalnum () || c == '_') return false;
            if (!is_name_joiner (c)) return true;

            unichar next;
            int after = idx;
            if (!s.get_next_char (ref after, out next)) return true;
            return !(next.isalnum () || next == '_' || is_name_joiner (next));
        }

        private static bool is_name_joiner (unichar c) {
            return c == '-' || c == '.' || c == '+';
        }

        private static string trim_trailing_punct (string s) {
            string result = s;
            while (result.length > 0) {
                char last = result[result.length - 1];
                if (last == '.' || last == ',' || last == ';' || last == ':'
                    || last == '!' || last == '?' || last == ')' || last == ']'
                    || last == '}' || last == '"' || last == '\'' || last == '>') {
                    result = result.substring (0, result.length - 1);
                } else {
                    break;
                }
            }
            return result;
        }
    }

    public class Mentions {

        /* Adwaita's default accent, used until the app reports its own. */
        private const string DEFAULT_ACCENT = "#3584e4";
        private static string? accent_override = null;

        /* Accent colour for the inline mention chip. Pango markup cannot
           reference CSS colours, so Application.apply_accent_color pushes the
           configured accent in here; an empty value restores the default. */
        public static void set_accent (string? hex) {
            accent_override = (hex != null && hex.length > 0) ? hex : null;
        }

        private static string accent () {
            return accent_override ?? DEFAULT_ACCENT;
        }

        /* Delimiter wrapped around a mention placeholder while the text passes
           through Markdown.format. U+FFFC (OBJECT REPLACEMENT CHARACTER), here
           as its UTF-8 bytes, is chosen because Markup.escape_text passes it
           through verbatim (unlike control chars, which it turns into numeric
           entities) and no markdown rule treats it specially. */
        private const string SENTINEL = "\xEF\xBF\xBC";

        /**
         * Locate every resolvable mention in `raw`, in order. Only tokens that
         * begin at the start of the text or right after whitespace are
         * considered.
         */
        public static GenericArray<MentionSpan> find_mentions (string raw,
                                                               MentionRoster roster) {
            var spans = new GenericArray<MentionSpan> ();
            int i = 0;
            unichar c;
            bool prev_is_boundary = true; /* start of text is a boundary */

            while (true) {
                int at = i;
                if (!raw.get_next_char (ref i, out c)) break;

                if (c == '@' && prev_is_boundary) {
                    var span = roster.resolve_at (raw, at);
                    if (span != null) {
                        spans.add (span);
                        /* Continue scanning after the token. */
                        i = span.end;
                        prev_is_boundary = false;
                        continue;
                    }
                }
                prev_is_boundary = c.isspace ();
            }
            return spans;
        }

        /**
         * Render message body text to Pango markup with mentions turned into
         * clickable links. Mentions are protected with markdown-inert sentinels
         * so the existing Markdown.format pipeline (escaping, bold/italic,
         * tables, URL linkify) never touches them, then substituted back in.
         */
        public static string render_markup (string raw, MentionRoster? roster) {
            if (roster == null) return Markdown.format (raw);

            var spans = find_mentions (raw, roster);
            if (spans.length == 0) return Markdown.format (raw);

            var protected_text = new StringBuilder ();
            var anchors = new GenericArray<string> ();
            int cursor = 0;
            for (int s = 0; s < spans.length; s++) {
                var span = spans[s];
                if (span.start > cursor) {
                    protected_text.append (raw.substring (cursor, span.start - cursor));
                }
                int idx = anchors.length;
                anchors.add (anchor_markup (span));
                protected_text.append (SENTINEL);
                protected_text.append (idx.to_string ());
                protected_text.append (SENTINEL);
                cursor = span.end;
            }
            if (cursor < raw.length) {
                protected_text.append (raw.substring (cursor));
            }

            string markup = Markdown.format (protected_text.str);
            for (int a = 0; a < anchors.length; a++) {
                markup = markup.replace (
                    SENTINEL + a.to_string () + SENTINEL, anchors[a]);
            }
            return markup;
        }

        /* Every mention renders the same way — a bold link — so a mention of
           the local user is not styled differently from a mention of anyone
           else. Self-mentions add a translucent accent chip; the alpha keeps
           the label's own foreground readable in light and dark themes. */
        private static string anchor_markup (MentionSpan span) {
            string href = Markup.escape_text (span.href);
            string label = Markup.escape_text ("@" + span.display);
            if (span.is_self) {
                return ("<a href=\"%s\"><span background=\"%s\" " +
                        "bgalpha=\"35%%\"><b>%s</b></span></a>")
                    .printf (href, Markup.escape_text (accent ()), label);
            }
            return "<a href=\"%s\"><b>%s</b></a>".printf (href, label);
        }

        /**
         * True when `raw` contains a mention of the local user that `roster`
         * can resolve. Used to tint the bubble of a message that mentions you.
         */
        public static bool has_self_mention (string? raw, MentionRoster? roster) {
            if (raw == null || raw.length == 0 || roster == null) return false;
            var spans = find_mentions (raw, roster);
            for (int i = 0; i < spans.length; i++) {
                if (spans[i].is_self) return true;
            }
            return false;
        }

        /**
         * True when `text` mentions the local user. `self_keys` are down-cased
         * identifiers (display name and/or transport addresses). Independent of
         * a roster so it can run on notifications for any account.
         */
        public static bool mentions_self (string? text, string[] self_keys) {
            if (text == null || text.length == 0 || self_keys.length == 0)
                return false;

            int i = 0;
            unichar c;
            bool prev_is_boundary = true;
            while (true) {
                int at = i;
                if (!text.get_next_char (ref i, out c)) break;
                if (c == '@' && prev_is_boundary) {
                    if (matches_self_key_at (text, at + 1, self_keys)) return true;
                }
                prev_is_boundary = c.isspace ();
            }
            return false;
        }

        private static bool matches_self_key_at (string text, int after,
                                                 string[] self_keys) {
            if (after > text.length) return false;
            string rest = text.substring (after).down ();
            foreach (string key in self_keys) {
                if (key.length == 0) continue;
                if (!rest.has_prefix (key)) continue;
                int end = key.length;
                if (end >= rest.length) return true;
                unichar c;
                int idx = end;
                if (!rest.get_next_char (ref idx, out c)) return true;
                /* Addresses end at whitespace; names end at a non-word char. */
                if (key.contains ("@")) {
                    if (c.isspace () || is_addr_terminator (c)) return true;
                } else if (MentionRoster.boundary_after (rest, end)) {
                    return true;
                }
            }
            return false;
        }

        private static bool is_addr_terminator (unichar c) {
            return c == ',' || c == ';' || c == ':' || c == '!' || c == '?'
                || c == ')' || c == ']' || c == '}' || c == '"' || c == '\'';
        }
    }
}
