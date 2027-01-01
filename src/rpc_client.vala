namespace Dc {

    /**
     * Login parameters for a classic email transport, mirroring the
     * JSON-RPC EnteredLoginParam object. Optional fields left null (or
     * ports left at 0) are sent as null so the core autoconfigures them.
     */
    public class EnteredLoginParams : Object {
        public string addr = "";
        public string password = "";
        public string? imap_user = null;
        public string? imap_server = null;
        public int imap_port = 0;             /* 0 = automatic */
        public string? imap_security = null;  /* "ssl", "starttls", "plain" */
        public string? smtp_user = null;
        public string? smtp_password = null;  /* null = same as IMAP */
        public string? smtp_server = null;
        public int smtp_port = 0;             /* 0 = automatic */
        public string? smtp_security = null;  /* "ssl", "starttls", "plain" */
        /* null = automatic, or "strict" / "acceptInvalidCertificates" */
        public string? certificate_checks = null;

        public static EnteredLoginParams from_json (Json.Object obj) {
            var p = new EnteredLoginParams ();
            p.addr = json_str (obj, "addr") ?? "";
            p.password = json_str (obj, "password") ?? "";
            p.imap_user = json_str (obj, "imapUser");
            p.imap_server = json_str (obj, "imapServer");
            p.imap_port = (int) json_int (obj, "imapPort");
            p.imap_security = json_str (obj, "imapSecurity");
            p.smtp_user = json_str (obj, "smtpUser");
            p.smtp_password = json_str (obj, "smtpPassword");
            p.smtp_server = json_str (obj, "smtpServer");
            p.smtp_port = (int) json_int (obj, "smtpPort");
            p.smtp_security = json_str (obj, "smtpSecurity");
            p.certificate_checks = json_str (obj, "certificateChecks");
            /* The core reports "automatic" defaults explicitly; normalize
               them back to null so round-tripping stays canonical. */
            if (p.imap_security == "automatic") p.imap_security = null;
            if (p.smtp_security == "automatic") p.smtp_security = null;
            if (p.certificate_checks == "automatic") p.certificate_checks = null;
            return p;
        }
    }

    /**
     * Typed Delta Chat RPC API facade.
     * Transport/process concerns live in RpcTransport.
     */
    public class RpcClient : Object {

        private RpcTransport transport;
        private bool read_state_busy = false;
        private GenericArray<Source> read_state_waiters = new GenericArray<Source> ();
        private HashTable<string, bool> pending_retries =
            new HashTable<string, bool> (str_hash, str_equal);

        public signal void disconnected (string reason);

        public bool is_connected { get { return transport.is_connected; } }
        public bool supports_address_contacts { get; private set; default = true; }
        public int account_id { get; set; default = 0; }
        public string? self_email { get; set; default = null; }

        construct {
            transport = new RpcTransport ();
            transport.disconnected.connect ((reason) => {
                disconnected (reason);
            });
        }

        public async void start (string[] argv, string? cwd = null,
                                   string? accounts_path = null) throws Error {
            yield transport.start (argv, cwd, accounts_path);
            // Since 2.70, create_contact still succeeds but produces a read-only
            // chat. Keep the legacy flow for engines without a version number.
            string version = transport.core_version ?? "";
            supports_address_contacts = !RpcInstaller.is_newer_version (version, "0")
                || RpcInstaller.is_newer_version ("2.70", version);
        }

        public void stop () {
            transport.stop ();
        }

        public async void stop_gracefully (Cancellable? cancel = null) throws Error {
            yield transport.stop_gracefully (cancel);
        }

        public async Json.Node? call (string method, Json.Node params,
                                      Cancellable? cancel = null) throws Error {
            return yield transport.call (method, params, cancel);
        }

        /* ---- Typed result unwrappers shared by the wrappers below ---- */

        private async int call_int (string method, Json.Node p) throws Error {
            var result = yield call (method, p);
            return (int) result.get_int ();
        }

        private async string call_string (string method, Json.Node p) throws Error {
            var result = yield call (method, p);
            return result.get_string ();
        }

        private async string? call_string_opt (string method, Json.Node p,
                                               Cancellable? cancel = null) throws Error {
            var result = yield call (method, p, cancel);
            if (result == null || result.is_null ()) return null;
            return result.get_string ();
        }

        private async Json.Object? call_object (string method, Json.Node p,
                                                Cancellable? cancel = null) throws Error {
            var result = yield call (method, p, cancel);
            if (result == null || result.get_node_type () != Json.NodeType.OBJECT)
                return null;
            return result.get_object ();
        }

        private async Json.Array? call_array (string method, Json.Node p,
                                              Cancellable? cancel = null) throws Error {
            var result = yield call (method, p, cancel);
            if (result == null || result.get_node_type () != Json.NodeType.ARRAY)
                return null;
            return result.get_array ();
        }

        /* ---- High-level RPC methods ---- */

        public async string get_ice_servers (int acct_id, Cancellable cancel) throws Error {
            var servers = yield call ("ice_servers", Params.begin ().add_int (acct_id).build (), cancel);
            return servers.get_string ();
        }

        public async Json.Object? get_call_info (int acct_id, int msg_id,
                                                 Cancellable? cancel = null) throws Error {
            return yield call_object ("call_info",
                Params.begin ().add_int (acct_id).add_int (msg_id).build (), cancel);
        }

        public async int place_outgoing_call (int acct_id, int chat_id, string offer,
                                              bool has_video = false) throws Error {
            var args = Params.begin ().add_int (acct_id).add_int (chat_id).add_string (offer);
            // Before 2.40 Core inferred video from SDP. Choose once to avoid redialing.
            string version = transport.core_version ?? "";
            bool legacy = RpcInstaller.is_newer_version (version, "0")
                && RpcInstaller.is_newer_version ("2.40", version);
            if (!legacy) args.add_bool (has_video);
            return yield call_int ("place_outgoing_call", args.build ());
        }

        public async void accept_incoming_call (int acct_id, int msg_id, string answer) throws Error {
            yield call ("accept_incoming_call", Params.begin ().add_int (acct_id)
                .add_int (msg_id).add_string (answer).build ());
        }

        public async void end_call (int acct_id, int msg_id, Cancellable cancel) throws Error {
            yield call ("end_call",
                Params.begin ().add_int (acct_id).add_int (msg_id).build (), cancel);
        }

        public async Json.Node? get_all_accounts () throws Error {
            return yield call ("get_all_accounts", Params.begin ().build ());
        }

        public async int add_account () throws Error {
            return yield call_int ("add_account", Params.begin ().build ());
        }

        public async void select_account (int acct_id) throws Error {
            yield call ("select_account", Params.begin ().add_int (acct_id).build ());
        }

        public async bool is_configured (int acct_id) throws Error {
            var result = yield call ("is_configured",
                Params.begin ().add_int (acct_id).build ());
            return result.get_boolean ();
        }

        public async void remove_account (int acct_id) throws Error {
            yield call ("remove_account", Params.begin ().add_int (acct_id).build ());
        }

        public async void start_io (int acct_id) throws Error {
            yield call ("start_io", Params.begin ().add_int (acct_id).build ());
        }

        public async void stop_io (int acct_id) throws Error {
            yield call ("stop_io", Params.begin ().add_int (acct_id).build ());
        }

        /* Start/stop IO for every account so background accounts keep receiving
           messages (and emitting notifications) while another one is active. */
        public async void start_io_for_all_accounts () throws Error {
            yield call ("start_io_for_all_accounts", Params.begin ().build ());
        }

        public async void stop_io_for_all_accounts () throws Error {
            yield call ("stop_io_for_all_accounts", Params.begin ().build ());
        }

        public async int get_connectivity (int acct_id) throws Error {
            return yield call_int ("get_connectivity",
                Params.begin ().add_int (acct_id).build ());
        }

        public async string get_connectivity_html (int acct_id) throws Error {
            return yield call_string ("get_connectivity_html",
                Params.begin ().add_int (acct_id).build ());
        }

        public async int64 get_account_file_size (int acct_id) throws Error {
            var result = yield call ("get_account_file_size",
                Params.begin ().add_int (acct_id).build ());
            return result.get_int ();
        }

        public async string? get_blob_dir (int acct_id) throws Error {
            return yield call_string_opt ("get_blob_dir",
                Params.begin ().add_int (acct_id).build ());
        }

        public async void add_transport_from_qr (int acct_id, string qr_text) throws Error {
            yield call ("add_transport_from_qr",
                Params.begin ()
                    .add_int (acct_id)
                    .add_string (qr_text)
                    .build ());
        }

        public async void init_transports (int acct_id, string? qr_text = null) throws Error {
            yield call ("init_transports",
                Params.begin ().add_int (acct_id).add_string (qr_text).build ());
        }

        public async void get_backup (int acct_id, string qr_text) throws Error {
            yield call ("get_backup",
                Params.begin ()
                    .add_int (acct_id)
                    .add_string (qr_text)
                    .build ());
        }

        public async void provide_backup (int acct_id) throws Error {
            yield call ("provide_backup",
                Params.begin ().add_int (acct_id).build ());
        }

        public async string get_backup_qr (int acct_id) throws Error {
            return yield call_string ("get_backup_qr",
                Params.begin ().add_int (acct_id).build ());
        }

        public async string? create_qr_svg (string text, int acct_id = 0,
                                             bool backup = false) throws Error {
            int account = acct_id > 0 ? acct_id : account_id;
            // Core 2.70 added the account ID to render the correct avatar.
            try {
                return yield call_string ("create_qr_svg", Params.begin ()
                    .add_int (account).add_string (text).build ());
            } catch (IOError.INVALID_ARGUMENT e) {
                return yield call_string ("create_qr_svg", Params.begin ().add_string (text).build ());
            } catch (IOError.NOT_SUPPORTED e) {
                // Before 2.45 the invite renderer minted another token. Keep the
                // original link. Backup images reuse the running provider.
                if (!backup) return null;
                return yield call_string ("get_backup_qr_svg", Params.begin ().add_int (account).build ());
            }
        }

        public async string get_chat_securejoin_qr_code (int acct_id,
                                                          int chat_id = 0) throws Error {
            var p = Params.begin ().add_int (acct_id);
            if (chat_id > 0) p.add_int (chat_id);
            else p.add_null ();
            return yield call_string ("get_chat_securejoin_qr_code", p.build ());
        }

        public async void stop_ongoing_process (int acct_id) throws Error {
            yield call ("stop_ongoing_process",
                Params.begin ().add_int (acct_id).build ());
        }

        /** HTTP GET through core (proxy-aware, cached). Returns the raw
            body; `mimetype` is the Content-Type without parameters, null
            when the server sent none. */
        public async uint8[] get_http_response (string url,
                                                out string? mimetype) throws Error {
            mimetype = null;
            var result = yield call ("get_http_response",
                Params.begin ()
                    .add_int (account_id)
                    .add_string (url)
                    .build ());
            if (result == null || result.get_node_type () != Json.NodeType.OBJECT)
                throw new IOError.FAILED ("Unexpected get_http_response result");
            var obj = result.get_object ();
            if (obj.has_member ("mimetype")
                && obj.get_member ("mimetype").get_node_type () == Json.NodeType.VALUE)
                mimetype = obj.get_string_member ("mimetype");
            string blob = obj.has_member ("blob") ? obj.get_string_member ("blob") : "";
            return decode_rpc_blob (blob);
        }

        public async Json.Object? check_qr (int acct_id, string qr_text) throws Error {
            return yield call_object ("check_qr",
                Params.begin ()
                    .add_int (acct_id)
                    .add_string (qr_text)
                    .build ());
        }

        public async int secure_join (int acct_id, string qr_text) throws Error {
            return yield call_int ("secure_join",
                Params.begin ()
                    .add_int (acct_id)
                    .add_string (qr_text)
                    .build ());
        }

        /* Applies a self-QR action — used to withdraw (deactivate) or revive
           (re-activate) one of our own invite links. check_qr returns a
           withdraw or revive kind for those, and this toggles the token. */
        public async void set_config_from_qr (int acct_id, string qr_text) throws Error {
            yield call ("set_config_from_qr",
                Params.begin ()
                    .add_int (acct_id)
                    .add_string (qr_text)
                    .build ());
        }

        public async void add_or_update_transport (int acct_id,
                                                    EnteredLoginParams p)
                                                    throws Error {
            yield call ("add_or_update_transport",
                Params.begin ()
                    .add_int (acct_id)
                    .begin_object ()
                        .set_string_member ("addr", p.addr)
                        .set_string_member ("password", p.password)
                        .set_string_member ("imapUser", p.imap_user)
                        .set_string_member ("imapServer", p.imap_server)
                        .set_opt_int_member ("imapPort", p.imap_port)
                        .set_string_member ("imapSecurity", p.imap_security)
                        .set_string_member ("smtpUser", p.smtp_user)
                        .set_string_member ("smtpPassword", p.smtp_password)
                        .set_string_member ("smtpServer", p.smtp_server)
                        .set_opt_int_member ("smtpPort", p.smtp_port)
                        .set_string_member ("smtpSecurity", p.smtp_security)
                        .set_string_member ("certificateChecks",
                                            p.certificate_checks)
                    .end_object ()
                    .build ());
        }

        public async Json.Node? list_transports (int acct_id) throws Error {
            return yield call ("list_transports",
                Params.begin ().add_int (acct_id).build ());
        }

        public async string[] get_account_addresses (int acct_id) throws Error {
            var result = yield list_transports (acct_id);
            string[] addresses = {};
            if (result == null || result.get_node_type () != Json.NodeType.ARRAY)
                return addresses;
            var transports = result.get_array ();
            for (uint i = 0; i < transports.get_length (); i++) {
                string? addr = json_str (transports.get_object_element (i), "addr");
                if (addr != null && addr.length > 0) addresses += addr;
            }
            return addresses;
        }

        /* A representative address for labels, never an account identity.
           Core no longer supplies Account.addr or a default addr config. */
        public async string? get_account_address (int acct_id) throws Error {
            var addresses = yield get_account_addresses (acct_id);
            return addresses.length > 0 ? addresses[0] : null;
        }

        public async void delete_transport (int acct_id, string addr) throws Error {
            var args = Params.begin ().add_int (acct_id).add_string (addr);
            // In Core 2.54–2.59 delete_transport is test-only. Unpublishing
            // keeps receiving mail while contacts learn the other addresses.
            string version = transport.core_version ?? "";
            if (RpcInstaller.is_newer_version ("2.60", version)
                    && !RpcInstaller.is_newer_version ("2.54", version))
                yield call ("set_transport_unpublished", args.add_bool (true).build ());
            else
                yield call ("delete_transport", args.build ());
        }

        public async void batch_set_config (string key, string val,
                                             int acct_id) throws Error {
            yield call ("batch_set_config",
                Params.begin ()
                    .add_int (acct_id)
                    .begin_object ()
                        .set_string_member (key, val)
                    .end_object ()
                    .build ());
        }

        public async void set_config (int acct_id, string key, string? value) throws Error {
            yield call ("set_config", Params.begin ().add_int (acct_id)
                .add_string (key).add_string (value).build ());
        }

        public async string? get_config (string key, int acct_id) throws Error {
            return yield call_string_opt ("get_config",
                Params.begin ().add_int (acct_id).add_string (key).build ());
        }

        /* Chatlist flags understood by get_chatlist_entries (DC_GCL_*). */
        public const int GCL_ARCHIVED_ONLY = 0x01;
        public const int GCL_NO_SPECIALS = 0x02;

        public async Json.Array? get_chatlist_entries_for (int acct_id,
                                                            string? query = null,
                                                            int list_flags = -1) throws Error {
            var params = Params.begin ().add_int (acct_id);
            if (list_flags < 0) params.add_null ();      /* listFlags */
            else params.add_int (list_flags);
            return yield call_array ("get_chatlist_entries",
                params
                    .add_string (query)
                    .add_null ()            /* contactId */
                    .build ());
        }

        public async Json.Object? get_chatlist_items_by_entries_for (int acct_id,
                                                                      Json.Array entries) throws Error {
            return yield call_object ("get_chatlist_items_by_entries",
                Params.begin ()
                    .add_int (acct_id)
                    .add_json_array (entries)
                    .build ());
        }

        /**
         * Number of fresh (notification-worthy) messages for an account.
         * Mirrors the Delta Chat core semantics for badge counters: messages in
         * muted chats and contact requests are excluded.
         */
        public async int get_fresh_msg_count (int acct_id) throws Error {
            return (yield get_fresh_msg_ids (acct_id)).length;
        }

        public async int[] get_fresh_msg_ids (int acct_id) throws Error {
            if (acct_id <= 0) return {};
            return json_int_array (yield call ("get_fresh_msgs",
                Params.begin ().add_int (acct_id).build ()));
        }

        public async Json.Object? get_full_chat_by_id_for (int acct_id,
                                                            int chat_id,
                                                            Cancellable? cancel = null) throws Error {
            return yield call_object ("get_full_chat_by_id",
                Params.begin ().add_int (acct_id).add_int (chat_id).build (), cancel);
        }

        public async Json.Object? get_message_info_object_for (int acct_id,
                                                               int msg_id) throws Error {
            return yield call_object ("get_message_info_object",
                Params.begin ().add_int (acct_id).add_int (msg_id).build ());
        }

        public async Json.Array? get_message_ids_for (int acct_id,
                                                       int chat_id,
                                                       bool info_only = false,
                                                       Cancellable? cancel = null) throws Error {
            return yield call_array ("get_message_ids",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int (chat_id)
                    .add_bool (info_only)
                    .add_bool (false)       /* addDayMarker */
                    .build (), cancel);
        }

        public async Json.Object? get_message_for (int acct_id, int msg_id) throws Error {
            return yield call_object ("get_message",
                Params.begin ().add_int (acct_id).add_int (msg_id).build ());
        }

        public async int[] search_messages (int acct_id, string query,
                                            int chat_id = 0) throws Error {
            var params = Params.begin ().add_int (acct_id).add_string (query);
            if (chat_id > 0) params.add_int (chat_id);
            else params.add_null ();
            return json_int_array (yield call ("search_messages", params.build ()));
        }

        public async Json.Object? message_ids_to_search_results (
                int acct_id, int[] ids) throws Error {
            return yield call_object ("message_ids_to_search_results",
                Params.begin ().add_int (acct_id).add_int_array (ids).build ());
        }

        public async string? get_message_html_for (int acct_id, int msg_id,
                                                   Cancellable? cancel = null) throws Error {
            return yield call_string_opt ("get_message_html",
                Params.begin ().add_int (acct_id).add_int (msg_id).build (), cancel);
        }

        public async string? get_message_html (int msg_id) throws Error {
            return yield get_message_html_for (account_id, msg_id);
        }

        public async void download_full_message (int msg_id) throws Error {
            yield call ("download_full_message",
                Params.begin ().add_int (account_id).add_int (msg_id).build ());
        }

        public async Message? fetch_message (int msg_id) throws Error {
            return yield fetch_message_for (account_id, msg_id);
        }

        public async Message? fetch_message_for (int acct_id, int msg_id) throws Error {
            var obj = yield get_message_for (acct_id, msg_id);
            if (obj == null) return null;
            return RpcParsers.parse_message (obj);
        }

        public async Json.Object? get_messages_for (int acct_id,
                                                     int[] msg_ids,
                                                     Cancellable? cancel = null) throws Error {
            return yield call_object ("get_messages",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int_array (msg_ids)
                    .build (), cancel);
        }

        /** Fetch and parse several messages at once, keeping msg_ids
            order. Entries that are missing or tagged "loadingError"
            (get_messages results are tagged) are skipped. */
        public async Message[] get_parsed_messages (int[] msg_ids) throws Error {
            return yield get_parsed_messages_for (account_id, msg_ids);
        }

        public async Message[] get_parsed_messages_for (int acct_id, int[] msg_ids) throws Error {
            var map = yield get_messages_for (acct_id, msg_ids);
            Message[] msgs = {};
            if (map == null) return msgs;
            foreach (int msg_id in msg_ids) {
                var msg = RpcParsers.batch_message (map, msg_id);
                if (msg != null) msgs += msg;
            }
            return msgs;
        }

        public async int send_msg (int chat_id, string? text,
                                    string? file_path = null,
                                    string? file_name = null,
                                    int quoted_msg_id = 0,
                                    string? view_type = null) throws Error {
            return yield send_msg_for (account_id, chat_id, text, file_path,
                                       file_name, quoted_msg_id, view_type);
        }

        /* Same as send_msg but targets an explicit account. Used by
           cross-account forwarding, where the destination lives in a
           different account than the one currently selected. */
        public async int send_msg_for (int acct_id, int chat_id, string? text,
                                        string? file_path = null,
                                        string? file_name = null,
                                        int quoted_msg_id = 0,
                                        string? view_type = null) throws Error {
            string? outgoing_type = view_type;
            if (outgoing_type == null && file_path != null) {
                outgoing_type = AttachmentTypes.infer_outgoing_view_type (file_path, file_name);
            }
            var p = Params.begin ()
                .add_int (acct_id)
                .add_int (chat_id)
                .begin_object ()
                .set_string_member ("text", text)
                .set_string_member ("file", file_path)
                .set_string_member ("filename", file_name)
                /* MessageData spells this field without an underscore, so
                   its JSON name is `viewtype`, not `viewType`. */
                .set_string_member ("viewtype", outgoing_type);
            if (quoted_msg_id > 0) {
                p.set_int_member ("quotedMessageId", quoted_msg_id);
            } else {
                p.set_null_member ("quotedMessageId");
            }
            p.end_object ();
            var result = yield call ("send_msg", p.build ());
            return result != null ? (int) result.get_int () : 0;
        }

        public async int send_message_copy_for (int acct_id, int chat_id, Message message,
                                                bool include_attachment) throws Error {
            return yield send_msg_for (acct_id, chat_id, message.has_text ? message.text : null,
                include_attachment ? message.file_path : null, include_attachment ? message.file_name : null,
                0, message.view_type);
        }

        public async Message? get_draft (int chat_id) throws Error {
            var result = yield call ("get_draft",
                Params.begin ().add_int (account_id).add_int (chat_id).build ());
            if (result == null || result.is_null () ||
                result.get_node_type () != Json.NodeType.OBJECT)
                return null;
            return RpcParsers.parse_message (result.get_object ());
        }

        public async void set_draft (int chat_id, string? text,
                                      string? file_path = null,
                                      string? file_name = null,
                                      int quoted_msg_id = 0,
                                      string? view_type = null) throws Error {
            var p = Params.begin ()
                .add_int (account_id)
                .add_int (chat_id)
                .add_string (text)
                .add_string (file_path)
                .add_string (file_name);
            if (quoted_msg_id > 0) p.add_int (quoted_msg_id);
            else p.add_null ();
            p.add_string (view_type);
            yield call ("misc_set_draft", p.build ());
        }

        public async void remove_draft (int chat_id) throws Error {
            yield call ("remove_draft",
                Params.begin ().add_int (account_id).add_int (chat_id).build ());
        }

        public async void send_edit_request (int msg_id, string new_text) throws Error {
            yield send_edit_request_for (account_id, msg_id, new_text);
        }

        public async void send_edit_request_for (int acct_id, int msg_id,
                                                string new_text) throws Error {
            yield call ("send_edit_request",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int (msg_id)
                    .add_string (new_text)
                    .build ());
        }

        public async void send_reaction (int msg_id, string[] emojis) throws Error {
            yield send_reaction_for (account_id, msg_id, emojis);
        }

        public async void send_reaction_for (int acct_id, int msg_id,
                                            string[] emojis) throws Error {
            yield call ("send_reaction",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int (msg_id)
                    .add_string_array (emojis)
                    .build ());
        }

        public async Json.Object? get_message_reactions_for (int acct_id,
                                                             int msg_id) throws Error {
            return yield call_object ("get_message_reactions",
                Params.begin ().add_int (acct_id).add_int (msg_id).build ());
        }

        public async void set_pinned_message_state (int msg_id,
                                                     bool pinned) throws Error {
            yield call ("set_pinned_message_state",
                Params.begin ()
                    .add_int (account_id)
                    .add_int (msg_id)
                    .add_bool (pinned)
                    .build ());
        }

        public async int[] get_pinned_messages (int chat_id) throws Error {
            return json_int_array (yield call ("get_pinned_messages",
                Params.begin ()
                    .add_int (account_id)
                    .add_int (chat_id)
                    .build ()));
        }

        public async void marknoticed_chat (int chat_id) throws Error {
            yield marknoticed_chat_for (account_id, chat_id);
        }

        public async void marknoticed_chat_for (int acct_id, int chat_id) throws Error {
            yield call_read_state ("marknoticed_chat",
                Params.begin ().add_int (acct_id).add_int (chat_id).build ());
        }

        public bool supports_mark_unread {
            // Only hide the action when Core reports a version before markfresh_chat.
            get { return !RpcInstaller.is_newer_version ("2.48", transport.core_version ?? ""); }
        }

        public async void markfresh_chat (int chat_id) throws Error {
            yield call_read_state ("markfresh_chat",
                Params.begin ().add_int (account_id).add_int (chat_id).build ());
        }

        public async int get_first_unread_message_of_chat (int chat_id) throws Error {
            var result = yield call_read_state ("get_first_unread_message_of_chat",
                Params.begin ().add_int (account_id).add_int (chat_id).build ());
            return result != null && !result.is_null () ? (int) result.get_int () : 0;
        }

        public async void mark_seen_msgs (int[] msg_ids) throws Error {
            yield mark_seen_msgs_for (account_id, msg_ids);
        }

        public async void mark_seen_msgs_for (int acct_id, int[] msg_ids) throws Error {
            yield call_read_state ("markseen_msgs",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int_array (msg_ids)
                    .build ());
        }

        /* Core executes requests concurrently. Finish earlier seen/noticed
           calls before marking unread, and snapshot unread before new seen
           calls. Parameters already contain the account that initiated them. */
        private async Json.Node? call_read_state (string method, Json.Node params) throws Error {
            if (read_state_busy) {
                var resume = new IdleSource ();
                resume.set_callback (call_read_state.callback);
                read_state_waiters.add (resume);
                yield;
            } else {
                read_state_busy = true;
            }
            try {
                return yield call (method, params);
            } finally {
                if (read_state_waiters.length > 0) {
                    var next = read_state_waiters[0];
                    read_state_waiters.remove_index (0);
                    next.attach (MainContext.get_thread_default ());
                } else {
                    read_state_busy = false;
                }
            }
        }

        /**
         * Blocks until the next event from the RPC server.
         * Returns the full event result: { contextId, event: { kind, ... } }
         * This is a global call (not per-account).
         */
        public async Json.Object? get_next_event () throws Error {
            return yield call_object ("get_next_event", Params.begin ().build ());
        }

        public async Json.Array? parse_vcard (string path) throws Error {
            return yield call_array ("parse_vcard", Params.begin ().add_string (path).build ());
        }

        public async Json.Array? import_vcard_contents (int acct_id, string contents) throws Error {
            return yield call_array ("import_vcard_contents",
                Params.begin ().add_int (acct_id).add_string (contents).build ());
        }

        public async string make_vcard (int acct_id, int[] contacts) throws Error {
            return (yield call_string_opt ("make_vcard", Params.begin ()
                .add_int (acct_id).add_int_array (contacts).build ())) ?? "";
        }

        public async Json.Array? get_contact_ids_for (int acct_id, string? query,
                                                      Cancellable? cancel = null) throws Error {
            return yield call_array ("get_contact_ids",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int (0)            /* listFlags: 0 = all known contacts */
                    .add_string (query)
                    .build (), cancel);
        }

        // Bound each reply and keep the order of the requested IDs, including
        // repeated IDs. Core returns a map and rejects the whole batch when
        // a contact has disappeared since the list was read.
        public async GenericArray<Contact> load_contacts_for (int acct_id, int[] ids,
                                                              Cancellable? cancel = null) throws Error {
            var contacts = new GenericArray<Contact> ();
            const int BATCH_SIZE = 256;
            int width = BATCH_SIZE;
            int consecutive_failures = 0;
            bool legacy = false;
            Error? failure = null;
            for (int start = 0; start < ids.length;) {
                int count = int.min (width, ids.length - start);
                try {
                    if (count == 1) {
                        var obj = yield get_contact_for (acct_id, ids[start], cancel);
                        if (obj != null) contacts.add (RpcParsers.parse_contact (ids[start], obj));
                    } else {
                        var map = yield call_object ("get_contacts_by_ids", Params.begin ()
                            .add_int (acct_id).add_int_array (ids[start:start + count]).build (), cancel);
                        if (map == null) throw new IOError.INVALID_DATA ("Invalid contact batch");
                        for (int i = start; i < start + count; i++) {
                            var obj = json_obj (map, ids[i].to_string ());
                            if (obj != null) contacts.add (RpcParsers.parse_contact (ids[i], obj));
                        }
                    }
                    consecutive_failures = 0;
                } catch (IOError.NOT_SUPPORTED e) {
                    if (count == 1) throw e;
                    legacy = true;
                    width = 1;
                    continue;
                } catch (IOError.FAILED e) {
                    // Eight halvings isolate one missing ID. Bound further
                    // retries if the account itself has become unavailable.
                    if (++consecutive_failures >= 16) throw e;
                    if (count > 1) {
                        width = count / 2;
                        continue;
                    }
                    failure = e;
                }
                start += count;
                if (!legacy) width = int.min (BATCH_SIZE, width * 2);
            }
            if (contacts.length == 0 && failure != null) throw failure;
            return contacts;
        }

        public async int create_contact (string email) throws Error {
            return yield create_contact_for (account_id, email);
        }

        public async int create_contact_for (int acct_id, string email) throws Error {
            return yield call_int ("create_contact",
                Params.begin ()
                    .add_int (acct_id)
                    .add_string (email)
                    .add_string (null)
                    .build ());
        }

        public async int lookup_contact (string email) throws Error {
            return yield lookup_contact_for (account_id, email);
        }

        public async int lookup_contact_for (int acct_id, string email) throws Error {
            if (!supports_address_contacts) {
                // Core only lists key contacts. Its query also matches partial
                // names, and multiple identities can share one address.
                string address = email.strip ().down ();
                // get_contact_ids excludes every relay address of this profile.
                foreach (var own in yield get_account_addresses (acct_id)) {
                    if (own.strip ().down () == address) return 1; // Saved Messages
                }
                var ids = yield get_contact_ids_for (acct_id, address);
                int match = 0;
                if (ids == null) return 0;
                for (uint i = 0; i < ids.get_length (); i++) {
                    int id = (int) ids.get_int_element (i);
                    var contact = yield get_contact_for (acct_id, id);
                    if (contact == null || json_str (contact, "address")?.down () != address) continue;
                    if (match != 0 && match != id)
                        throw new IOError.INVALID_ARGUMENT (
                            _("Several contacts share this address. Select a contact by name."));
                    match = id;
                }
                return match;
            }
            var result = yield call ("lookup_contact_id_by_addr",
                Params.begin ().add_int (acct_id).add_string (email).build ());
            if (result == null || result.is_null ()) return 0;
            return (int) result.get_int ();
        }

        public async int get_or_create_contact (string email) throws Error {
            return yield get_or_create_contact_for (account_id, email);
        }

        public async int get_or_create_contact_for (int acct_id, string email) throws Error {
            int contact_id = yield lookup_contact_for (acct_id, email);
            if (contact_id == 0) {
                if (!supports_address_contacts)
                    throw new IOError.NOT_FOUND (
                        _("Contact not found. Ask them for an invite link or QR code."));
                contact_id = yield create_contact_for (acct_id, email);
            }
            return contact_id;
        }

        public async int get_or_create_chat_by_contact (int contact_id) throws Error {
            return yield get_or_create_chat_by_contact_for (account_id, contact_id);
        }

        public async int get_or_create_chat_by_contact_for (int acct_id,
                                                             int contact_id) throws Error {
            int chat_id = yield get_chat_id_by_contact_for (acct_id, contact_id);
            if (chat_id > 0) return chat_id;

            return yield call_int ("create_chat_by_contact_id",
                Params.begin ().add_int (acct_id).add_int (contact_id).build ());
        }

        public async int get_chat_id_by_contact_for (int acct_id,
                                                      int contact_id) throws Error {
            var result = yield call ("get_chat_id_by_contact_id",
                Params.begin ().add_int (acct_id).add_int (contact_id).build ());
            return result == null || result.is_null () ? 0 : (int) result.get_int ();
        }

        public async int create_group (string name, bool protect = true) throws Error {
            return yield call_int ("create_group_chat",
                Params.begin ()
                    .add_int (account_id)
                    .add_string (name)
                    .add_bool (protect)
                    .build ());
        }

        public async int create_broadcast (string name) throws Error {
            return yield call_int ("create_broadcast",
                Params.begin ()
                    .add_int (account_id)
                    .add_string (name)
                    .build ());
        }

        public async void leave_group (int chat_id) throws Error {
            yield call ("leave_group",
                Params.begin ().add_int (account_id).add_int (chat_id).build ());
        }

        public async void delete_chat (int chat_id, int acct_id = 0) throws Error {
            yield call ("delete_chat",
                Params.begin ().add_int (acct_id > 0 ? acct_id : account_id)
                    .add_int (chat_id).build ());
        }

        /* Accept an incoming contact-request chat: the chat leaves the
           "request" state and normal messaging is unlocked. */
        public async void accept_chat (int chat_id) throws Error {
            yield call ("accept_chat",
                Params.begin ().add_int (account_id).add_int (chat_id).build ());
        }

        // Groups are deleted by this RPC; use an explicit Delete Chat confirmation.
        public async void block_chat (int chat_id) throws Error {
            yield call ("block_chat",
                Params.begin ().add_int (account_id).add_int (chat_id).build ());
        }

        public async void block_contact (int contact_id) throws Error {
            yield call ("block_contact",
                Params.begin ().add_int (account_id).add_int (contact_id).build ());
        }

        public async Json.Array? get_blocked_contacts (int acct_id) throws Error {
            return yield call_array ("get_blocked_contacts",
                Params.begin ().add_int (acct_id).build ());
        }

        public async void unblock_contact (int contact_id, int acct_id = 0) throws Error {
            yield call ("unblock_contact",
                Params.begin ().add_int (acct_id > 0 ? acct_id : account_id)
                    .add_int (contact_id).build ());
        }

        public async void change_contact_name (int contact_id, string name) throws Error {
            yield call ("change_contact_name",
                Params.begin ()
                    .add_int (account_id)
                    .add_int (contact_id)
                    .add_string (name)
                    .build ());
        }

        /* Mute a chat's notifications: seconds > 0 mutes for that long,
           seconds < 0 mutes forever, 0 unmutes. Core tracks the deadline
           itself and reports the result as the boolean isMuted. */
        public async void set_chat_mute_duration (int chat_id, int seconds) throws Error {
            var p = Params.begin ()
                .add_int (account_id)
                .add_int (chat_id)
                .begin_object ();
            if (seconds > 0) {
                p.set_string_member ("kind", "Until");
                p.set_int_member ("duration", seconds);
            } else {
                p.set_string_member ("kind", seconds < 0 ? "Forever" : "NotMuted");
            }
            yield call ("set_chat_mute_duration", p.end_object ().build ());
        }

        public async void set_chat_visibility (int chat_id, string visibility) throws Error {
            yield set_chat_visibility_for (account_id, chat_id, visibility);
        }

        public async void set_chat_visibility_for (int acct_id, int chat_id, string visibility) throws Error {
            yield call ("set_chat_visibility",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int (chat_id)
                    .add_string (visibility)
                    .build ());
        }

        /**
         * Message ids of the given viewtypes (at most three) in a chat,
         * or in any chat of the account when chat_id <= 0. This is a
         * metadata-only database query in core — nothing is downloaded.
         * The result is sorted oldest first; callers wanting newest-first
         * must reverse it.
         */
        public async int[] get_chat_media (int chat_id,
                                            string[] types) throws Error {
            var p = Params.begin ().add_int (account_id);
            if (chat_id > 0) p.add_int (chat_id);
            else p.add_null ();
            /* The RPC takes exactly three viewtype slots. */
            for (int i = 0; i < 3; i++) {
                p.add_string (i < types.length ? types[i] : null);
            }

            return json_int_array (yield call ("get_chat_media", p.build ()));
        }

        public async void delete_messages (int[] msg_ids) throws Error {
            yield delete_messages_for (account_id, msg_ids);
        }

        public async void delete_messages_for (int acct_id, int[] msg_ids) throws Error {
            yield call ("delete_messages",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int_array (msg_ids)
                    .build ());
        }

        public async void forward_messages (int[] msg_ids, int chat_id) throws Error {
            yield forward_messages_for (account_id, msg_ids, chat_id);
        }

        public async void forward_messages_for (int acct_id, int[] msg_ids,
                                               int chat_id) throws Error {
            yield call ("forward_messages",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int_array (msg_ids)
                    .add_int (chat_id)
                    .build ());
        }

        public bool is_retrying_message_for (int acct_id, int msg_id) {
            return pending_retries.contains ("%d:%d".printf (acct_id, msg_id));
        }

        /* Resend accepts delivered and pending messages too. A Retry action
           must recheck core's current state, not trust a cached row/dialog.
           Lock across the check and resend, scoped to the originating profile. */
        public async bool retry_failed_message_for (int acct_id, int msg_id) throws Error {
            if (acct_id <= 0 || msg_id <= 0
                    || is_retrying_message_for (acct_id, msg_id)) return false;
            string key = "%d:%d".printf (acct_id, msg_id);
            pending_retries.insert (key, true);
            try {
                var msg = yield fetch_message_for (acct_id, msg_id);
                if (msg == null || !msg.can_retry) return false;
                yield call ("resend_messages", Params.begin ()
                    .add_int (acct_id).add_int_array ({ msg_id }).build ());
                return true;
            } finally {
                pending_retries.remove (key);
            }
        }

        public async void delete_messages_for_all (int[] msg_ids) throws Error {
            yield delete_messages_for_all_for (account_id, msg_ids);
        }

        public async void delete_messages_for_all_for (int acct_id, int[] msg_ids) throws Error {
            yield call ("delete_messages_for_all",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int_array (msg_ids)
                    .build ());
        }

        public async bool can_delete_messages_for_everyone_for (int acct_id, int[] msg_ids) throws Error {
            if (msg_ids.length == 0) return false;
            var messages = yield get_messages_for (acct_id, msg_ids);
            if (messages == null) return false;
            int chat_id = MessageDeletion.common_chat (messages, msg_ids);
            if (chat_id == 0) return false;
            var chat = yield get_full_chat_by_id_for (acct_id, chat_id);
            return chat != null && MessageDeletion.can_delete_in_chat (chat);
        }

        public async Json.Object? get_contact_for (int acct_id, int contact_id,
                                                   Cancellable? cancel = null) throws Error {
            return yield call_object ("get_contact",
                Params.begin ().add_int (acct_id).add_int (contact_id).build (), cancel);
        }

        public async string? get_contact_encryption_info (int acct_id, int contact_id,
                                                           Cancellable cancel) throws Error {
            return yield call_string_opt ("get_contact_encryption_info",
                Params.begin ().add_int (acct_id).add_int (contact_id).build (), cancel);
        }

        public bool can_add_members_directly (bool is_channel) {
            if (!is_channel) return true;
            // Since Core 2.24, channel subscribers must join through an invite.
            string version = transport.core_version ?? "";
            return RpcInstaller.is_newer_version (version, "0")
                && RpcInstaller.is_newer_version ("2.24", version);
        }

        public async void add_contact_to_chat (int chat_id, int contact_id) throws Error {
            yield call ("add_contact_to_chat",
                Params.begin ()
                    .add_int (account_id)
                    .add_int (chat_id)
                    .add_int (contact_id)
                    .build ());
        }

        public async void remove_contact_from_chat (int chat_id, int contact_id) throws Error {
            yield call ("remove_contact_from_chat",
                Params.begin ()
                    .add_int (account_id)
                    .add_int (chat_id)
                    .add_int (contact_id)
                    .build ());
        }

        public async void set_chat_profile_image (int chat_id, string image_path) throws Error {
            yield call ("set_chat_profile_image",
                Params.begin ()
                    .add_int (account_id)
                    .add_int (chat_id)
                    .add_string (image_path)
                    .build ());
        }

        public async void set_chat_name (int chat_id, string name) throws Error {
            yield call ("set_chat_name",
                Params.begin ()
                    .add_int (account_id)
                    .add_int (chat_id)
                    .add_string (name)
                    .build ());
        }

        public async void set_chat_ephemeral_timer (int chat_id, int timer) throws Error {
            yield set_chat_ephemeral_timer_for (account_id, chat_id, timer);
        }

        public async void set_chat_ephemeral_timer_for (int acct_id,
                                                        int chat_id, int timer) throws Error {
            yield call ("set_chat_ephemeral_timer",
                Params.begin ()
                    .add_int (acct_id)
                    .add_int (chat_id)
                    .add_int (timer)
                    .build ());
        }

    }
}
