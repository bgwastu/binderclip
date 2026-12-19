import Foundation

/// Confined to the image queue. Only the most recent waiting copy matters.
final class ClipboardImageSession {
    let peerID: String
    private let queue: DispatchQueue
    private let sendText: ([String: Any]) -> Void
    private let sendBinary: (Data) -> Void
    private let disconnect: () -> Void
    private let deliver: (ImagePayload, ClipboardStamp?) -> Void
    private var pending: (ImagePayload, ClipboardStamp?)?
    private var sending: ImagePayload?
    private var offset = 0
    private var deadline: DispatchWorkItem?
    private var receiving: (id: String, mime: String, size: Int, hash: String, stamp: ClipboardStamp?)?
    private var bytes = Data()

    init(peerID: String, queue: DispatchQueue, sendText: @escaping ([String: Any]) -> Void,
         sendBinary: @escaping (Data) -> Void, disconnect: @escaping () -> Void,
         onOrderedImage: @escaping (ImagePayload, ClipboardStamp?) -> Void) {
        self.peerID = peerID
        self.queue = queue
        self.sendText = sendText
        self.sendBinary = sendBinary
        self.disconnect = disconnect
        self.deliver = onOrderedImage
    }

    func close() {
        deadline?.cancel()
        pending = nil
        sending = nil
        receiving = nil
        bytes = Data()
    }

    private func waitForReply() {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.disconnect() }
        deadline = work
        queue.asyncAfter(deadline: .now() + 30, execute: work)
    }

    func send(_ image: ImagePayload, stamp: ClipboardStamp?) {
        guard sending == nil else { pending = (image, stamp); return }
        sending = image
        offset = 0
        var offer: [String: Any] = ["type": "transfer_offer", "id": image.id.uuidString.lowercased(),
            "kind": "image", "name": "image", "mimeType": image.mimeType,
            "size": image.data.count, "sha256": image.sha256]
        offer["clipboard"] = stamp?.fields
        sendText(offer)
        waitForReply()
    }

    func handle(_ json: [String: Any]) {
        guard let id = json["id"] as? String, ImageFrames.validID(id) else { disconnect(); return }
        switch json["type"] as? String {
        case "transfer_offer":
            guard json["kind"] as? String == "image", receiving == nil,
                  let mime = json["mimeType"] as? String, ImagePayload.allowedMIMETypes.contains(mime),
                  let size = json["size"] as? Int, (1...ImagePayload.maximumBytes).contains(size),
                  let hash = json["sha256"] as? String, hash.count == 64 else {
                sendText(["type": "transfer_cancel", "id": id]); return
            }
            let stamp = (json["clipboard"] as? [String: Any]).flatMap { try? ClipboardStamp.parse($0) }
            guard json["clipboard"] == nil || (stamp?.kind == "image" && stamp?.hash == hash) else {
                disconnect(); return
            }
            receiving = (id, mime, size, hash, stamp)
            bytes = Data()
            sendText(["type": "transfer_ack", "id": id, "offset": 0])
        case "transfer_ack":
            guard let image = sending, id == image.id.uuidString.lowercased(),
                  json["offset"] as? Int == offset, offset < image.data.count else { return }
            let end = min(image.data.count, offset + ImageFrames.chunkBytes)
            guard let packet = try? ImageFrames.packChunk(id: id, offset: Int64(offset), data: image.data.subdata(in: offset..<end)) else {
                disconnect(); return
            }
            offset = end
            sendBinary(packet)
            waitForReply()
        case "transfer_done", "transfer_cancel":
            if receiving?.id == id && json["type"] as? String == "transfer_cancel" { receiving = nil; bytes = Data() }
            guard sending?.id.uuidString.lowercased() == id else { return }
            deadline?.cancel()
            sending = nil
            if let next = pending { pending = nil; send(next.0, stamp: next.1) }
        default: break
        }
    }

    func handleChunk(_ packet: Data) {
        guard let meta = receiving, let (id, start, part) = try? ImageFrames.unpackChunk(packet),
              id == meta.id, start == bytes.count, part.count == min(ImageFrames.chunkBytes, meta.size - bytes.count)
        else { disconnect(); return }
        bytes.append(part)
        if bytes.count < meta.size {
            sendText(["type": "transfer_ack", "id": id, "offset": bytes.count])
            return
        }
        defer { receiving = nil; bytes = Data() }
        guard let uuid = UUID(uuidString: id), let image = try? ImagePayload(id: uuid, mimeType: meta.mime, data: bytes),
              image.sha256 == meta.hash else { disconnect(); return }
        deliver(image, meta.stamp)
        sendText(["type": "transfer_done", "id": id])
    }
}
