namespace Dc {

    [DBus (name = "org.freedesktop.Notifications")]
    private interface DesktopNotificationServer : Object {
        public abstract string[] get_capabilities () throws GLib.Error;
    }

    public class EventHandler : Object {

        private RpcClient rpc;
        private unowned GLib.Application? app = null;
        private bool _listening = false;
        private uint chats_reload_timer = 0;
        private uint messages_reload_timer = 0;
        private uint connectivity_timer = 0;
        private bool connectivity_loading = false;
        private bool connectivity_pending = false;
        private int connectivity_account = 0;
        private int connectivity = 0;
        /* -1 means the notification server has not been queried yet. */
        private int notification_actions_supported = -1;

        private class NotificationMessages {
            public int account_id;
            public int[] ids;

            public NotificationMessages (int account_id, int[] ids) {
                this.account_id = account_id;
                this.ids = ids;
            }
        }
        private HashTable<string, NotificationMessages> notification_messages =
            new HashTable<string, NotificationMessages> (str_hash, str_equal);

        public int active_chat_id { get; set; default = 0; }
        public bool syncing {
            get { return connectivity_account == rpc.account_id && connectivity == 3000; }
        }

        public signal void call_event (int acct_id, Json.Object event);
        public signal void connectivity_changed (int state);
        public signal void chats_reload_fired ();
        public signal void messages_reload_fired ();
        public signal void incoming_msg_received (int acct_id, int chat_id, int msg_id);
        public signal void incoming_reaction_received (int acct_id, int chat_id,
                                                       int msg_id, int contact_id,
                                                       string reaction);
        public signal void notification_message_deleted (int acct_id, int msg_id);
        public signal void notification_chat_noticed (int acct_id, int chat_id);
        public signal void message_read_count_changed (int acct_id, int chat_id, int msg_id);
        public signal void chat_messages_changed (int acct_id, int chat_id);
        public signal void chat_modified (int acct_id, int chat_id);
        public signal void chat_ephemeral_timer_changed (int acct_id, int chat_id, int64 timer);
        public signal void account_unread_changed (int acct_id);
        public signal void contacts_changed (int acct_id);
        public signal void transports_changed (int acct_id);
        public signal void imex_progress (int context_id, int progress);
        public signal void configure_progress (int context_id, int progress,
                                                string? comment);

        public EventHandler (RpcClient rpc) {
            this.rpc = rpc;
        }

        public void set_app (GLib.Application a) { this.app = a; }

        public bool is_listening { get { return _listening; } }

        public async void start () {
            if (_listening) return;
            _listening = true;

            while (rpc.is_connected) {
                try {
                    var ev = yield rpc.get_next_event ();
                    if (ev == null) continue;

                    int ctx = (int) ev.get_int_member ("contextId");

                    var event = ev.get_object_member ("event");
                    if (event == null) continue;

                    string kind = event.get_string_member ("kind");

                    if (kind == "ChatEphemeralTimerModified") {
                        chat_ephemeral_timer_changed (ctx,
                            (int) json_int (event, "chatId"), json_int (event, "timer"));
                        continue;
                    }

                    if (kind == "ConnectivityChanged") {
                        if (ctx == rpc.account_id) refresh_connectivity ();
                        continue;
                    }

                    switch (kind) {
                    case "IncomingCall":
                    case "IncomingCallAccepted":
                    case "OutgoingCallAccepted":
                    case "CallEnded":
                        call_event (ctx, event);
                        continue;
                    case "MsgFailed":
                        call_event (ctx, event);
                        break;
                    }

                    // App windows can outlive a profile switch.
                    if (kind == "WebxdcRealtimeData"
                            || kind == "WebxdcRealtimeAdvertisementReceived") {
                        Webxdc.RealtimeSession.route_event (rpc, ctx, kind, event);
                        continue;
                    }
                    Webxdc.card_event (rpc, ctx, kind, event);
                    if (Webxdc.handle_event (rpc, ctx, kind, event)) continue;

                    if (kind == "TransportsModified") {
                        transports_changed (ctx);
                        continue;
                    }

                    /* ImexProgress / ConfigureProgress can come from a
                       non-current account during account creation. */
                    if (kind == "ImexProgress") {
                        int progress = (int) event.get_int_member ("progress");
                        imex_progress (ctx, progress);
                        continue;
                    }
                    if (kind == "ConfigureProgress") {
                        int progress = (int) event.get_int_member ("progress");
                        string? comment = json_str (event, "comment");
                        configure_progress (ctx, progress, comment);
                        continue;
                    }

                    if (kind == "IncomingMsgBunch") {
                        if (ctx == rpc.account_id) {
                            chat_messages_changed (ctx, 0);
                            schedule_messages_reload ();
                            schedule_chats_reload ();
                        }
                        account_unread_changed (ctx);
                        continue;
                    }

                    /* Notification-driving events, handled identically for
                       every account (docs/notifications.md T1, W1). */
                    if (kind == "IncomingMsg") {
                        incoming_msg_received (ctx,
                            (int) event.get_int_member ("chatId"),
                            (int) event.get_int_member ("msgId"));
                        account_unread_changed (ctx);
                        continue;
                    }
                    if (kind == "IncomingReaction") {
                        incoming_reaction_received (ctx,
                            (int) event.get_int_member ("chatId"),
                            (int) event.get_int_member ("msgId"),
                            (int) event.get_int_member ("contactId"),
                            event.get_string_member ("reaction"));
                        continue;
                    }
                    if (kind == "MsgsNoticed") {
                        int noticed_chat = (int) event.get_int_member ("chatId");
                        clear_notifications_for_chat (ctx, noticed_chat);
                        notification_chat_noticed (ctx, noticed_chat);
                        account_unread_changed (ctx);
                        if (ctx == rpc.account_id) schedule_chats_reload ();
                        continue;
                    }

                    if (kind == "MsgDeleted") {
                        int msg_id = (int) json_int (event, "msgId");
                        if (msg_id > 0) {
                            clear_notifications_for_message (ctx, msg_id);
                            notification_message_deleted (ctx, msg_id);
                        }
                    }

                    if (ctx != rpc.account_id) {
                        dispatch_background (ctx, kind);
                        continue;
                    }
                    dispatch (kind, event);
                } catch (Error e) {
                    if (rpc.is_connected) {
                        warning ("Event loop error: %s", e.message);
                        yield nap (1000);
                    }
                }
            }

            _listening = false;
        }

        public void schedule_chats_reload () {
            if (chats_reload_timer > 0) return;
            chats_reload_timer = Timeout.add (syncing ? 1500 : 150, () => {
                chats_reload_timer = 0;
                chats_reload_fired ();
                return Source.REMOVE;
            });
        }

        public void schedule_messages_reload () {
            if (messages_reload_timer > 0 || active_chat_id <= 0) return;
            messages_reload_timer = Timeout.add (syncing ? 1500 : 150, () => {
                messages_reload_timer = 0;
                messages_reload_fired ();
                return Source.REMOVE;
            });
        }

        /* ConnectivityChanged can itself arrive in bursts. Keep only one
           query in flight, and query again if a change arrived meanwhile. */
        public void refresh_connectivity () {
            connectivity_pending = true;
            if (connectivity_timer != 0 || connectivity_loading) return;
            connectivity_timer = Timeout.add (150, () => {
                connectivity_timer = 0;
                load_connectivity.begin ();
                return Source.REMOVE;
            });
        }

        private async void load_connectivity () {
            connectivity_loading = true;
            connectivity_pending = false;
            int acct_id = rpc.account_id;
            try {
                if (acct_id <= 0 || !rpc.is_connected) return;
                int state = yield rpc.get_connectivity (acct_id);
                if (acct_id != rpc.account_id || !rpc.is_connected) return;
                bool was_syncing = syncing;
                connectivity_account = acct_id;
                connectivity = state;
                connectivity_changed (state);
                if (was_syncing != syncing) {
                    /* Re-time pending work on entry to sync, and finish the
                       last batch promptly on idle or connection loss. */
                    if (chats_reload_timer != 0) {
                        Source.remove (chats_reload_timer);
                        chats_reload_timer = 0;
                        schedule_chats_reload ();
                    }
                    if (messages_reload_timer != 0) {
                        Source.remove (messages_reload_timer);
                        messages_reload_timer = 0;
                        schedule_messages_reload ();
                    }
                }
            } catch (Error e) {
                /* Old/offline cores still get ordinary event refreshes. */
            } finally {
                connectivity_loading = false;
                if (connectivity_pending && rpc.is_connected) refresh_connectivity ();
            }
        }

        private void dispatch (string kind, Json.Object event) {
            switch (kind) {
            case "MsgsChanged":
                int changed_chat = (int) event.get_int_member ("chatId");
                chat_messages_changed (rpc.account_id, changed_chat);
                if (changed_chat == 0 || changed_chat == active_chat_id) {
                    schedule_messages_reload ();
                }
                account_unread_changed (rpc.account_id);
                break;

            case "MsgDelivered":
            case "MsgRead":
            case "MsgReadCountChanged":
            case "MsgFailed":
            case "MsgDeleted":
            case "ReactionsChanged":
            case "PinnedMessagesChanged":
                int msg_chat = (int) event.get_int_member ("chatId");
                if (kind == "MsgReadCountChanged")
                    message_read_count_changed (rpc.account_id, msg_chat, (int) json_int (event, "msgId"));
                chat_messages_changed (rpc.account_id, msg_chat);
                if (msg_chat == active_chat_id) {
                    schedule_messages_reload ();
                }
                if (kind == "MsgDeleted") account_unread_changed (rpc.account_id);
                break;

            case "ChatlistChanged":
            case "ChatlistItemChanged":
                /* Read receipts also update the chat list. Rebuilding the
                   conversation here interrupts keyboard/screen-reader focus;
                   message changes have their own events above. */
                schedule_chats_reload ();
                account_unread_changed (rpc.account_id);
                break;

            case "ChatModified":
                chat_modified (rpc.account_id, (int) event.get_int_member ("chatId"));
                schedule_chats_reload ();
                account_unread_changed (rpc.account_id);
                break;

            case "ChatDeleted":
                schedule_chats_reload ();
                account_unread_changed (rpc.account_id);
                break;

            case "ContactsChanged":
                contacts_changed (rpc.account_id);
                schedule_messages_reload ();
                schedule_chats_reload ();
                break;

            default:
                break;
            }
        }

        /* Events from an account other than the active one. We can't touch
           the visible chat/message lists (they belong to the current
           account); notifications are handled before dispatch, so only the
           unread badges need refreshing here. */
        private void dispatch_background (int acct_id, string kind) {
            switch (kind) {
            case "MsgsChanged":
            case "MsgDeleted":
            case "ChatlistChanged":
            case "ChatlistItemChanged":
            case "ChatModified":
            case "ChatDeleted":
                account_unread_changed (acct_id);
                break;

            default:
                break;
            }
        }

        /* Show a banner for new activity in a chat. Uses a per-chat
           notification id, so a newer banner for the same chat replaces the
           previous one and MsgsNoticed withdraws exactly the chats the user
           has read. chat_id 0 is the account-wide group banner.
           Behavioral contract: docs/notifications.md */
        public void send_chat_notification (int acct_id, int chat_id,
                                            string title, string body, int[] msg_ids) {
            if (app == null || acct_id <= 0) return;
            var n = new GLib.Notification (title);
            n.set_body (body);
            n.set_priority (GLib.NotificationPriority.NORMAL);
            set_open_chat_action (n, acct_id, chat_id);
            string id = notification_id (acct_id, chat_id);
            notification_messages.replace (id, new NotificationMessages (acct_id, msg_ids));
            app.send_notification (id, n);
        }

        public void clear_notifications_for_chat (int acct_id, int chat_id) {
            if (acct_id <= 0 || chat_id <= 0) return;
            withdraw_notification_id (notification_id (acct_id, chat_id));
            withdraw_notification_id (mention_notification_id (acct_id, chat_id));
            /* The user is reading this account: retire its group banner too. */
            withdraw_notification_id (notification_id (acct_id, 0));
        }

        /* Notify about a mention regardless of the chat's mute state — a
           dedicated, high-priority notification separate from the unread-count
           one (which is suppressed for muted chats). */
        public void send_mention_notification (int acct_id, int chat_id,
                                               string title, string body, int msg_id) {
            if (app == null || acct_id <= 0 || chat_id <= 0) return;
            var n = new GLib.Notification (title);
            n.set_body (body);
            n.set_priority (GLib.NotificationPriority.HIGH);
            set_open_chat_action (n, acct_id, chat_id);
            string id = mention_notification_id (acct_id, chat_id);
            notification_messages.replace (id, new NotificationMessages (acct_id, { msg_id }));
            app.send_notification (id, n);
        }

        private void set_open_chat_action (GLib.Notification notification,
                                           int acct_id, int chat_id) {
            if (!server_supports_actions ()) return;
            notification.set_default_action_and_target_value ("app.open-chat",
                new Variant ("(ii)", acct_id, chat_id));
        }

        /* Some lightweight notification servers (notably notify-osd, often
           used with dwm) advertise no action support. Sending a default action
           to those servers produces a generic Cancel/OK dialog instead of a
           transient desktop banner. Keep those notifications action-free so
           the server can place and expire its normal unobtrusive popup. */
        private bool server_supports_actions () {
            if (notification_actions_supported >= 0)
                return notification_actions_supported == 1;

            /* Preserve the existing action on platforms/backends without the
               freedesktop notification interface (for example macOS). */
            bool supported = true;
            try {
                DesktopNotificationServer server =
                    Bus.get_proxy_sync<DesktopNotificationServer> (
                        BusType.SESSION,
                        "org.freedesktop.Notifications",
                        "/org/freedesktop/Notifications");
                supported = false;
                foreach (string capability in server.get_capabilities ()) {
                    if (capability == "actions") {
                        supported = true;
                        break;
                    }
                }
            } catch (Error e) {
                debug ("Could not query notification capabilities: %s",
                    e.message);
            }
            notification_actions_supported = supported ? 1 : 0;
            return supported;
        }

        private static string mention_notification_id (int acct_id, int chat_id) {
            return "dc-mention-%d-%d".printf (acct_id, chat_id);
        }

        public async void reconcile_desktop_notifications () {
            if (app == null || !rpc.is_connected) return;
            try {
                var accounts_node = yield rpc.get_all_accounts ();
                if (accounts_node == null) return;
                var accounts = accounts_node.get_array ();
                for (uint i = 0; i < accounts.get_length (); i++) {
                    int acct_id = (int) accounts.get_object_element (i).get_int_member ("id");
                    if (acct_id <= 0) continue;
                    try { yield reconcile_account_notifications (acct_id); }
                    catch (Error e) { /* unconfigured/removed account */ }
                }
            } catch (Error e) {
                warning ("Failed to reconcile desktop notifications: %s", e.message);
            }
        }

        private static string notification_id (int acct_id, int chat_id) {
            return "dc-chat-%d-%d".printf (acct_id, chat_id);
        }

        private static string legacy_notification_id (int acct_id, int msg_id) {
            return "dc-msg-%d-%d".printf (acct_id, msg_id);
        }

        public void clear_notifications_for_account (int acct_id) {
            clear_notifications (acct_id, 0);
        }

        private void clear_notifications_for_message (int acct_id, int msg_id) {
            clear_notifications (acct_id, msg_id);
        }

        private void clear_notifications (int acct_id, int msg_id) {
            notification_messages.foreach_remove ((id, messages) => {
                if (messages.account_id != acct_id) return false;
                if (msg_id != 0 && !(msg_id in messages.ids)) return false;
                if (app != null) app.withdraw_notification (id);
                return true;
            });
        }

        private void withdraw_notification_id (string id) {
            if (app == null || id.length == 0) return;
            notification_messages.remove (id);
            app.withdraw_notification (id);
        }

        private async void reconcile_account_notifications (int acct_id) throws Error {
            withdraw_notification_id (notification_id (acct_id, 0));
            var entries = yield rpc.get_chatlist_entries_for (acct_id);
            if (entries == null) return;

            for (uint i = 0; i < entries.get_length (); i++) {
                int chat_id = (int) entries.get_int_element (i);
                clear_notifications_for_chat (acct_id, chat_id);
                yield withdraw_legacy_notifications_for_chat (acct_id, chat_id);
            }
        }

        private async void withdraw_legacy_notifications_for_chat (
                int acct_id, int chat_id) throws Error {
            var msg_ids = yield rpc.get_message_ids_for (acct_id, chat_id);
            if (msg_ids == null) return;
            for (uint i = 0; i < msg_ids.get_length (); i++) {
                int msg_id = (int) msg_ids.get_int_element (i);
                if (msg_id <= 0) continue;
                withdraw_notification_id (legacy_notification_id (acct_id, msg_id));
            }
        }

        private async void nap (uint ms) {
            Timeout.add (ms, nap.callback);
            yield;
        }
    }
}
