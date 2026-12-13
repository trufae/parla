/* No-op stand-in for webxdc.vala, compiled when -Dwebxdc=false so the rest
 * of the code links without WebKitGTK. */
namespace Dc.Webxdc {
    public void close_all () { }

    public const bool AVAILABLE = false;

    public class Monitor : Object {
        public signal void changed (int msg_id);
        private static Monitor? instance = null;
        public static Monitor get_default () {
            if (instance == null) instance = new Monitor ();
            return instance;
        }
    }

    public void setup (RpcClient rpc, SettingsManager settings) { setup_cards (rpc); }

    public bool enabled () { return false; }

    public void forget_account (RpcClient rpc, int account_id) { forget_cards (rpc, account_id); }

    public void open (Gtk.Window? parent, RpcClient rpc, Message msg, string? href = null) { }

    public bool handle_event (RpcClient rpc, int account_id, string kind,
                              Json.Object event) { return false; }

    public void set_active_chat (int account_id, int chat_id,
                                 bool window_visible) { }

    public bool is_running (int msg_id) { return false; }

    public int[] running_apps (int account_id, int chat_id) { return {}; }

    public void stop_app (int msg_id) { }

    public void present_app (int msg_id) { }

    public void minimize_app (int msg_id) { }
}
