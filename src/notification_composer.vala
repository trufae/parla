namespace Dc {

    // One lazy read per IncomingMsg event. The chat and mention check may
    // overlap, and the banner can arrive later after notification batching.
    internal class IncomingMessage : Object {
        private RpcClient rpc;
        private int account_id;
        private int message_id;
        private bool started;
        private bool finished;
        private Message? message;
        private signal void completed ();

        public IncomingMessage (RpcClient rpc, int account_id, int message_id) {
            this.rpc = rpc;
            this.account_id = account_id;
            this.message_id = message_id;
        }

        public async Message? read () {
            if (!started) {
                started = true;
                try {
                    message = yield rpc.fetch_message_for (account_id, message_id);
                } catch (Error e) {
                    debug ("Incoming message: %s", e.message);
                }
                finished = true;
                completed ();
            } else if (!finished) {
                ulong handler = completed.connect (() => { read.callback (); });
                yield;
                disconnect (handler);
            }
            return message;
        }
    }

    /* A new message or reaction waiting to be shown as a banner. */
    public class PendingNotification {
        internal IncomingMessage? incoming;
        public int acct_id;
        public int chat_id;
        public int msg_id;
        public int contact_id;   /* reaction sender, 0 for a message */
        public string? reaction; /* reaction emoji, null for a message */
        public bool withdrawn;   /* deleted or read before its banner went out */
    }

    /* Turns a batch of new messages and reactions into banners.
       Behavioral contract: docs/notifications.md */
    public class NotificationComposer : Object {
        private SettingsManager settings;

        public signal void banner (int acct_id, int chat_id, string title,
                                   string body, int[] msg_ids);

        public NotificationComposer (SettingsManager settings) {
            this.settings = settings;
        }

        public async void compose (RpcClient rpc, int acct_id,
                                   GenericArray<PendingNotification> batch) {
            var items = surviving (batch);
            string? prefix = null;
            while (items.length > 0) {
                int[] chat_ids = {};
                int messages = 0;
                foreach (unowned var item in items) {
                    if (item.reaction == null) messages++;
                    if (!has_int (chat_ids, item.chat_id)) chat_ids += item.chat_id;
                }

                /* A mailbox catch-up across many chats gets one profile-wide banner. */
                if (chat_ids.length > 3) {
                    if (prefix == null && settings.show_notification_contents)
                        prefix = yield background_account_prefix (rpc, acct_id);
                    if (has_withdrawn (items)) {
                        items = surviving (items);
                        continue;
                    }
                    string title = settings.show_notification_contents
                        ? (prefix ?? "") + ngettext ("%d new message", "%d new messages", messages)
                            .printf (messages)
                        : _("New message");
                    string body = ngettext ("In %d chat", "In %d chats", chat_ids.length)
                        .printf (chat_ids.length);
                    send (acct_id, 0, title, body, items);
                    return;
                }

                foreach (int chat_id in chat_ids) {
                    var group = new GenericArray<PendingNotification> ();
                    foreach (var item in items) {
                        if (item.chat_id == chat_id) group.add (item);
                    }
                    yield compose_chat (rpc, acct_id, chat_id, group, prefix);
                }
                return;
            }
        }

        private async void compose_chat (RpcClient rpc, int acct_id, int chat_id,
                                         GenericArray<PendingNotification> batch,
                                         string? account_prefix) {
            string? prefix = account_prefix;
            var group = surviving (batch);
            if (group.length == 0) return;
            string? chat_name = null;
            try {
                var chat_obj = yield rpc.get_full_chat_by_id_for (acct_id, chat_id);
                if (chat_obj != null) {
                    /* Core emits IncomingMsg for muted chats too; official
                       clients drop those at notification time (mentions in
                       them are covered by the mention notification). */
                    if (json_bool (chat_obj, "isMuted")) return;
                    chat_name = json_str (chat_obj, "name");
                }
            } catch (Error e) { /* compose without chat info */ }

            PendingNotification? described_item = null;
            Message? message = null;
            string reactor = "";
            while (group.length > 0) {
                int messages = 0;
                PendingNotification? msg_item = null;
                foreach (var item in group) {
                    if (item.reaction == null) {
                        messages++;
                        msg_item = item;
                    }
                }

                bool show = settings.show_notification_contents;
                string generic = messages == 0 ? _("New reaction") : _("New message");
                string title = chat_name ?? generic;
                string body = generic;
                if (messages > 1) {
                    body = ngettext ("%d new message", "%d new messages", messages)
                        .printf (messages);
                } else if (show) {
                    // For a reaction-only batch the latest reaction supplies the details.
                    var item = msg_item ?? group.get (group.length - 1);
                    if (item != described_item) {
                        described_item = item;
                        message = null;
                        reactor = "";
                        try {
                            if (messages == 1) {
                                message = item.incoming != null
                                    ? yield item.incoming.read ()
                                    : yield rpc.fetch_message_for (acct_id, item.msg_id);
                            } else {
                                var contact = yield rpc.get_contact_for (acct_id, item.contact_id);
                                reactor = contact != null ? json_str (contact, "displayName") ?? "" : "";
                            }
                        } catch (Error e) { /* keep the generic details */ }
                    }
                    if (messages == 1 && message != null) {
                        string sender = message.sender_name ?? message.sender_address ?? title;
                        title = (chat_name != null && chat_name.length > 0 && chat_name != sender)
                            ? "%s (%s)".printf (sender, chat_name) : sender;
                        body = (message.text != null && message.text.length > 0)
                            ? message.text
                            : (message.file_name != null && message.file_name.length > 0)
                            ? message.file_name : generic;
                    } else if (messages == 0) {
                        body = reactor.length > 0
                            ? _("%s reacted %s").printf (reactor, item.reaction)
                            : _("Reacted %s").printf (item.reaction);
                    }
                }

                if (show && prefix == null)
                    prefix = yield background_account_prefix (rpc, acct_id);
                if (has_withdrawn (group)) {
                    group = surviving (group);
                    continue;
                }

                if (show && settings.show_notification_contents) {
                    title = (prefix ?? "") + title;
                } else {
                    title = generic;
                    if (messages <= 1) body = generic;
                }
                send (acct_id, chat_id, title, body, group);
                return;
            }
        }

        private void send (int acct_id, int chat_id, string title, string body,
                           GenericArray<PendingNotification> items) {
            if (!settings.notifications_enabled) return;
            int[] ids = {};
            foreach (unowned var item in items) ids += item.msg_id;
            banner (acct_id, chat_id, title, body, ids);
        }

        /* Tag notifications from background accounts so the user can tell
           which profile they belong to. */
        private async string background_account_prefix (RpcClient rpc, int acct_id) {
            if (acct_id == rpc.account_id) return "";
            try {
                string? name = yield rpc.get_config ("displayname", acct_id);
                if (name == null || name.length == 0)
                    name = yield rpc.get_account_address (acct_id);
                if (name != null && name.length > 0)
                    return "[%s] ".printf (name);
            } catch (Error e) { /* fall back to the plain title */ }
            return "";
        }

        private static GenericArray<PendingNotification> surviving (
                GenericArray<PendingNotification> items) {
            var live = new GenericArray<PendingNotification> ();
            foreach (var item in items) {
                if (!item.withdrawn) live.add (item);
            }
            return live;
        }

        private static bool has_withdrawn (GenericArray<PendingNotification> items) {
            foreach (unowned var item in items) {
                if (item.withdrawn) return true;
            }
            return false;
        }

        private static bool has_int (int[] haystack, int needle) {
            foreach (int x in haystack) {
                if (x == needle) return true;
            }
            return false;
        }
    }
}
