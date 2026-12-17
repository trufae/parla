namespace Dc.MessageKeyComparison {
    internal string[] read_fingerprints (string info) {
        if (info.length > 65536) return {};
        // Core uses both "Name (address):" and "Name:" headers. Only the
        // colon and line break are stable. Count all complete OpenPGP v4/v6
        // blocks so an extra fingerprint in a display name fails closed.
        string line = "[0-9A-Fa-f]{4}(?: [0-9A-Fa-f]{4}){4}";
        try {
            var pattern = new Regex (":\n(" + line + "\n" + line + "(?:\n" + line +
                "\n[0-9A-Fa-f]{4})?)(?=\n\n|\n?\\z)");
            MatchInfo match;
            pattern.match (info, 0, out match);
            string[] fingerprints = {};
            while (match.matches ()) {
                if (fingerprints.length == 2) return {};
                fingerprints += match.fetch (1).up ();
                match.next ();
            }
            if (fingerprints.length == 2 && fingerprints[0] != fingerprints[1])
                return fingerprints;
        } catch (RegexError e) {}
        return {};
    }

    internal string emoji_code (string first_fingerprint, string second_fingerprint) {
        string first = first_fingerprint.replace (" ", "").replace ("\n", "");
        string second = second_fingerprint.replace (" ", "").replace ("\n", "");
        if (GLib.strcmp (first, second) > 0) {
            string swap = first;
            first = second;
            second = swap;
        }

        string pair = "Parla message key comparison v1\n" + first + "\n" + second;
        return VerificationCode.from_text (pair, 5);
    }

    internal async void show (Gtk.Widget parent, RpcClient rpc, int account, int contact_id) {
        var dialog = new Adw.AlertDialog (_("Compare Message Keys"), _("Loading encryption keys…"));
        dialog.add_response ("close", _("Close"));
        dialog.close_response = "close";
        var cancel = new Cancellable ();
        dialog.closed.connect (() => cancel.cancel ());
        dialog.present (parent);

        string[] fingerprints = {};
        try {
            var contact = yield rpc.get_contact_for (account, contact_id, cancel);
            // Core 2.71 removed e2eeAvail. Honor an explicit false from
            // older versions and always require two distinct fingerprints.
            if (contact != null && (!contact.has_member ("e2eeAvail")
                    || json_bool (contact, "e2eeAvail"))) {
                var info = yield rpc.get_contact_encryption_info (account, contact_id, cancel);
                if (info != null) fingerprints = read_fingerprints (info);
            }
        } catch (Error e) {}
        if (cancel.is_cancelled ()) return;
        if (fingerprints.length == 0) {
            dialog.body = _("Parla could not load both message key fingerprints for this chat.");
            return;
        }

        dialog.body = _("Ask your contact to open Compare Message Keys for this chat. In person or over a separate trusted channel, check that all ten emojis match in order.");
        var code = new Gtk.Label (emoji_code (fingerprints[0], fingerprints[1]));
        code.add_css_class ("title-1");
        code.justify = Gtk.Justification.CENTER;
        code.selectable = true;
        var full = new Gtk.Label (string.joinv ("\n\n", fingerprints));
        full.add_css_class ("monospace");
        full.selectable = true;
        full.halign = Gtk.Align.START;
        var expander = new Gtk.Expander (_("Full fingerprints"));
        expander.child = full;
        var details = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
        details.append (code);
        details.append (expander);
        dialog.extra_child = details;
    }
}
