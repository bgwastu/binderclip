import XCTest
@testable import BinderClip

final class PhoneFilesClientTests: XCTestCase {
    private var sent: [[String: Any]] = []
    private let lock = NSLock()
    private var client: PhoneFilesClient!

    override func setUp() {
        sent = []
        client = makeClient(timeout: 5, window: 2 * 1024 * 1024)
    }

    private func makeClient(timeout: TimeInterval, window: Int) -> PhoneFilesClient {
        PhoneFilesClient(timeout: timeout, windowBytes: window) { [weak self] message in
            guard let self else { return }
            self.lock.lock(); self.sent.append(message); self.lock.unlock()
        }
    }

    private func sentMessages() -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return sent
    }

    /// Waits until `count` messages went out and returns the last one.
    private func waitForSent(_ count: Int, file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
        let deadline = Date().addingTimeInterval(3)
        while sentMessages().count < count, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        let messages = sentMessages()
        XCTAssertGreaterThanOrEqual(messages.count, count, file: file, line: line)
        return messages.last ?? [:]
    }

    private func rid(_ message: [String: Any]) -> UUID { UUID(uuidString: message["rid"] as! String)! }

    func testListingAccumulatesPagesAndDropsUnrepresentableNames() {
        let done = expectation(description: "listed")
        client.list("DCIM") { result in
            XCTAssertEqual(try? result.get().map(\.name), ["a.jpg", "café", "b.jpg"])
            done.fulfill()
        }
        let request = waitForSent(1)
        XCTAssertEqual(request["type"] as? String, "fs_list")
        XCTAssertEqual(request["path"] as? String, "DCIM")
        let id = request["rid"] as! String
        client.handle(["type": "fs_list_result", "rid": id, "more": true, "entries": [
            ["name": "a.jpg", "dir": false, "size": 10, "mtime": 5],
            ["name": "cafe\u{301}", "dir": true, "size": 0, "mtime": 5],
            ["name": "..", "dir": true, "size": 0, "mtime": 5],
        ]])
        client.handle(["type": "fs_list_result", "rid": id, "more": false, "entries": [
            ["name": "b.jpg", "dir": false, "size": 20, "mtime": 6],
            ["name": "bad-size.jpg", "dir": false, "size": -1, "mtime": 6],
        ]])
        wait(for: [done], timeout: 3)
    }

    func testReadAssemblesFramesAndReportsAttributes() {
        let done = expectation(description: "read")
        client.readWithAttributes("v.mp4", offset: 100, count: 6) { result in
            let value = try? result.get()
            XCTAssertEqual(value?.0, Data("abcdef".utf8))
            XCTAssertEqual(value?.1, PhoneFileAttributes(isDirectory: false, size: 4096, modified: 77))
            done.fulfill()
        }
        let request = waitForSent(1)
        XCTAssertEqual(request["type"] as? String, "fs_read")
        XCTAssertEqual(request["offset"] as? UInt64, 100)
        XCTAssertEqual(request["length"] as? Int, 6)
        client.handleFrame(PhoneFilesProtocol.frame(rid: rid(request), offset: 100, payload: Data("abc".utf8)))
        client.handleFrame(PhoneFilesProtocol.frame(rid: rid(request), offset: 103, payload: Data("def".utf8)))
        client.handle(["type": "fs_read_done", "rid": request["rid"]!, "size": 4096, "mtime": 77])
        wait(for: [done], timeout: 3)
    }

    func testOutOfOrderFrameFailsTheReadAndCancelsIt() {
        let done = expectation(description: "failed")
        client.read("v.mp4", offset: 0, count: 10) { result in
            XCTAssertEqual(result.failureValue, .io)
            done.fulfill()
        }
        let request = waitForSent(1)
        client.handleFrame(PhoneFilesProtocol.frame(rid: rid(request), offset: 4, payload: Data("x".utf8)))
        wait(for: [done], timeout: 3)
        XCTAssertEqual(waitForSent(2)["type"] as? String, "fs_cancel")
    }

    func testReadsWaitForTheWindow() {
        let first = expectation(description: "first"), second = expectation(description: "second")
        client.read("a", offset: 0, count: 2 * 1024 * 1024) { _ in first.fulfill() }
        client.read("b", offset: 0, count: 1024) { _ in second.fulfill() }
        let request = waitForSent(1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(sentMessages().count, 1, "The second read must wait until the window frees up")
        client.handle(["type": "fs_error", "rid": request["rid"]!, "code": "notFound"])
        wait(for: [first], timeout: 3)
        let next = waitForSent(2)
        XCTAssertEqual(next["path"] as? String, "b")
        client.handle(["type": "fs_error", "rid": next["rid"]!, "code": "denied"])
        wait(for: [second], timeout: 3)
    }

    /// Answers a read with `count` bytes in one go, as fast as the test clock allows.
    private func complete(_ request: [String: Any], on client: PhoneFilesClient) {
        let count = request["length"] as! Int
        var offset = request["offset"] as! UInt64
        var left = count
        while left > 0 {
            let size = min(left, PhoneFilesProtocol.frameDataBytes)
            client.handleFrame(PhoneFilesProtocol.frame(rid: rid(request), offset: offset, payload: Data(count: size)))
            offset += UInt64(size); left -= size
        }
        client.handle(["type": "fs_read_done", "rid": request["rid"]!, "size": 1 << 30, "mtime": 1])
    }

    func testBackgroundReadsWaitForReadsSomeoneIsWaitingFor() {
        let done = expectation(description: "all")
        done.expectedFulfillmentCount = 4
        client.read("a", offset: 0, count: 2 << 20) { _ in done.fulfill() } // fills the 2 MiB window
        let first = waitForSent(1)
        client.prefetch("ahead", offset: 0, count: 1 << 20) { _ in done.fulfill() }
        client.prefetch("ahead", offset: 1 << 20, count: 1 << 20) { _ in done.fulfill() }
        client.read("b", offset: 0, count: 1 << 20) { _ in done.fulfill() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(sentMessages().count, 1)
        complete(first, on: client)
        _ = waitForSent(3)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let paths = sentMessages().map { $0["path"] as? String }
        XCTAssertEqual(paths, ["a", "b", "ahead"], "the user's read goes first; readahead takes at most half the window")
        complete(sentMessages()[1], on: client)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(sentMessages().count, 3)
        complete(sentMessages()[2], on: client)
        complete(waitForSent(4), on: client)
        wait(for: [done], timeout: 3)
    }

    func testTheWindowFollowsTheMeasuredThroughput() {
        var clock = Date(timeIntervalSince1970: 0)
        let lock = NSLock()
        let slow = PhoneFilesClient(timeout: 5, windowBytes: 4 << 20, minimumWindowBytes: 512 << 10,
                                    now: { lock.lock(); defer { lock.unlock() }; return clock }) { [weak self] message in
            guard let self else { return }
            self.lock.lock(); self.sent.append(message); self.lock.unlock()
        }
        XCTAssertEqual(slow.currentWindow, 4 << 20)
        // 1 MiB that takes 4 s: about 256 KiB/s, so the window drops to its minimum.
        for index in 0..<3 {
            let done = expectation(description: "read \(index)")
            slow.read("a", offset: UInt64(index) << 20, count: 1 << 20) { _ in done.fulfill() }
            let request = waitForSent(index + 1)
            lock.lock(); clock += 4; lock.unlock()
            complete(request, on: slow)
            wait(for: [done], timeout: 3)
        }
        XCTAssertEqual(slow.currentWindow, 512 << 10)
        // A fast link opens it up again.
        for index in 3..<12 {
            let done = expectation(description: "read \(index)")
            slow.read("a", offset: UInt64(index) << 20, count: 1 << 20) { _ in done.fulfill() }
            let request = waitForSent(index + 1)
            lock.lock(); clock += 0.1; lock.unlock()
            complete(request, on: slow)
            wait(for: [done], timeout: 3)
        }
        XCTAssertEqual(slow.currentWindow, 4 << 20)
    }

    func testErrorsMapToPhoneFileErrors() {
        let done = expectation(description: "stat")
        client.attributes("x") { result in
            XCTAssertEqual(result.failureValue, .disabled)
            done.fulfill()
        }
        let request = waitForSent(1)
        client.handle(["type": "fs_error", "rid": request["rid"]!, "code": "disabled"])
        wait(for: [done], timeout: 3)
    }

    func testTimeoutFailsAsUnreachableAndCancels() {
        client = makeClient(timeout: 0.2, window: 1024)
        let done = expectation(description: "timeout")
        client.volume { result in
            XCTAssertEqual(result.failureValue, .unreachable)
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
        XCTAssertEqual(waitForSent(2)["type"] as? String, "fs_cancel")
    }

    func testCloseFailsPendingAndLaterRequests() {
        let pending = expectation(description: "pending"), queued = expectation(description: "queued"), later = expectation(description: "later")
        client.read("a", offset: 0, count: 2 * 1024 * 1024) { XCTAssertEqual($0.failureValue, .unreachable); pending.fulfill() }
        client.read("b", offset: 0, count: 10) { XCTAssertEqual($0.failureValue, .unreachable); queued.fulfill() }
        _ = waitForSent(1)
        client.close()
        client.list("") { XCTAssertEqual($0.failureValue, .unreachable); later.fulfill() }
        wait(for: [pending, queued, later], timeout: 3)
    }

    func testInvalidPathsNeverReachThePhone() {
        let done = expectation(description: "invalid")
        client.list("DCIM/../..") { XCTAssertEqual($0.failureValue, .invalid); done.fulfill() }
        wait(for: [done], timeout: 3)
        XCTAssertTrue(sentMessages().isEmpty)
    }

    func testHubRoutesToTheCurrentSessionAndReportsAvailability() {
        let hub = PhoneFilesHub()
        let fileSystem = hub.fileSystem(for: "phone")
        let offline = expectation(description: "offline")
        fileSystem.list("") { XCTAssertEqual($0.failureValue, .unreachable); offline.fulfill() }
        wait(for: [offline], timeout: 3)

        hub.attach(client, peerID: "phone")
        let disabled = expectation(description: "disabled")
        fileSystem.list("") { XCTAssertEqual($0.failureValue, .disabled); disabled.fulfill() }
        wait(for: [disabled], timeout: 3)

        let available = expectation(description: "available")
        hub.onAvailabilityChange = { peerID in if peerID == "phone", hub.isAvailable("phone") { available.fulfill() } }
        client.handle(["type": "fs_state", "enabled": true])
        wait(for: [available], timeout: 3)
        fileSystem.list("") { _ in }
        XCTAssertEqual(waitForSent(1)["type"] as? String, "fs_list")

        let replacement = makeClient(timeout: 5, window: 1024)
        hub.attach(replacement, peerID: "phone")
        hub.detach(client, peerID: "phone") // a stale session closing must not drop the new one
        XCTAssertTrue(hub.client("phone") === replacement)
    }

    func testFrameRoundTrip() {
        let id = UUID()
        let frame = PhoneFilesProtocol.frame(rid: id, offset: 1 << 33, payload: Data([1, 2, 3]))
        let parsed = PhoneFilesProtocol.parseFrame(frame)
        XCTAssertEqual(parsed?.rid, id)
        XCTAssertEqual(parsed?.offset, 1 << 33)
        XCTAssertEqual(parsed?.payload, Data([1, 2, 3]))
        XCTAssertNil(PhoneFilesProtocol.parseFrame(Data("BCF2".utf8)))
        XCTAssertNil(PhoneFilesProtocol.parseFrame(PhoneFilesProtocol.frame(rid: id, offset: 0, payload: Data(count: PhoneFilesProtocol.frameDataBytes + 1))))
    }
}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
