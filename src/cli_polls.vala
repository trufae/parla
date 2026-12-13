using Dc;

/* Shared command syntax and plain-text rendering for the TUI and stdio REPL. */
internal class CliPoll {
    public static PollDraft draft (string input) throws Error {
        var d = new PollDraft ();
        string rest = input.strip ();
        while (rest.has_prefix ("--")) {
            string[] parts = rest.split (" ", 2);
            if (parts[0] == "--public") d.anonymous = false;
            else if (parts[0] == "--multi") d.multiple = true;
            else if (parts[0].has_prefix ("--quiz=")) {
                d.quiz = true;
                d.correct = positive_id (parts[0].substring (7)) - 1;
            } else throw new IOError.INVALID_ARGUMENT ("Unknown poll option: " + parts[0]);
            rest = parts.length > 1 ? parts[1].strip () : "";
        }
        var fields = rest.split ("|");
        if (fields.length < 3 || fields.length > PollDraft.MAX_OPTIONS + 1)
            throw new IOError.INVALID_ARGUMENT ("Enter a question and 2–10 options separated by |");
        d.question = fields[0].strip ();
        for (int i = 1; i < fields.length; i++) d.options += fields[i].strip ();
        if ((d.multiple && d.quiz) || !d.valid ())
            throw new IOError.INVALID_ARGUMENT ("Use nonempty options and either --multi or --quiz=N with a valid answer");
        return d;
    }

    /* Keep an option on one line, including in the raw stdio frontend. */
    private static string plain (string value) {
        var text = new StringBuilder ();
        int pos = 0;
        unichar ch;
        while (value.get_next_char (ref pos, out ch))
            text.append_unichar (ch.iscntrl () ? ' ' : ch);
        return text.str;
    }

    public static string describe (PollSession session, int id, bool tui) {
        var p = session.state;
        int mine = p.selection (session.voter);
        bool results = p.closed || mine != 0;
        var text = new StringBuilder ();
        text.append_printf ("[%s #%d · %s%s] %s", p.quiz ? "Quiz" : "Poll", id,
            p.anonymous ? "anonymous" : "public", p.multiple ? " · multiple" : "", plain (p.question));
        for (int i = 0; i < p.options.length; i++) {
            bool chosen = (mine & (1 << i)) != 0;
            text.append_printf ("\n  [%s] %d. %s", chosen ? "x" : " ", i + 1, plain (p.options[i]));
            if (results) {
                uint count = p.count (i);
                int percent = p.total == 0 ? 0 : (int) (100.0 * count / p.total + 0.5);
                text.append_printf ("  %d%%", percent);
                if (p.quiz && p.correct == i) text.append (" (correct)");
                if (!p.anonymous && count > 0) text.append (" · " + plain (string.joinv (", ", p.voters (i))));
            }
        }
        if (results && p.explanation != "") text.append ("\n  " + plain (p.explanation));
        text.append_printf ("\n  %s%u %s", p.closed ? "Final results · " : "", p.total,
            p.quiz ? (p.total == 1 ? "answer" : "answers") : (p.total == 1 ? "vote" : "votes"));
        if (!results) text.append_printf (" · %svote %s%d %s", tui ? "/" : "", tui ? "#" : "", id,
            p.multiple ? "1,2" : "1");
        else if (!p.closed && !p.quiz)
            text.append_printf (" · %sunvote %s%d", tui ? "/" : "", tui ? "#" : "", id);
        return text.str;
    }

    public static async PollSession? load (RpcClient rpc, int account, Message msg,
                                           HashTable<int, PollSession?>? cache = null) throws Error {
        if (!msg.is_webxdc () || !msg.has_local_file || msg.download_state != "Done") return null;
        PollSession? session;
        if (cache != null && cache.contains (msg.id)) session = cache[msg.id];
        else {
            session = yield PollSession.lookup (rpc, account, msg.id);
            if (cache != null) cache[msg.id] = session;
        }
        if (session == null) return null;
        if (!session.state.closed) yield session.fetch_updates ();
        return session.state.ready ? session : null;
    }

    public static async string action (RpcClient rpc, int account, int chat_id, string cmd,
                                       int id, string arg, string? display_name = null) throws Error {
        var msg = yield rpc.fetch_message_for (account, id);
        if (msg == null || msg.id != id || (chat_id > 0 && msg.chat_id != chat_id))
            throw new IOError.NOT_FOUND ("Poll message not found in this conversation");
        var session = yield load (rpc, account, msg);
        if (session == null) throw new IOError.INVALID_ARGUMENT ("Not a downloaded Digues poll");
        var p = session.state;
        if (p.closed) throw new IOError.CLOSED ("This poll is closed");
        string? update;
        if (cmd == "closepoll") {
            if (arg != "confirm") throw new IOError.INVALID_ARGUMENT ("Append confirm to close this poll permanently");
            update = p.close_update (session.self_addr, session.sender);
            if (update == null) throw new IOError.PERMISSION_DENIED ("Only the creator can close this poll");
        } else if (cmd == "unvote") {
            if (arg != "") throw new IOError.INVALID_ARGUMENT ("Unvote takes only the message ID");
            update = p.retract_update (session.voter);
            if (update == null) throw new IOError.INVALID_ARGUMENT ("No retractable vote in this poll");
        } else {
            int mask = 0;
            foreach (string value in arg.replace (",", " ").split (" ")) {
                if (value == "") continue;
                int n = positive_id (value);
                if (n > p.options.length) throw new IOError.INVALID_ARGUMENT ("Option number out of range");
                mask |= 1 << (n - 1);
            }
            if (p.selection (session.voter) != 0)
                throw new IOError.INVALID_ARGUMENT (p.quiz ? "Quiz answers are final" : "Retract your vote first");
            if (!p.anonymous && display_name == null)
                display_name = yield rpc.get_config ("displayname", account);
            update = p.vote_update (session.voter, display_name, mask);
            if (update == null) throw new IOError.INVALID_ARGUMENT (p.multiple
                ? "Choose one or more options" : "Choose exactly one option");
        }
        yield session.submit (update);
        return describe (session, id, chat_id > 0);
    }
}
