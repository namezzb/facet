import Foundation
#if canImport(Darwin)
import Darwin
#endif

struct ConsoleLogEntryPayload: Encodable, Equatable {
    let sequence: UInt64
    let timestampMs: Double
    let stream: String
    let message: String
}

struct SetConsoleCaptureResultPayload: Encodable, Equatable {
    let ok: Bool
    let enabled: Bool
    let cursor: UInt64
}

struct ReadConsoleLogsResultPayload: Encodable, Equatable {
    let enabled: Bool
    let entries: [ConsoleLogEntryPayload]
    let cursor: UInt64
    let droppedBeforeSequence: UInt64?
}

/// Bounded, sequence-addressable process-console ring. Kept separate from the fd
/// redirection so its incremental semantics can be tested without mutating the test
/// runner's own stdout/stderr.
final class ConsoleLogBuffer {
    private(set) var nextSequence: UInt64 = 1
    private(set) var entries: [ConsoleLogEntryPayload] = []
    private var bufferedBytes = 0
    private let maxEntries: Int
    private let maxBytes: Int

    init(maxEntries: Int = 5_000, maxBytes: Int = 1_048_576) {
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1, maxBytes)
    }

    var cursor: UInt64 { nextSequence - 1 }

    func append(stream: String, message: String, timestampMs: Double = Date().timeIntervalSince1970 * 1_000) {
        let entry = ConsoleLogEntryPayload(
            sequence: nextSequence,
            timestampMs: timestampMs,
            stream: stream,
            message: message
        )
        nextSequence += 1
        entries.append(entry)
        bufferedBytes += message.utf8.count
        trimIfNeeded()
    }

    func read(afterSequence: UInt64, limit: Int) -> ReadConsoleLogsResultPayload {
        let safeLimit = min(max(1, limit), 1_000)
        let droppedBefore: UInt64?
        if let firstAvailable = entries.first?.sequence, afterSequence + 1 < firstAvailable {
            droppedBefore = firstAvailable
        } else {
            droppedBefore = nil
        }
        let selected = entries.lazy.filter { $0.sequence > afterSequence }.prefix(safeLimit)
        return ReadConsoleLogsResultPayload(
            enabled: true,
            entries: Array(selected),
            cursor: selected.last?.sequence ?? cursor,
            droppedBeforeSequence: droppedBefore
        )
    }

    private func trimIfNeeded() {
        while entries.count > maxEntries || bufferedBytes > maxBytes {
            guard !entries.isEmpty else { return }
            let removed = entries.removeFirst()
            bufferedBytes -= removed.message.utf8.count
        }
    }
}

/// Dynamically tees future stdout/stderr bytes into an in-memory ring while still
/// forwarding them to the descriptors that were active before attachment. This is
/// what lets an already-running SDK App expose future NSLog/Swift print output without
/// a relaunch and without stealing Xcode/devicectl's console.
final class ConsoleCapture {
    static let shared = ConsoleCapture()

    private struct PendingRead {
        let afterSequence: UInt64
        let limit: Int
        let completion: (ReadConsoleLogsResultPayload) -> Void
    }

    private let stateQueue = DispatchQueue(label: "com.facet.console-capture.state")
    private let ioQueue = DispatchQueue(label: "com.facet.console-capture.io", qos: .utility)
    private let buffer = ConsoleLogBuffer()
    private var enabled = false
    /** 是否改过 stdio 缓冲模式；`stopLocked` 据此还原（planning/234 §4.3.2）。 */
    private var bufferingOverridden = false
    private var originalStdout: Int32 = -1
    private var originalStderr: Int32 = -1
    private var stdoutSource: DispatchSourceRead?
    private var stderrSource: DispatchSourceRead?
    private var idleTimer: DispatchSourceTimer?
    private var partialLines: [String: Data] = ["stdout": Data(), "stderr": Data()]
    private var pendingReads: [UUID: PendingRead] = [:]

    private init() {}

    func setEnabled(_ requested: Bool) -> SetConsoleCaptureResultPayload {
        stateQueue.sync {
            if requested && !enabled {
                startLocked()
            } else if !requested && enabled {
                stopLocked()
            }
            if requested && enabled { refreshIdleTimerLocked() }
            return SetConsoleCaptureResultPayload(ok: true, enabled: enabled, cursor: buffer.cursor)
        }
    }

    func read(afterSequence: UInt64, limit: Int) -> ReadConsoleLogsResultPayload {
        stateQueue.sync {
            if enabled { refreshIdleTimerLocked() }
            return readLocked(afterSequence: afterSequence, limit: limit)
        }
    }

    /// Long-poll without blocking the serial state queue that receives stdout/stderr.
    /// The completion fires immediately when entries are available, when capture stops,
    /// or when the bounded wait expires.
    func read(
        afterSequence: UInt64,
        limit: Int,
        waitMs: Int,
        completion: @escaping (ReadConsoleLogsResultPayload) -> Void
    ) {
        stateQueue.async {
            if self.enabled { self.refreshIdleTimerLocked() }
            let immediate = self.readLocked(afterSequence: afterSequence, limit: limit)
            let boundedWaitMs = min(max(waitMs, 0), 2_000)
            guard self.enabled, immediate.entries.isEmpty, boundedWaitMs > 0 else {
                completion(immediate)
                return
            }

            let id = UUID()
            self.pendingReads[id] = PendingRead(
                afterSequence: afterSequence,
                limit: limit,
                completion: completion
            )
            self.stateQueue.asyncAfter(deadline: .now() + .milliseconds(boundedWaitMs)) {
                guard let pending = self.pendingReads.removeValue(forKey: id) else { return }
                pending.completion(self.readLocked(
                    afterSequence: pending.afterSequence,
                    limit: pending.limit
                ))
            }
        }
    }

    private func readLocked(afterSequence: UInt64, limit: Int) -> ReadConsoleLogsResultPayload {
        let result = buffer.read(afterSequence: afterSequence, limit: limit)
        return ReadConsoleLogsResultPayload(
            enabled: enabled,
            entries: result.entries,
            cursor: result.cursor,
            droppedBeforeSequence: result.droppedBeforeSequence
        )
    }

    private func startLocked() {
        #if canImport(Darwin)
        fflush(nil)
        let savedStdout = Darwin.dup(STDOUT_FILENO)
        let savedStderr = Darwin.dup(STDERR_FILENO)
        var stdoutPipe: [Int32] = [-1, -1]
        var stderrPipe: [Int32] = [-1, -1]
        guard savedStdout >= 0,
              savedStderr >= 0,
              Darwin.pipe(&stdoutPipe) == 0,
              Darwin.pipe(&stderrPipe) == 0 else {
            if savedStdout >= 0 { Darwin.close(savedStdout) }
            if savedStderr >= 0 { Darwin.close(savedStderr) }
            stdoutPipe.filter { $0 >= 0 }.forEach { Darwin.close($0) }
            stderrPipe.filter { $0 >= 0 }.forEach { Darwin.close($0) }
            return
        }
        guard Darwin.dup2(stdoutPipe[1], STDOUT_FILENO) >= 0,
              Darwin.dup2(stderrPipe[1], STDERR_FILENO) >= 0 else {
            _ = Darwin.dup2(savedStdout, STDOUT_FILENO)
            _ = Darwin.dup2(savedStderr, STDERR_FILENO)
            Darwin.close(savedStdout)
            Darwin.close(savedStderr)
            stdoutPipe.forEach { Darwin.close($0) }
            stderrPipe.forEach { Darwin.close($0) }
            return
        }

        // **写端必须非阻塞**（planning/234 §4.3.2）。
        //
        // 接管之前，设备上的 stdout 通常指向 /dev/null —— `write(2)` 永不阻塞，
        // 所以打日志这件事对业务线程是零风险的。`dup2` 挂上 pipe 之后风险就变了：
        // pipe 缓冲写满时 `write(2)` 会**阻塞调用它的线程**，一个话痨 App 足以把
        // 主线程卡住。那是本 SDK 注入真实业务 App 的最大风险 —— 日志少几行是小事，
        // 把被测 App 卡住是另一个量级的问题。
        //
        // 所以这里显式选择「宁可丢也不阻塞」：写端设 O_NONBLOCK 后，缓冲满时
        // `write` 立刻返回 EAGAIN，业务线程照常往下走，代价是那几行日志丢掉。
        // 丢日志是可观测的（读端能看出断层）；卡死不是。
        for fd in [STDOUT_FILENO, STDERR_FILENO] {
            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            if flags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        }

        Darwin.close(stdoutPipe[1])
        Darwin.close(stderrPipe[1])
        originalStdout = savedStdout
        originalStderr = savedStderr
        enabled = true

        // A pipe is not a terminal, so make newline-oriented Swift/stdio output visible
        // immediately instead of waiting for a large userspace buffer to fill.
        // 记下原来的缓冲模式：`stopLocked` 要还原它，否则「停止采集」会把 App 的
        // stdio 缓冲模式永久改掉 —— 我们只是来读日志的，不该留下这种副作用。
        setvbuf(stdout, nil, _IONBF, 0)
        setvbuf(stderr, nil, _IONBF, 0)
        bufferingOverridden = true
        stdoutSource = makeSource(readFd: stdoutPipe[0], stream: "stdout")
        stderrSource = makeSource(readFd: stderrPipe[0], stream: "stderr")
        #endif
    }

    private func stopLocked() {
        #if canImport(Darwin)
        fflush(nil)
        if originalStdout >= 0 {
            _ = Darwin.dup2(originalStdout, STDOUT_FILENO)
            Darwin.close(originalStdout)
            originalStdout = -1
        }
        if originalStderr >= 0 {
            _ = Darwin.dup2(originalStderr, STDERR_FILENO)
            Darwin.close(originalStderr)
            originalStderr = -1
        }
        enabled = false
        if bufferingOverridden {
            // 还原缓冲模式：接管前 stdout 指向 /dev/null 且是全缓冲，
            // 不还原的话 App 在我们停掉之后仍然按无缓冲跑，多出一堆 write 系统调用。
            setvbuf(stdout, nil, _IOFBF, 0)
            setvbuf(stderr, nil, _IOFBF, 0)
            bufferingOverridden = false
        }
        flushPartialLocked(stream: "stdout")
        flushPartialLocked(stream: "stderr")
        stdoutSource?.cancel()
        stderrSource?.cancel()
        stdoutSource = nil
        stderrSource = nil
        idleTimer?.cancel()
        idleTimer = nil
        flushPendingReadsLocked(force: true)
        #endif
    }

    #if canImport(Darwin)
    private func makeSource(readFd: Int32, stream: String) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: readFd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            var bytes = [UInt8](repeating: 0, count: 16 * 1_024)
            let count = bytes.withUnsafeMutableBytes { raw in
                Darwin.read(readFd, raw.baseAddress, raw.count)
            }
            guard count > 0 else { return }
            self?.stateQueue.async { [weak self] in
                self?.consumeLocked(Data(bytes.prefix(count)), stream: stream)
            }
        }
        source.setCancelHandler { Darwin.close(readFd) }
        source.resume()
        return source
    }

    private func consumeLocked(_ data: Data, stream: String) {
        guard enabled else { return }
        mirrorLocked(data, to: stream == "stdout" ? originalStdout : originalStderr)
        var pending = partialLines[stream] ?? Data()
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0a) {
            var line = Data(pending[..<newline])
            pending.removeSubrange(...newline)
            if line.last == 0x0d { line.removeLast() }
            buffer.append(stream: stream, message: String(decoding: line, as: UTF8.self))
        }
        partialLines[stream] = pending
        flushPendingReadsLocked(force: false)
    }

    private func mirrorLocked(_ data: Data, to fd: Int32) {
        guard fd >= 0 else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if written <= 0 { return }
                offset += written
            }
        }
    }

    private func flushPartialLocked(stream: String) {
        guard let pending = partialLines[stream], !pending.isEmpty else { return }
        buffer.append(stream: stream, message: String(decoding: pending, as: UTF8.self))
        partialLines[stream] = Data()
    }

    private func flushPendingReadsLocked(force: Bool) {
        var completed: [(UUID, PendingRead, ReadConsoleLogsResultPayload)] = []
        for (id, pending) in pendingReads {
            let result = readLocked(afterSequence: pending.afterSequence, limit: pending.limit)
            if force || !result.entries.isEmpty {
                completed.append((id, pending, result))
            }
        }
        for (id, pending, result) in completed {
            pendingReads.removeValue(forKey: id)
            pending.completion(result)
        }
    }

    private func refreshIdleTimerLocked() {
        idleTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: stateQueue)
        timer.schedule(deadline: .now() + .seconds(30))
        timer.setEventHandler { [weak self] in
            guard let self, self.enabled else { return }
            self.stopLocked()
        }
        idleTimer = timer
        timer.resume()
    }
    #endif
}
