namespace Dc {
    /* Shared by recycled rows for one account and message. Only bound rows
       request updates, and every new binding catches up from the last serial. */
    internal class PollSession : Object {
        private RpcClient rpc;
        public int account_id;
        private int msg_id;
        public string self_addr;
        public bool sender;
        public PollState state = new PollState ();
        public string voter = "";
        public int pending;
        public bool sending { get; private set; }
        private bool loading;
        private bool reload;

        public signal void invalidated ();
        public signal void changed ();

        public PollSession (RpcClient rpc, int account_id, int msg_id, Json.Object info) {
            this.rpc = rpc;
            this.account_id = account_id;
            this.msg_id = msg_id;
            self_addr = json_str (info, "selfAddr") ?? "";
            sender = json_bool (info, "isAppSender");
        }

        /* One local random seed, independent pseudonyms for each instance.
           Never fall back to a public address if local storage is unavailable. */
        internal static string anonymous_id (int account_id, int msg_id, string addr) throws Error {
            string dir = Path.get_dirname (SettingsManager.get_config_path ());
            string path = Path.build_filename (dir, "poll-id");
            string seed;
            try {
                FileUtils.get_contents (path, out seed);
            } catch (FileError.NOENT e) {
                if (DirUtils.create_with_parents (dir, 0700) != 0)
                    throw new IOError.FAILED (_("Could not create the settings folder"));
                seed = Uuid.string_random ();
                FileUtils.set_contents_full (path, seed, -1, FileSetContentsFlags.CONSISTENT, 0600);
            }
            if (!Uuid.string_is_valid (seed))
                throw new IOError.INVALID_DATA (_("Could not read the anonymous voting ID"));
            return "a:" + Hmac.compute_for_string (ChecksumType.SHA256, seed.data,
                "%d:%d:%s".printf (account_id, msg_id, addr));
        }

        public static async PollSession? lookup (RpcClient rpc, int account_id, int msg_id,
                                                 out Json.Object? info = null) throws Error {
            var res = yield rpc.call ("get_webxdc_info", Params.begin ()
                .add_int (account_id).add_int (msg_id).build ());
            info = res != null && res.get_node_type () == Json.NodeType.OBJECT ? res.get_object () : null;
            if (info == null || json_str (info, "sourceCodeUrl") != PollDraft.SOURCE) return null;
            return new PollSession (rpc, account_id, msg_id, info);
        }

        public void refresh () {
            if (state.closed || rpc.account_id != account_id) return;
            if (loading || sending) {
                reload = true;
                return;
            }
            pull.begin ();
        }

        public async void fetch_updates () throws Error {
            var updates = yield rpc.call ("get_webxdc_status_updates", Params.begin ()
                .add_int (account_id).add_int (msg_id).add_int ((int) state.serial).build ());
            if (updates == null || updates.get_value_type () != typeof (string)) return;
            bool updated = state.apply_updates (updates.get_string ());
            if (state.ready && voter == "") {
                voter = state.anonymous ? anonymous_id (account_id, msg_id, self_addr) : self_addr;
                updated = true;
            }
            if (state.closed || state.selection (voter) != 0) pending = 0;
            if (updated) changed ();
        }

        private async void pull () {
            loading = true;
            do {
                reload = false;
                try {
                    yield fetch_updates ();
                } catch (Error e) {
                    debug ("Loading poll: %s", e.message);
                }
            } while (reload && !sending && !state.closed);
            loading = false;
        }

        private static async void publish (RpcClient rpc, int account_id, int msg_id,
                                           string update) throws Error {
            yield rpc.call ("send_webxdc_status_update", Params.begin ()
                .add_int (account_id).add_int (msg_id).add_string (update).add_string ("").build ());
        }

        public async void submit (string? update) throws Error {
            if (rpc.account_id != account_id) throw new IOError.CANCELLED (_("Profile changed"));
            if (update == null || sending || state.closed)
                throw new IOError.FAILED (_("Poll action is no longer available"));
            sending = true;
            try {
                yield publish (rpc, account_id, msg_id, update);
                /* Read back in serial order. Another vote or a close may
                   have reached core just before our own update. */
                yield fetch_updates ();
            } finally {
                sending = false;
                if (reload) refresh ();
            }
        }

        public static async int send_new (RpcClient rpc, int account_id, int chat_id,
                                          PollDraft draft, int quote_msg_id = 0) throws Error {
            if (!draft.valid ()) throw new IOError.INVALID_ARGUMENT (_("Invalid poll"));
            var file = yield LocalFile.from_file (File.new_for_uri (
                "resource:///io/github/trufae/Parla/webxdc/" + PollDraft.FILE_NAME));
            int msg_id = yield rpc.send_msg_for (account_id, chat_id, null, file.path,
                PollDraft.FILE_NAME, quote_msg_id, "Webxdc");
            if (msg_id <= 0) throw new IOError.FAILED (_("Could not send poll"));
            try {
                yield initialize (rpc, account_id, msg_id, draft);
            } catch (Error e) {
                throw new IOError.FAILED (_("Poll app sent as #%d, but the question could not be added: %s"),
                    msg_id, e.message);
            }
            return msg_id;
        }

        private static async void initialize (RpcClient rpc, int account_id, int msg_id,
                                              PollDraft draft) throws Error {
            var poll = yield lookup (rpc, account_id, msg_id);
            if (poll == null) throw new IOError.INVALID_DATA (_("Could not identify the poll app"));
            string creator = poll.self_addr;
            if (creator == "") throw new IOError.INVALID_DATA (_("Missing poll creator ID"));
            yield publish (rpc, account_id, msg_id, draft.create_update (creator));
        }
    }
}
