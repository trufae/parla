const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const {webcrypto} = require("node:crypto");

const source = fs.readFileSync(process.argv[2], "utf8");
const fingerprint = Array(32).fill("AB").join(":");
const transport = {type: "transport", dtlsState: "connected",
    remoteCertificateId: "peer", srtpCipher: "AEAD_AES_256_GCM",
    dtlsCipher: "TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256"};
const stats = new Map([
    ["audio", transport],
    ["peer", {type: "certificate", fingerprintAlgorithm: "sha-256", fingerprint}],
]);

async function testBridge(windows) {
    const sent = [];
    const bridge = {
        postMessage(value) { sent.push(value); },
        addEventListener() {},
    };
    const peer = {
        connectionState: "connected",
        iceGatheringState: "complete",
        addTrack() {}, addEventListener() {}, removeEventListener() {},
        async createOffer() { return {sdp: "test offer"}; },
        async setLocalDescription(description) { this.localDescription = description; },
        async getStats() { return stats; },
    };
    const context = vm.createContext({
        crypto: webcrypto, setTimeout, clearTimeout,
        chrome: windows ? {webview: bridge} : undefined,
        webkit: windows ? undefined : {messageHandlers: {parlaCall: bridge}},
        RTCPeerConnection: function () { return peer; },
        navigator: {mediaDevices: {async getUserMedia() {
            return {getAudioTracks() { return [{}]; }};
        }}},
    });
    vm.runInContext(source, context);
    assert.equal(await context.startCall("[]", null), "test offer");
    sent.length = 0;
    await peer.onconnectionstatechange({target: peer});
    assert.equal(sent.length, 1);
    assert.ok(sent[0].startsWith("connected:"));
    assert.deepEqual(JSON.parse(sent[0].slice(10)), {
        peerSha256: "ab".repeat(32), srtpCipher: transport.srtpCipher,
    });

    // A disconnected call must not receive results from its old transport.
    let resolveStats;
    peer.getStats = () => new Promise(resolve => { resolveStats = resolve; });
    const pending = peer.onconnectionstatechange({target: peer});
    peer.connectionState = "disconnected";
    await peer.onconnectionstatechange({target: peer});
    resolveStats(stats);
    await pending;
    assert.equal(sent.at(-1), "disconnected");

    // An embedded browser may supply the certificate without transport stats.
    peer.getStats = async () => { throw new Error("unavailable"); };
    peer.getSenders = () => [{track: {kind: "audio"}, transport: {
        getRemoteCertificates: () => [new Uint8Array([97, 98, 99]).buffer],
    }}];
    const info = await context.callSecurity(peer);
    assert.equal(info.peerSha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    assert.equal(info.srtpCipher, undefined);
    peer.getSenders = () => [];
    assert.equal(JSON.stringify(await context.callSecurity(peer)), "{}");
}

Promise.all([testBridge(false), testBridge(true)]).catch(error => {
    console.error(error);
    process.exitCode = 1;
});
