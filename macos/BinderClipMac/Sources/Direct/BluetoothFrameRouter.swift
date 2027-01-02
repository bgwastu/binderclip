import Foundation

extension WebSocketServer {
    /// Canonical CBOR field order for frames mirrored onto the Bluetooth link.
    static func btFields(from object: [String: Any]) -> [(String, BtValue)]? {
        guard let type = object["type"] as? String else { return nil }
        switch type {
        case "status_request", "device_status", "ring_start", "ring_stop", "lock_state", "lock_changed":
            return [("type", .text(type)), ("value", .text(object["value"] as? String ?? ""))]
        case "clipboard", "clipboard_state", "clipboard_request":
            var fields: [(String, BtValue)] = [("type", .text(type))]
            if type == "clipboard" { fields.append(("text", .text(object["text"] as? String ?? ""))) }
            if let event = object["requestEvent"] as? String { fields.append(("requestEvent", .text(event))) }
            if let available = object["clipAvailable"] as? Int { fields.append(("clipAvailable", .uint(UInt64(max(0, available))))) }
            if let stamp = try? ClipboardStamp.parse(object) {
                fields.append(contentsOf: [
                    ("clipTime", .uint(UInt64(stamp.time))), ("clipCounter", .uint(UInt64(stamp.counter))),
                    ("clipOrigin", .text(stamp.origin)), ("clipEvent", .text(stamp.event)),
                    ("clipKind", .text(stamp.kind)), ("clipHash", .text(stamp.hash)),
                ])
            }
            return fields
        case "shared_text":
            guard let id = object["id"] as? String, let text = object["text"] as? String else { return nil }
            return [("type", .text(type)), ("id", .text(id)), ("text", .text(text))]
        case "openUrl":
            guard let url = object["url"] as? String else { return nil }
            return [("type", .text(type)), ("url", .text(url))]
        case "ping", "pong":
            return [("type", .text(type)), ("t", .uint(UInt64(object["t"] as? Int64 ?? 0)))]
        case "power":
            return [("type", .text(type)), ("state", .text(object["state"] as? String ?? "awake"))]
        case "unpair":
            return [("type", .text(type))]
        case "rename":
            return [("type", .text(type)), ("id", .text(object["id"] as? String ?? "")), ("name", .text(object["name"] as? String ?? ""))]
        default:
            return nil
        }
    }

    /// Watch the Bluetooth radio and re-arm the peripheral when the user toggles it.
    /// CoreBluetooth only surfaces the state change on a *fresh* manager, so a disabled
    /// radio at launch (or one turned off later) would otherwise never recover.
    func startBluetoothRadioWatch() {
        guard bluetoothRadioWatchTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(3))
        timer.setEventHandler { [weak self] in
            self?.tickBluetoothRadioWatch()
        }
        timer.resume()
        bluetoothRadioWatchTimer = timer
    }

    func stopBluetoothRadioWatch() {
        bluetoothRadioWatchTimer?.cancel()
        bluetoothRadioWatchTimer = nil
    }

    private func tickBluetoothRadioWatch() {
        let on = bluetoothConnector.isBluetoothPoweredOn
        if lastBluetoothPoweredOn == nil {
            lastBluetoothPoweredOn = on
            return
        }
        if on != lastBluetoothPoweredOn {
            lastBluetoothPoweredOn = on
            onLog?(on ? "Bluetooth enabled — BinderClip peripheral (re)advertising"
                       : "Bluetooth disabled — Bluetooth fallback unavailable")
            if on {
                bluetoothConnector.bluetoothStateChanged()
            }
        } else if !on {
            // Radio reads off: re-create the peripheral manager (throttled) so that when the user
            // re-enables Bluetooth, a fresh manager observes `.poweredOn` and re-advertises.
            bluetoothConnector.retryPeripheralIfOff()
        }
    }

    /// Runs on the server queue; the connector hops here from its own serial queue.
    func handleBluetoothFrame(_ fields: [(String, BtValue)], session: BluetoothSession) {
        queue.async { [weak self] in
            guard let self, self.lifecycle.active, self.bluetoothConnector.isCurrentSession(session) else { return }
            do {
                let type = fields.first(where: { $0.0 == "type" })?.1.valueAsText
                if type == "secure_reply", session.secure == nil {
                    guard let nonce = fields.first(where: { $0.0 == "nonce" })?.1.valueAsText,
                          let clientNonce = Data(base64Encoded: nonce),
                          let proof = fields.first(where: { $0.0 == "proof" })?.1.valueAsText,
                          let proofBytes = Data(base64Encoded: proof) else { throw SecureChannelError.invalidHandshake }
                    session.secure = try session.handshake.accept(clientNonce: clientNonce, proof: proofBytes, psk: self.rosterManager.groupKey, transport: "ble")
                    return
                }
                guard type == "secure", let encoded = fields.first(where: { $0.0 == "data" })?.1.valueAsText,
                      let packet = Data(base64Encoded: encoded), let secure = session.secure else { throw SecureChannelError.invalidFrame }
                let decoded = try BtCbor.decode(Array(secure.open(packet, kind: 3)))
                self.handleBluetoothFrameLocked(decoded, session: session)
            } catch { self.bluetoothConnector.dropSession(session) }
        }
    }

    func noteBluetoothProgress(_ session: BluetoothSession) {
        queue.async { [weak self] in
            guard let self, self.lifecycle.active, session.isAuthenticated, self.bluetoothConnector.isCurrentSession(session) else { return }
            session.lastHeard = SessionLiveness.now()
        }
    }

    func bluetoothSessionClosed(_ session: BluetoothSession) {
        queue.async { [weak self] in
            guard let self, let peerID = session.peerID else { return }
            if var peer = self.rosterManager.peers[peerID] {
                peer.connected = false
                _ = self.rosterManager.addOrUpdatePeer(peer)
            }
            self.publishPresence()
            self.onLog?("Bluetooth session closed (\(peerID))")
        }
    }

    private func handleBluetoothFrameLocked(_ fields: [(String, BtValue)], session: BluetoothSession) {
        func text(_ key: String) -> String? {
            fields.first(where: { $0.0 == key })?.1.valueAsText
        }
        func uint(_ key: String) -> UInt64? {
            if case .uint(let number)? = fields.first(where: { $0.0 == key })?.1 { return number }
            return nil
        }
        let type = text("type") ?? ""
        if session.isAuthenticated { session.lastHeard = SessionLiveness.now() }
        switch type {
        case "device_status", "hotspot_profile", "ring_state", "lock_query", "lock_request":
            guard session.isAuthenticated, let peer = session.peerID, let value = text("value") else { return }
            receiveDeviceControl(type, value: value, peer: peer, source: session)
        case "auth":
            let clockReceive = Int64(Date().timeIntervalSince1970 * 1000)
            guard !session.isAuthenticated else { return }
            let clientID = text("deviceId") ?? ""
            let clientName = text("deviceName") ?? "Android"
            guard session.secure != nil, uint("version") == UInt64(SyncProtocol.version),
                  rosterManager.shouldAcceptPeer(clientID, isPairingScan: false) else {
                onLog?("Unauthorized Bluetooth connection rejected")
                bluetoothConnector.dropSession(session)
                return
            }
            session.isAuthenticated = true
            session.clipboardSync = uint(ClipboardStamp.capability) == 1
            session.sharing = uint("sharing") == 1
            session.shareReceipts = session.sharing && uint("shareReceipts") == 1
            session.peerID = clientID
            session.peerName = clientName
            session.livenessBudget = SyncProtocol.heartbeatBudget
            session.lastHeard = SessionLiveness.now()
            startHeartbeat()
            session.cancelAuthDeadline()
            // Promote pending → active so the session is visible to broadcasts and heartbeats
            // immediately instead of only after the phone's next frame.
            self.bluetoothConnector.promoteSession(session)

            // A late fallback handshake must retain a working preferred WebSocket.
            // Android releases Bluetooth after WebSocket's stability grace period.
            // Keep the phone's last real network endpoint; Bluetooth has no address worth storing.
            let endpoint = rosterManager.peers[clientID]?.endpoint ?? DirectEndpoint(host: "bluetooth", port: 0)
            let peer = Peer(id: clientID, name: clientName, endpoint: endpoint, connected: true, platform: "Android")
            _ = rosterManager.addOrUpdatePeer(peer)
            publishPresence()

            let okFields: [(String, BtValue)] = [
                ("type", .text("auth_ok")),
                ("deviceId", .text(localDeviceID)),
                ("deviceName", .text(localDeviceName)),
                ("version", .uint(UInt64(SyncProtocol.version))),
                (ClipboardStamp.capability, .uint(1)),
                ("sharing", .uint(1)),
                ("shareReceipts", .uint(1)),
                ("clockProbe", .uint(uint("clockProbe") ?? 0)),
                ("clockReceive", .uint(UInt64(clockReceive))),
                ("clockNow", .uint(UInt64(Date().timeIntervalSince1970 * 1000))),
                ("endpoints", .array(advertisedEndpointList())),
            ]
            session.sendFrame(okFields)
            lastShareAttempt.removeValue(forKey: clientID)
            drainSharedText()
            if session.clipboardSync {
                withCurrentClipboard { [weak self, weak session] in
                    guard let self, let session, session.isAuthenticated, let fields = Self.btFields(from: self.clipboardState()) else { return }
                    session.sendFrame(fields)
                }
            }
            onLog?("Connected to \(clientName) over Bluetooth")
        case "clipboard", "clipboard_state", "clipboard_request":
            guard session.isAuthenticated, let peerID = session.peerID else { return }
            var json: [String: Any] = [:]
            for (key, value) in fields {
                switch value {
                case .text(let text): json[key] = text
                case .uint(let number): if number <= UInt64(Int64.max) { json[key] = Int64(number) }
                case .array(let values): json[key] = values
                }
            }
            let reply: ([String: Any]) -> Void = { value in
                if let fields = Self.btFields(from: value) { session.sendFrame(fields) }
            }
            if type == "clipboard", let body = text("text") {
                if uint("shared") == 1 {
                    receiveSharedText(id: nil, text: body, peerID: peerID, reply: { _ in })
                    return
                }
                let stamp = try? ClipboardStamp.parse(json)
                guard stamp != nil || !session.clipboardSync else { return }
                receivedClipboard(text: body, image: nil, stamp: stamp, peerID: peerID, reply: reply)
            } else if session.clipboardSync {
                handleClipboardControl(json, peerID: peerID, images: false, reply: reply)
            }
        case "shared_text":
            guard session.isAuthenticated, session.sharing, let peerID = session.peerID,
                  let id = text("id"), let body = text("text") else { return }
            receiveSharedText(id: id, text: body, peerID: peerID) { id in
                session.sendFrame([("type", .text("shared_ack")), ("id", .text(id))])
            }
        case "shared_ack":
            guard session.isAuthenticated, session.shareReceipts, let peerID = session.peerID,
                  let id = text("id"), ImageFrames.validID(id) else { return }
            acknowledgeSharedText(id, from: peerID)
            drainSharedText()
        case "openUrl":
            guard session.isAuthenticated, let url = text("url"), let value = URL(string: url) else { return }
            session.lastHeard = SessionLiveness.now()
            print("[WebSocketServer] Bluetooth browser link received")
            DispatchQueue.main.async { [weak self] in
                self?.onOpenURL?(value)
            }
        case "ping":
            guard session.isAuthenticated else { return }
            session.lastHeard = SessionLiveness.now()
            session.sendFrame([("type", .text("pong")), ("t", .uint(uint("t") ?? 0))])
        case "pong":
            guard session.isAuthenticated else { return }
            session.lastHeard = SessionLiveness.now()
        case "power":
            guard session.isAuthenticated else { return }
            session.lastHeard = SessionLiveness.now()
            let sleeping = text("state") == "sleep"
            session.livenessBudget = sleeping ? SyncProtocol.heartbeatSleepBudget : SyncProtocol.heartbeatBudget
            session.nextPing = SessionLiveness.nextPingAfterPowerChange(sleeping: sleeping, now: SessionLiveness.now())
        default:
            break
        }
    }
}
