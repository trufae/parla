using Dc;

// The native loopback test uses the same verification path as the dialog.
public string check_call_security (string offer, string answer, bool incoming, string data) {
    var verification = new CallVerification ();
    verification.set_local (incoming ? answer : offer);
    verification.set_remote (incoming ? offer : answer);
    string? cipher, code;
    assert (verification.check (data, incoming, out cipher, out code));
    assert (cipher != null && cipher.has_prefix ("AES-"));
    assert (code != null && code.split ("\n").length == 2);
    return cipher + "\n" + code;
}

public void test_call_verification () {
    string alice = string.nfill (31, 'a').replace ("a", "AB:") + "AB";
    string bob = alice.replace ("AB", "cd");
    string offer = "v=0\r\na=fingerprint:sha-256 " + alice + "\r\na=ice-ufrag:AB+1\r\n";
    string answer = "v=0\nm=audio 9 UDP/TLS/RTP/SAVPF 111\na=ice-ufrag:wy/2\na=fingerprint:SHA-256 " + bob + "\n";
    string linux_info = """{"srtpCipher":"aes-128-icm/hmac-sha1-80","peerSha256":"%s"}"""
        .printf (bob.replace (":", ""));
    string web_info = """{"srtpCipher":"SRTP_AES128_CM_HMAC_SHA1_80","peerSha256":"%s"}"""
        .printf (alice.replace (":", "").down ());
    var caller = new CallVerification ();
    var callee = new CallVerification ();
    caller.set_local (offer);
    caller.set_remote (answer);
    callee.set_remote (offer);
    callee.set_local (answer);
    string? cipher, code, other;
    assert (caller.check (linux_info, false, out cipher, out code));
    assert (cipher == "AES-128-CTR · HMAC-SHA1-80");
    assert (code == "🐸 🐰 🎾 🍎\n🦋 🍒 🐵 💡");
    assert (callee.check (web_info, true, out cipher, out other));
    assert (cipher == "AES-128-CTR · HMAC-SHA1-80" && other == code);
    assert (callee.check (web_info.replace ("_HMAC", ""), true, out cipher, out other));
    assert (cipher == "AES-128-CTR · HMAC-SHA1-80" && other == code);

    // Both endpoints' certificates contribute to the code.
    caller.set_local (offer.replace (alice, bob));
    assert (caller.check (linux_info, false, out cipher, out other) && other != null && other != code);
    caller.set_local (offer);
    caller.set_remote (answer.replace (bob, alice));
    assert (caller.check (web_info, false, out cipher, out other) && other != null && other != code);

    // Repeated BUNDLE attributes agree. Another call with the same
    // certificates must still get a fresh code.
    caller.set_remote (answer + "a=fingerprint:sha-256 " + bob.up () + "\na=ice-ufrag:wy/2\n");
    assert (caller.check (linux_info, false, out cipher, out other) && other == code);
    caller.set_remote (answer.replace ("wy/2", "wy/3"));
    assert (caller.check (linux_info, false, out cipher, out other) && other != null && other != code);
    assert (!caller.check (web_info, false, out cipher, out other) && other == null);

    // Verification and the negotiated cipher can be unavailable independently.
    assert (caller.check ("""{"srtpCipher":"AEAD_AES_256_GCM"}""", false, out cipher, out other));
    assert (cipher == "AES-256-GCM" && other == null);
    assert (caller.check (linux_info.replace ("aes-128-icm/hmac-sha1-80", "unknown"),
                          false, out cipher, out other) && cipher == null && other != null);
    foreach (string missing in new string[] { "{}", "[]", "invalid", """{"peerSha256":"cd"}""" }) {
        assert (caller.check (missing, false, out cipher, out other) && cipher == null && other == null);
    }
    foreach (string invalid in new string[] {
        "v=0\n", answer.replace ("SHA-256", "SHA-1"), answer.replace (bob, "01:02"),
        answer + "a=ice-ufrag:abcd\n", answer + "a=fingerprint:sha-256 " + alice + "\n"
    }) {
        caller.set_remote (invalid);
        assert (caller.check (linux_info, false, out cipher, out other) && other == null);
    }
}
