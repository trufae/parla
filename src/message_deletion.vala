namespace Dc {

    // Match core's delete_msgs_ext restrictions before offering a remote delete.
    public class MessageDeletion : Object {
        // Keep unknown dates and messages received/sorted recently even when
        // their sender supplied an old timestamp (for example imported mail).
        public static bool is_older_than (Json.Object? message, int chat_id,
                                          int64 cutoff) {
            if (message == null || !message.has_member ("chatId")
                    || message.get_int_member ("chatId") != chat_id
                    || !message.has_member ("timestamp")) return false;
            if (message.has_member ("kind")
                    && message.get_string_member ("kind") != "message") return false;
            int64 timestamp = message.get_int_member ("timestamp");
            if (timestamp <= 0 || timestamp >= cutoff) return false;
            foreach (string field in new string[] { "receivedTimestamp", "sortTimestamp" }) {
                if (message.has_member (field)
                        && message.get_int_member (field) >= cutoff) return false;
            }
            return true;
        }

        private static bool flag_is (Json.Object obj, string key, bool expected) {
            var value = obj.get_member (key);
            return value != null && value.get_value_type () == typeof (bool)
                && value.get_boolean () == expected;
        }

        public static bool can_delete_for_everyone (Json.Object? message) {
            if (message == null || !flag_is (message, "isInfo", false)) return false;
            var kind = message.get_member ("kind");
            if (kind != null && (kind.get_value_type () != typeof (string)
                    || kind.get_string () != "message")) return false;
            var sender_node = message.get_member ("sender");
            if (sender_node == null || sender_node.get_node_type () != Json.NodeType.OBJECT) return false;
            var id = sender_node.get_object ().get_member ("id");
            // Core 2.71 omits showPadlock and isEncrypted. It still checks
            // historical messages for encryption in delete_msgs_ext.
            return id != null && id.get_value_type () == typeof (int64) && id.get_int () == 1
                && (!message.has_member ("showPadlock") || flag_is (message, "showPadlock", true));
        }

        public static Json.Object? message_by_id (Json.Object messages, int id) {
            string key = id.to_string ();
            if (!messages.has_member (key)) return null;
            var node = messages.get_member (key);
            return node.get_node_type () == Json.NodeType.OBJECT
                ? node.get_object () : null;
        }

        // The gallery can select files from multiple chats. Core only accepts
        // one chat per delete-for-everyone request; never send a partial batch.
        public static int common_chat (Json.Object messages, int[] ids) {
            int chat_id = 0;
            foreach (int id in ids) {
                var message = message_by_id (messages, id);
                if (!can_delete_for_everyone (message)) return 0;
                var chat = message.get_member ("chatId");
                if (chat == null || chat.get_value_type () != typeof (int64)) return 0;
                int64 next_chat = chat.get_int ();
                if (next_chat <= 0 || next_chat > int.MAX || (chat_id != 0 && chat_id != next_chat)) return 0;
                chat_id = (int) next_chat;
            }
            return chat_id;
        }

        public static bool can_delete_in_chat (Json.Object chat) {
            return flag_is (chat, "canSend", true) && flag_is (chat, "isSelfTalk", false)
                && (!chat.has_member ("isEncrypted") || flag_is (chat, "isEncrypted", true));
        }
    }
}
