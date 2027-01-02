import Foundation
import Network

final class WebSocketSession: @unchecked Sendable {
    let connection: NWConnection
    let handshake: SecureHandshake
    var secure: SecureChannel?
    var isAuthenticated: Bool = false
    var clipboardSync: Bool = false
    var sharing = false
    var shareReceipts = false
    var notifications = false
    var browserTabRequestInFlight = false
    var peerID: String?
    var peerName: String?
    var boundLocalAddress: String?
    var lastHeard: Date?
    var livenessBudget: TimeInterval = SyncProtocol.heartbeatBudget
    var lastPayloadSent = Date.distantPast
    var nextPing = SessionLiveness.now()
    var authDeadline: DispatchWorkItem?

    init(connection: NWConnection, profile: AppProfile) {
        self.connection = connection
        self.handshake = SecureHandshake(profile: profile)
    }

    func close() {
        authDeadline?.cancel()
        authDeadline = nil
        connection.stateUpdateHandler = nil
        connection.forceCancel()
    }

    func sendText(_ object: [String: Any], onComplete: (() -> Void)? = nil) {
        do {
            guard let secure else { throw SecureChannelError.invalidHandshake }
            let plaintext = try JSONSerialization.data(withJSONObject: object)
            let packet = try secure.seal(plaintext, kind: 1)
            if object["type"] as? String != "ping" { lastPayloadSent = SessionLiveness.now() }
            let data = try JSONSerialization.data(withJSONObject: ["type": "secure", "data": packet.base64EncodedString()])
            let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
            let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
            connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                if let error {
                    print("[WebSocketSession] sendText error: \(error)")
                }
                onComplete?()
            })
        } catch {
            print("[WebSocketSession] JSONSerialization failed: \(error)")
            onComplete?()
        }
    }

    func sendBinary(_ plaintext: Data) {
        guard let secure, let data = try? secure.seal(plaintext, kind: 2) else { connection.forceCancel(); return }
        lastPayloadSent = SessionLiveness.now()
        let metadata = NWProtocolWebSocket.Metadata(opcode: .binary)
        let context = NWConnection.ContentContext(identifier: "binary", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
            if let error {
                print("[WebSocketSession] sendBinary error: \(error)")
            }
        })
    }

    func sendHandshake() {
        guard let data = try? JSONSerialization.data(withJSONObject: ["type": "secure_hello", "version": SyncProtocol.version, "nonce": handshake.nonce.base64EncodedString()]) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "secure-handshake", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    func remoteHostString() -> String? {
        if case .hostPort(let host, _) = connection.endpoint {
            switch host {
            case .ipv4(let ip): return "\(ip)"
            case .ipv6(let ip): return "\(ip)"
            case .name(let name, _): return name
            @unknown default: return nil
            }
        }
        return nil
    }
}
