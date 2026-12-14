namespace Dc.VerificationCode {
    // Keep this order stable so different Parla releases display the same code.
    private const string[] EMOJIS = {
        "🍎", "🍐", "🍊", "🍋", "🍌", "🍉", "🍇", "🍓",
        "🍒", "🍍", "🥝", "🥑", "🥕", "🌽", "🍄", "🥨",
        "🐶", "🐱", "🐭", "🐰", "🦊", "🐻", "🐼", "🐨",
        "🐯", "🦁", "🐮", "🐷", "🐸", "🐵", "🐔", "🐧",
        "🦉", "🦋", "🐝", "🐢", "🐙", "🐳", "🦀", "🐌",
        "🌵", "🌴", "🌻", "🌈", "⭐", "⚡", "🔥", "💧",
        "⚽", "🏀", "🎾", "🎲", "🎸", "🎺", "🥁", "🎈",
        "🚲", "🚀", "🚁", "⛵", "🚂", "⌛", "💡", "🔑"
    };

    internal string from_text (string text, int per_row) {
        var checksum = new Checksum (ChecksumType.SHA256);
        checksum.update (text.data, text.length);
        uint8 digest[32];
        size_t length = digest.length;
        checksum.get_digest (digest, ref length);

        var code = new StringBuilder ();
        for (int i = 0; i < 2 * per_row; i++) {
            if (i > 0) code.append (i == per_row ? "\n" : " ");
            code.append (EMOJIS[digest[i] & 63]);
        }
        return code.str;
    }
}

namespace Dc {
    internal class CallVerification {
        private class Endpoint {
            public string fingerprint;
            public string ufrag;

            // Parla bundles all tracks on one transport. Accept repeated
            // identical attributes, but never choose between conflicting ones.
            public static Endpoint? parse (string sdp) {
                if (sdp.length > 65536) return null;
                string? fingerprint = null;
                string? ufrag = null;
                foreach (string line in sdp.split ("\n")) {
                    if (line.has_prefix ("a=fingerprint:")) {
                        string value = line.substring ("a=fingerprint:".length).strip ().ascii_down ();
                        if (!Regex.match_simple ("\\Asha-256 +(?:[0-9a-f]{2}:){31}[0-9a-f]{2}\\z", value))
                            return null;
                        string hex = value.substring ("sha-256 ".length).strip ().replace (":", "");
                        if (fingerprint != null && fingerprint != hex) return null;
                        fingerprint = hex;
                    } else if (line.has_prefix ("a=ice-ufrag:")) {
                        string value = line.substring ("a=ice-ufrag:".length).strip ();
                        if (!Regex.match_simple ("\\A[A-Za-z0-9+/]{4,256}\\z", value) ||
                            (ufrag != null && ufrag != value)) return null;
                        ufrag = value;
                    }
                }
                if (fingerprint == null || ufrag == null) return null;
                return new Endpoint () { fingerprint = fingerprint, ufrag = ufrag };
            }
        }

        private Endpoint? local;
        private Endpoint? remote;

        public void set_local (string sdp) {
            local = Endpoint.parse (sdp);
        }

        public void set_remote (string sdp) {
            remote = Endpoint.parse (sdp);
        }

        // GStreamer reports encoder names, browsers report SRTP profile names.
        private static string? algorithm (string cipher) {
            switch (cipher) {
            case "aes-128-icm/hmac-sha1-80":
            case "SRTP_AES128_CM_SHA1_80":
            case "SRTP_AES128_CM_HMAC_SHA1_80":
            case "AES_CM_128_HMAC_SHA1_80":
                return "AES-128-CTR · HMAC-SHA1-80";
            case "aes-128-icm/hmac-sha1-32":
            case "SRTP_AES128_CM_SHA1_32":
            case "SRTP_AES128_CM_HMAC_SHA1_32":
            case "AES_CM_128_HMAC_SHA1_32":
                return "AES-128-CTR · HMAC-SHA1-32";
            case "aes-128-gcm/null":
            case "SRTP_AEAD_AES_128_GCM":
            case "AEAD_AES_128_GCM":
                return "AES-128-GCM";
            case "aes-256-gcm/null":
            case "SRTP_AEAD_AES_256_GCM":
            case "AEAD_AES_256_GCM":
                return "AES-256-GCM";
            default:
                return null;
            }
        }

        // False means a definite certificate mismatch. Missing data can never
        // produce a comparison code, but does not indicate a mismatch.
        public bool check (string data, bool incoming, out string? cipher, out string? code) {
            cipher = code = null;
            Json.Node? node;
            try {
                node = Json.from_string (data);
            } catch (Error e) {
                return true;
            }
            if (node == null || node.get_node_type () != Json.NodeType.OBJECT) return true;
            var info = node.get_object ();
            cipher = algorithm (info.get_string_member_with_default ("srtpCipher", ""));
            string observed = info.get_string_member_with_default ("peerSha256", "");
            if (remote == null || !Regex.match_simple ("\\A[0-9a-f]{64}\\z", observed))
                return true;
            if (remote.fingerprint != observed) return false;
            if (local == null) return true;

            // Use offer/answer order on both devices. Public ICE username
            // fragments distinguish calls even when a DTLS certificate is reused.
            var caller = incoming ? remote : local;
            var callee = incoming ? local : remote;
            string pair = string.join ("\n", "Parla call verification v1",
                caller.fingerprint, caller.ufrag, callee.fingerprint, callee.ufrag);
            code = VerificationCode.from_text (pair, 4);
            return true;
        }
    }
}
