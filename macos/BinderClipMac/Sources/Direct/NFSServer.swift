import Foundation
import Network

/// ONC RPC (RFC 5531) over TCP on 127.0.0.1, serving one `NFSProgram`. Only loopback peers are
/// accepted; beyond that, access rests on the program's one-shot MNT and unguessable handles.
/// (Source ports cannot help: an unprivileged `mount_nfs` cannot request `resvport`, so the
/// kernel client connects from an ordinary port.)
final class NFSServer: @unchecked Sendable {
    enum ServerError: Error { case failed }

    static let maximumRecordBytes = 2 * 1024 * 1024

    let program: NFSProgram
    private let queue = DispatchQueue(label: "net.wastu.binderclip.nfs")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private let onLog: (String) -> Void

    init(program: NFSProgram, onLog: @escaping (String) -> Void = { _ in }) {
        self.program = program
        self.onLog = onLog
    }

    /// Starts listening on an ephemeral loopback port and reports it once ready.
    func start(_ ready: @escaping (Result<UInt16, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return ready(.failure(ServerError.failed)) }
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            parameters.allowLocalEndpointReuse = true
            let listener: NWListener
            do { listener = try NWListener(using: parameters) } catch { return ready(.failure(error)) }
            var reported = false
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    guard !reported, let port = listener?.port?.rawValue else { return }
                    reported = true
                    ready(.success(port))
                case .failed(let error):
                    self?.onLog("Phone files server stopped")
                    listener?.cancel()
                    if !reported { reported = true; ready(.failure(error)) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            self.listener = listener
            listener.start(queue: self.queue)
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values { connection.close() }
            self.connections.removeAll()
        }
    }

    private func accept(_ nwConnection: NWConnection) {
        guard Self.isLoopback(nwConnection.endpoint) else {
            onLog("Phone files server refused a non-loopback connection")
            nwConnection.cancel()
            return
        }
        let id = ObjectIdentifier(nwConnection)
        let connection = Connection(nwConnection, program: program, queue: queue) { [weak self] in
            self?.connections.removeValue(forKey: id)
        }
        connections[id] = connection
        connection.start()
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address == .loopback
        case .ipv6(let address): return address == .loopback
        default: return false
        }
    }

    private final class Connection {
        private let connection: NWConnection
        private let program: NFSProgram
        private let queue: DispatchQueue
        private let onClose: () -> Void
        private var buffer = Data()
        private var record = Data()
        private var closed = false

        init(_ connection: NWConnection, program: NFSProgram, queue: DispatchQueue, onClose: @escaping () -> Void) {
            self.connection = connection
            self.program = program
            self.queue = queue
            self.onClose = onClose
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
            connection.start(queue: queue)
            receive()
        }

        func close() {
            guard !closed else { return }
            closed = true
            connection.cancel()
            onClose()
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
                guard let self, !self.closed else { return }
                if let data { self.buffer.append(data) }
                do { try self.drainRecords() } catch { return self.close() }
                if complete || error != nil { return self.close() }
                self.receive()
            }
        }

        /// RPC record marking: each fragment has a 4-byte header, the top bit marks the last one.
        private func drainRecords() throws {
            while buffer.count >= 4 {
                let header = buffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                let length = Int(header & 0x7fff_ffff)
                guard record.count + length <= NFSServer.maximumRecordBytes else { throw XDRError.tooLong }
                guard buffer.count >= 4 + length else { return }
                record.append(buffer.dropFirst(4).prefix(length))
                buffer = Data(buffer.dropFirst(4 + length))
                if header & 0x8000_0000 != 0 {
                    let call = record
                    record = Data()
                    try handle(call)
                }
            }
        }

        private func handle(_ call: Data) throws {
            var reader = XDRReader(call)
            let xid = try reader.u32()
            guard try reader.u32() == 0 else { throw XDRError.underflow } // CALL
            let rpcVersion = try reader.u32()
            let programNumber = try reader.u32()
            let version = try reader.u32()
            let procedure = try reader.u32()
            _ = try reader.u32(); _ = try reader.opaque(maximum: 400) // credential
            _ = try reader.u32(); _ = try reader.opaque(maximum: 400) // verifier
            guard rpcVersion == 2 else {
                var out = XDRWriter()
                out.u32(xid); out.u32(1); out.u32(1) // REPLY, MSG_DENIED
                out.u32(0); out.u32(2); out.u32(2) // RPC_MISMATCH 2...2
                return send(out.data)
            }
            program.call(program: programNumber, version: version, procedure: procedure, arguments: reader) { [weak self] outcome in
                self?.reply(xid: xid, outcome)
            }
        }

        private func reply(xid: UInt32, _ outcome: RPCOutcome) {
            var out = XDRWriter()
            out.u32(xid)
            out.u32(1) // REPLY
            out.u32(0) // MSG_ACCEPTED
            out.u32(0); out.u32(0) // AUTH_NONE verifier
            switch outcome {
            case .success(let body):
                out.u32(0)
                out.append(body)
            case .programUnavailable:
                out.u32(1)
            case .programMismatch(let low, let high):
                out.u32(2); out.u32(low); out.u32(high)
            case .procedureUnavailable:
                out.u32(3)
            case .garbageArguments:
                out.u32(4)
            }
            send(out.data)
        }

        private func send(_ body: Data) {
            var framed = XDRWriter()
            framed.u32(0x8000_0000 | UInt32(body.count))
            var data = framed.data
            data.append(body)
            queue.async { [weak self] in
                guard let self, !self.closed else { return }
                self.connection.send(content: data, completion: .contentProcessed { [weak self] error in
                    if error != nil { self?.queue.async { self?.close() } }
                })
            }
        }
    }
}
