import Foundation

extension WebSocketServer {
    func withCurrentClipboard(_ work: @escaping () -> Void) {
        guard let prepare = onPrepareClipboardSync else { work(); return }
        DispatchQueue.main.async { [weak self] in
            prepare()
            self?.queue.async(execute: work)
        }
    }

    func clearClipboardPairing() {
        clipboardOrdering.reset(); clipboardText = nil; clipboardImage = nil
        receivedShares.removeAll()
        sharesBeingDelivered.removeAll()
        stateLock.lock(); clipboardEventSnapshot = nil; stateLock.unlock()
        try? FileManager.default.removeItem(at: clipboardCheckpointURL)
    }

    func saveClipboardCheckpoint() {
        stateLock.lock(); clipboardEventSnapshot = clipboardOrdering.head?.event; stateLock.unlock()
        guard let value = clipboardOrdering.checkpoint, let data = try? JSONEncoder().encode(value) else { return }
        do {
            try FileManager.default.createDirectory(at: clipboardCheckpointURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: clipboardCheckpointURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: clipboardCheckpointURL.path)
        } catch { onLog?("Could not save clipboard version") }
    }

    func isCurrentClipboardEvent(_ event: String) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return clipboardEventSnapshot == event
    }

    func clipboardState() -> [String: Any] {
        var json: [String: Any] = ["type": "clipboard_state"]
        if let head = clipboardOrdering.head { json.merge(head.fields) { _, new in new } }
        let available = clipboardOrdering.head?.kind == "empty" ||
            (clipboardText.map(SyncProtocol.sha256Hex) == clipboardOrdering.head?.hash && clipboardText != nil) ||
            (clipboardImage?.sha256 == clipboardOrdering.head?.hash && clipboardImage != nil)
        json["clipAvailable"] = available ? 1 : 0
        return json
    }

    func broadcastClipboard(_ stamp: ClipboardStamp, targetPeerID: String? = nil, excluding peerID: String? = nil) {
        if stamp.kind == "text", let text = clipboardText, SyncProtocol.sha256Hex(text) == stamp.hash {
            var payload = stamp.fields
            payload.merge(["type": "clipboard", "text": text, "hash": stamp.hash, "eventId": stamp.event,
                           "originId": stamp.origin, "timestamp": stamp.time]) { _, new in new }
            broadcastText(payload, targetPeerId: targetPeerID, excludePeerID: peerID)
        } else if stamp.kind == "image", let image = clipboardImage, image.sha256 == stamp.hash {
            broadcastImage(image, targetPeerID: targetPeerID, excluding: peerID, clipboard: stamp)
            // Bluetooth can't carry the image, but its phones still need the new clipboard version
            // so their ordering stays current and they don't later re-send older content.
            if let fields = Self.btFields(from: clipboardState()) {
                for session in bluetoothConnector.authenticatedSessions {
                    guard session.peerID != peerID, targetPeerID == nil || session.peerID == targetPeerID else { continue }
                    session.sendFrame(fields)
                }
            }
        } else {
            broadcastText(clipboardState(), targetPeerId: targetPeerID, excludePeerID: peerID)
        }
    }

    func sendClipboardSnapshot(peerID: String, images: Bool, reply: ([String: Any]) -> Void) {
        guard let head = clipboardOrdering.head else { reply(clipboardState()); return }
        if head.kind == "text", let text = clipboardText, SyncProtocol.sha256Hex(text) == head.hash {
            var json = head.fields; json["type"] = "clipboard"; json["text"] = text
            reply(json)
        } else if head.kind == "image", images, let image = clipboardImage, image.sha256 == head.hash {
            broadcastImage(image, targetPeerID: peerID, clipboard: head)
        } else { reply(clipboardState()) }
    }

    func handleClipboardControl(_ json: [String: Any], peerID: String, images: Bool, reply: @escaping ([String: Any]) -> Void) {
        withCurrentClipboard { [weak self] in
            guard let self, self.rosterManager.peers[peerID] != nil else { return }
            if json["type"] as? String == "clipboard_request" {
                if json["requestEvent"] as? String == self.clipboardOrdering.head?.event {
                    self.sendClipboardSnapshot(peerID: peerID, images: images, reply: reply)
                } else { reply(self.clipboardState()) }
                return
            }
            guard let remote = try? ClipboardStamp.parse(json) else {
                self.sendClipboardSnapshot(peerID: peerID, images: images, reply: reply)
                return
            }
            if remote == self.clipboardOrdering.head {
                if self.clipboardState()["clipAvailable"] as? Int == 0 && (json["clipAvailable"] as? Int ?? 1) == 1 && remote.kind != "empty" {
                    if images || remote.kind == "text" { reply(["type": "clipboard_request", "requestEvent": remote.event]) }
                } else { reply(self.clipboardState()) }
                return
            }
            if let local = self.clipboardOrdering.head, local >= remote {
                self.sendClipboardSnapshot(peerID: peerID, images: images, reply: reply)
            } else if remote.kind == "empty" || remote.fingerprint == self.clipboardOrdering.head?.fingerprint {
                self.clipboardOrdering.receive(remote)
                if remote.kind == "empty" { self.clipboardText = nil; self.clipboardImage = nil }
                self.saveClipboardCheckpoint()
                self.broadcastText(self.clipboardState(), excludePeerID: peerID)
                if remote.kind != "empty", self.clipboardState()["clipAvailable"] as? Int == 0,
                   (json["clipAvailable"] as? Int ?? 1) == 1, images || remote.kind == "text" {
                    reply(["type": "clipboard_request", "requestEvent": remote.event])
                } else { reply(self.clipboardState()) }
            } else if (json["clipAvailable"] as? Int ?? 1) == 1 && (images || remote.kind == "text") {
                reply(["type": "clipboard_request", "requestEvent": remote.event])
            }
        }
    }

    func receivedClipboard(text: String?, image: ImagePayload?, stamp: ClipboardStamp?, peerID: String, reply: @escaping ([String: Any]) -> Void) {
        guard text == nil || text!.utf8.count <= SyncProtocol.maximumTextBytes else { return }
        let hash = image?.sha256 ?? SyncProtocol.sha256Hex(text ?? "")
        let kind = image == nil ? "text" : "image"
        guard stamp == nil || (stamp?.hash == hash && stamp?.kind == kind) else { return }
        withCurrentClipboard { [weak self] in
            guard let self, self.rosterManager.peers[peerID] != nil else { return }
            let accepted: ClipboardStamp
            let changed: Bool
            let missingPayload = self.clipboardText == nil && self.clipboardImage == nil
            if let stamp {
                changed = self.clipboardOrdering.receive(stamp) || missingPayload
                guard self.clipboardOrdering.head == stamp else { reply(self.clipboardState()); return }
                accepted = stamp
            } else {
                guard let fresh = self.clipboardOrdering.observe(kind: kind, hash: hash, force: true, origin: peerID) else { return }
                accepted = fresh; changed = true
            }
            self.clipboardText = text; self.clipboardImage = image
            self.saveClipboardCheckpoint()
            if changed {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isCurrentClipboardEvent(accepted.event) else { return }
                    if let image { self.onImage?(image) } else if let text { self.onClipboard?(text) }
                }
                self.broadcastClipboard(accepted, excluding: peerID)
            } else { self.broadcastText(self.clipboardState(), excludePeerID: peerID) }
            reply(self.clipboardState())
        }
    }
}
