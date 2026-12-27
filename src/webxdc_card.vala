/* Card metadata and native polls work independently of the optional web view. */
namespace Dc.Webxdc {
    private string instance_key (int account_id, int msg_id) {
        return "%d:%d".printf (account_id, msg_id);
    }

    /* Client used for chat-card lookups (window title/icon before an app
       is started); set from window.vala whenever the RpcClient changes.
       Strong ref so a lookup racing an account switch stays valid. */
    private RpcClient? client = null;

    public class CardInfo : Object {
        internal signal void completed ();
        public string? name;
        public Gdk.Texture? icon;
        internal bool loaded;
        internal PollSession? poll;
    }

    private HashTable<string, CardInfo>? cards = null;

    internal void setup_cards (RpcClient rpc) {
        client = rpc;
        cards = null;
    }

    internal void forget_cards (RpcClient rpc, int account_id) {
        if (client == rpc && cards != null) {
            string prefix = "%d:".printf (account_id);
            cards.foreach_remove ((key, info) => key.has_prefix (prefix));
        }
    }

    internal void card_event (RpcClient rpc, int account_id, string kind, Json.Object event) {
        if (rpc != client || cards == null) return;
        if (kind != "WebxdcStatusUpdate" && kind != "MsgsChanged"
                && kind != "WebxdcInstanceDeleted" && kind != "MsgDeleted") return;
        int msg_id = (int) json_int (event, "msgId");
        var key = instance_key (account_id, msg_id);
        if (kind == "WebxdcInstanceDeleted" || kind == "MsgDeleted") {
            cards.remove (key);
        } else if (msg_id > 0) {
            var info = cards.lookup (key);
            if (info != null && info.poll != null) info.poll.invalidated ();
        } else {
            foreach (var info in cards.get_values ()) {
                if (info.poll != null && info.poll.account_id == account_id)
                    info.poll.invalidated ();
            }
        }
    }

    /** App name and icon for the chat/gallery card, cached per profile and message. */
    public async CardInfo card_info (int account_id, int msg_id) {
        var rpc = client;
        if (rpc == null || account_id <= 0 || rpc.account_id != account_id)
            return new CardInfo ();
        if (cards == null) {
            cards = new HashTable<string, CardInfo> (str_hash, str_equal);
        }
        var cache = cards;
        var key = instance_key (account_id, msg_id);
        var info = cache.lookup (key);
        if (info == null) {
            // Removing the placeholder invalidates any reads still in flight.
            info = new CardInfo ();
            cache.insert (key, info);
        } else {
            if (!info.loaded) {
                ulong handler = info.completed.connect (() => { card_info.callback (); });
                yield;
                info.disconnect (handler);
            }
            if (client == rpc && rpc.account_id == account_id && cards == cache
                    && cache.lookup (key) == info && info.loaded) return info;
            return new CardInfo ();
        }

        string? name = null;
        Gdk.Texture? texture = null;
        Json.Object? obj = null;
        try {
            info.poll = yield PollSession.lookup (rpc, account_id, msg_id, out obj);
        } catch (Error e) {
            debug ("webxdc card info: %s", e.message);
        }
        if (obj == null) {
            if (cache.lookup (key) == info) cache.remove (key);
            info.completed ();
            return new CardInfo ();
        }
        // A missing icon must not invalidate a working poll session.
        try {
            string app_name = obj.get_string_member_with_default ("name", "");
            if (app_name.length > 0) name = app_name;
            var icon = obj.get_string_member_with_default ("icon", "");
            if (AVAILABLE && icon.length > 0) {
                var blob = yield rpc.call ("get_webxdc_blob", Params.begin ()
                    .add_int (account_id).add_int (msg_id)
                    .add_string (icon).build ());
                texture = Gdk.Texture.from_bytes (
                    new Bytes (decode_rpc_blob (blob.get_string ())));
            }
        } catch (Error e) {
            debug ("webxdc card icon: %s", e.message);
        }
        if (client != rpc || rpc.account_id != account_id
                || cards != cache || cache.lookup (key) != info) {
            if (cache.lookup (key) == info) cache.remove (key);
            info.completed ();
            return new CardInfo ();
        }
        info.name = name;
        info.icon = texture;
        info.loaded = true;
        info.completed ();
        return info;
    }
}
