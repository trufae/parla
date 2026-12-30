/* Exercise Parla's actual RPC client against two isolated profiles without
 * starting network I/O. Both Saved Messages chats can have the same ID. */
using Dc;

private async int check_forward_core (string server, string folder) {
    var rpc = new RpcClient ();
    try {
        yield rpc.start ({ server }, null, Path.build_filename (folder, "accounts"));
        int src = yield rpc.add_account ();
        int dst = yield rpc.add_account ();
        foreach (int id in new int[] { src, dst }) {
            try {
                yield rpc.call ("add_pseudo_transport", Params.begin ().add_int (id)
                    .add_string ("profile%d@example.invalid".printf (id)).build ());
            } catch (IOError.NOT_SUPPORTED e) {
                stdout.printf ("Offline forwarding requires Core's add_pseudo_transport test API.\n");
                yield rpc.stop_gracefully ();
                return 77;
            }
        }
        int from = yield rpc.get_or_create_chat_by_contact_for (src, 1);
        int to = yield rpc.get_or_create_chat_by_contact_for (dst, 1);
        string file = Path.build_filename (folder, "test.txt");
        FileUtils.set_contents (file, "payload");
        int first = yield rpc.send_msg_for (src, from, "first");
        int last = yield rpc.send_msg_for (src, from, "caption", file);
        FileUtils.unlink (file);
        var original = yield rpc.fetch_message_for (src, last);

        // A profile switch must not redirect the batch. Core orders messages
        // by their original timestamps, even with a reversed selection.
        rpc.account_id = dst;
        yield rpc.forward_messages_to_account (src, { last, first }, dst, to);
        var ids = yield rpc.get_message_ids_for (dst, to);
        assert (ids.get_length () == 2);
        var text = yield rpc.fetch_message_for (dst, (int) ids.get_int_element (0));
        var attachment = yield rpc.fetch_message_for (dst, (int) ids.get_int_element (1));
        assert (text.is_forwarded && text.text == "first");
        assert (attachment.is_forwarded && attachment.text == "caption");
        assert (attachment.file_path != original.file_path);
        string contents;
        FileUtils.get_contents (attachment.file_path, out contents);
        assert (contents == "payload");
        assert ((yield rpc.get_message_ids_for (src, from)).get_length () == 2);
        // Core can commit the first message before failing to copy the
        // second blob. A missing attachment must fail before either is sent.
        File.new_for_path (original.file_path).delete ();
        bool failed = false;
        try {
            yield rpc.forward_messages_to_account (src, { first, last }, dst, to);
        } catch (IOError.NOT_FOUND e) {
            failed = true;
        }
        assert (failed);
        assert ((yield rpc.get_message_ids_for (dst, to)).get_length () == 2);
        FileUtils.get_contents (attachment.file_path, out contents);
        assert (contents == "payload");
        yield rpc.stop_gracefully ();
        return 0;
    } catch (Error e) {
        error ("Forwarding across profiles: %s", e.message);
    } finally {
        rpc.stop ();
    }
}

public int run_forward_core_test (string server, string folder) {
    var loop = new MainLoop ();
    int status = 1;
    check_forward_core.begin (server, folder, (obj, res) => {
        status = check_forward_core.end (res);
        loop.quit ();
    });
    loop.run ();
    return status;
}
