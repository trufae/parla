"use strict";

let peer;
let microphone;
let speaker;
const windowsBridge = globalThis.chrome?.webview;
const reportState = state => {
    if (windowsBridge) windowsBridge.postMessage(state);
    else webkit.messageHandlers.parlaCall.postMessage(state);
};

async function callSecurity(connection) {
    const info = {};
    try {
        const stats = await connection.getStats();
        const transports = [...stats.values()].filter(
            item => item.type === "transport" && item.dtlsState === "connected");
        if (transports.length > 1) return info;
        const transport = transports[0];
        if (transport) {
            if (typeof transport.srtpCipher === "string")
                info.srtpCipher = transport.srtpCipher;
            const cert = stats.get(transport.remoteCertificateId);
            if (cert?.type === "certificate" && cert.fingerprintAlgorithm?.toLowerCase() === "sha-256")
                info.peerSha256 = cert.fingerprint.replaceAll(":", "").toLowerCase();
        }
    } catch { /* Stats can be incomplete or unavailable in embedded WebKit. */ }

    if (!info.peerSha256) {
        try {
            const audio = connection.getSenders().find(sender => sender.track?.kind === "audio");
            const der = audio?.transport?.getRemoteCertificates?.()[0];
            if (der?.byteLength) {
                const hash = await crypto.subtle.digest("SHA-256", der);
                info.peerSha256 = Array.from(new Uint8Array(hash),
                    byte => byte.toString(16).padStart(2, "0")).join("");
            }
        } catch { /* Leave verification unavailable if the certificate is inaccessible. */ }
    }
    return info;
}

async function startCall(ice, offer) {
    const iceServers = JSON.parse(ice).map(({urls, username, credential}) => ({
        urls, username: username ?? undefined, credential: credential ?? undefined,
    }));
    peer = new RTCPeerConnection({iceServers, bundlePolicy: "max-bundle"});
    let generation = 0;
    peer.onconnectionstatechange = async ({target}) => {
        const current = ++generation;
        if (target.connectionState !== "connected") return reportState(target.connectionState);
        // Supply the certificate before Parla unmutes. A stalled stats request
        // must not hold up an otherwise connected call indefinitely.
        let timer;
        const info = await Promise.race([
            callSecurity(target),
            new Promise(resolve => { timer = setTimeout(() => resolve({}), 1500); }),
        ]);
        clearTimeout(timer);
        if (current === generation && target === peer && target.connectionState === "connected")
            reportState("connected:" + JSON.stringify(info));
    };
    peer.ontrack = ({track}) => {
        if (track.kind !== "audio") return;
        speaker = document.createElement("audio");
        speaker.srcObject = new MediaStream([track]);
        speaker.play().catch(() => reportState("failed"));
    };

    if (offer !== null) {
        await peer.setRemoteDescription({type: "offer", sdp: offer});
        for (const transceiver of peer.getTransceivers()) {
            if (transceiver.receiver.track.kind === "video")
                transceiver.direction = "inactive";
        }
    }

    const stream = await navigator.mediaDevices.getUserMedia({audio: true});
    if (peer.signalingState === "closed") {
        stream.getTracks().forEach(track => track.stop());
        return null;
    }
    microphone = stream.getAudioTracks()[0];
    microphone.onended = () => reportState("failed");
    microphone.enabled = false;
    peer.addTrack(microphone, stream);

    const description = offer === null ? await peer.createOffer() : await peer.createAnswer();
    await peer.setLocalDescription(description);
    await new Promise(resolve => {
        const finish = () => {
            clearTimeout(timeout);
            peer.removeEventListener("icegatheringstatechange", check);
            resolve();
        };
        const check = () => {
            if (peer.iceGatheringState === "complete") finish();
        };
        const timeout = setTimeout(finish, 8000);
        peer.addEventListener("icegatheringstatechange", check);
        check();
    });
    return peer.localDescription.sdp;
}

function setCallAnswer(sdp) {
    return peer.setRemoteDescription({type: "answer", sdp});
}

function setCallMuted(muted) {
    if (microphone) microphone.enabled = !muted;
}

function stopCall() {
    microphone?.stop();
    peer?.close();
    if (speaker) speaker.srcObject = null;
}


if (windowsBridge) {
    windowsBridge.addEventListener("message", async ({data}) => {
        try {
            switch (data.type) {
            case "start": {
                const sdp = await startCall(data.ice, data.offer);
                if (sdp !== null) windowsBridge.postMessage(sdp);
                break;
            }
            case "answer":
                await setCallAnswer(data.sdp);
                break;
            case "mute":
                setCallMuted(data.muted);
                break;
            }
        } catch {
            reportState("failed");
        }
    });
    windowsBridge.postMessage("ready");
}
