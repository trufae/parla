using Dc;

private void test_photo_formats () {
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/a.JPG") == "Image");
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/a.jpeg") == "Image");
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/a.jpe") == "Image");
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/a.WEBP") == "Image");
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/a.png") == "Image");
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/blob", "photo.JPG") == "Image");
}

private void test_regular_attachments () {
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/a.gif") == null);
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/a.webm") == null);
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/audio.ogg") == null);
    assert (AttachmentTypes.infer_outgoing_view_type (null) == null);
}

private void test_webxdc_apps () {
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/poll.xdc") == "Webxdc");
    assert (AttachmentTypes.infer_outgoing_view_type (
        "/tmp/blob-without-extension", "chess.XDC") == "Webxdc");
}

private void test_vcards () {
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/contact.vcf") == "Vcard");
    assert (AttachmentTypes.infer_outgoing_view_type ("/tmp/blob", "CONTACT.VCF") == "Vcard");
    assert (AttachmentTypes.is_vcard (null, null, "TEXT/VCARD; charset=utf-8"));
    assert (!AttachmentTypes.is_vcard ("contact.vcf.txt", null, "text/plain"));
}

private void test_tgs_stickers () {
    assert (AttachmentTypes.is_tgs ("/tmp/sticker.TGS"));
    assert (AttachmentTypes.is_tgs ("/tmp/blob", "sticker.tgs"));
    assert (AttachmentTypes.is_tgs ("/tmp/blob", null, "APPLICATION/X-TGSTICKER; charset=binary"));
    assert (!AttachmentTypes.is_tgs ("sticker.tgs.zip", null, "application/gzip"));
    assert (!AttachmentTypes.is_tgs (null));
}

public int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/attachment-types/vcard", test_vcards);
    Test.add_func ("/attachment-types/photos", test_photo_formats);
    Test.add_func ("/attachment-types/webxdc", test_webxdc_apps);
    Test.add_func ("/attachment-types/regular", test_regular_attachments);
    Test.add_func ("/attachment-types/tgs", test_tgs_stickers);
    return Test.run ();
}
