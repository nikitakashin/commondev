import Darwin
import Foundation
import Security

@MainActor
protocol CuaTransport: AnyObject {
    func call(_ tool: String, _ arguments: [String: Any]) async throws -> [String: Any]
    func close()
}

/// One MCP proxy and one implicit driver session per workspace. No shell,
/// PATH lookup, global daemon shutdown, or tool retries on uncertain delivery.
@MainActor
final class CuaProcess: CuaTransport {
    nonisolated static let executable = URL(fileURLWithPath: "/Applications/CuaDriver.app/Contents/MacOS/cua-driver")

    nonisolated static func verifyInstallation() throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw ComputerError("Установите CuaDriver.app в «Программы».")
        }
        try verifySignature(of: executable)
    }

    // Pin the Developer ID and signed identifier, while allowing official updates.
    nonisolated static func verifySignature(of url: URL) throws {
        let rule = """
            identifier "com.trycua.driver" and anchor apple generic and
            certificate 1[field.1.2.840.113635.100.6.2.6] exists and
            certificate leaf[field.1.2.840.113635.100.6.1.13] exists and
            certificate leaf[subject.OU] = "YCK386LBJ7"
            """
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard url.resolvingSymlinksInPath().path == url.path,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw ComputerError("Не удалось проверить подпись Cua Driver. Установите официальную версию.")
        }
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "dev.commondev.cua.write")
    private let timeout: Duration
    private var closed = false
    private var initialized = false
    private var sequence = 0
    private var busy = false
    private var queue: [CheckedContinuation<Void, Error>] = []
    private var pending: CheckedContinuation<[String: Any], Error>?
    private static let disconnected = ComputerError("Связь с Cua Driver прервана. Проверьте результат действия перед повтором.")

    convenience init() throws {
        try Self.verifyInstallation()
        try self.init(launch: Self.executable, timeout: .seconds(25))
    }

    #if DEBUG
    convenience init(fixture: URL, timeout: Duration = .seconds(4)) throws {
        try self.init(launch: fixture, timeout: timeout)
    }
    #endif

    private init(launch: URL, timeout: Duration) throws {
        self.timeout = timeout
        process.executableURL = launch
        process.arguments = ["mcp"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw Self.disconnected }
        do { try process.run() }
        catch { throw ComputerError("Не удалось запустить Cua Driver.") }
        let handle = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            readLoop: while true {
                let chunk = handle.availableData
                guard !chunk.isEmpty else { break }
                buffer.append(chunk)
                guard buffer.count <= 24 * 1024 * 1024 else { break }
                while let end = buffer.firstIndex(of: 10) {
                    let line = buffer[..<end]
                    buffer.removeSubrange(...end)
                    guard let reply = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          reply["jsonrpc"] as? String == "2.0" else { break readLoop }
                    if reply["id"] == nil, let method = reply["method"] as? String,
                       method.hasPrefix("notifications/") { continue }
                    DispatchQueue.main.async { [weak self] in self?.receive(reply) }
                }
            }
            DispatchQueue.main.async { [weak self] in self?.close() }
        }
    }

    func call(_ tool: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard !closed, queue.count < 8 else { throw Self.disconnected }
        return try await withTaskCancellationHandler {
            if busy {
                try await withCheckedThrowingContinuation { queue.append($0) }
            }
            busy = true
            defer {
                if queue.isEmpty { busy = false }
                else { queue.removeFirst().resume() }
            }
            try Task.checkCancellation()
            if !initialized {
                let version = "2025-06-18"
                let handshake = try await request("initialize", [
                    "protocolVersion": version, "capabilities": [:] as [String: Any],
                    "clientInfo": ["name": "commondev", "version": "1"]
                ])
                guard handshake["protocolVersion"] as? String == version else {
                    close()
                    throw ComputerError("Версия протокола Cua Driver несовместима с Commondev.")
                }
                try send(["jsonrpc": "2.0", "method": "notifications/initialized"])
                initialized = true
            }
            return try await request("tools/call", ["name": tool, "arguments": arguments])
        } onCancel: {
            Task { @MainActor in self.close() }
        }
    }

    private func send(_ message: [String: Any]) throws {
        try Task.checkCancellation()
        guard !closed, process.isRunning, JSONSerialization.isValidJSONObject(message),
              var data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes), data.count <= 128 * 1024 else {
            throw Self.disconnected
        }
        data.append(10)
        let bytes = data
        let handle = input.fileHandleForWriting
        writer.async { [weak self] in
            do { try handle.write(contentsOf: bytes) }
            catch { DispatchQueue.main.async { [weak self] in self?.close() } }
        }
    }

    private func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        sequence += 1
        let id = sequence
        let timer = Task { [weak self, timeout] in
            try await Task.sleep(for: timeout)
            if self?.sequence == id && self?.pending != nil { self?.close() }
        }
        defer { timer.cancel() }
        let result: [String: Any]
        do {
            result = try await withCheckedThrowingContinuation { continuation in
                do {
                    try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
                    pending = continuation
                } catch { continuation.resume(throwing: error) }
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        return result
    }

    private func receive(_ message: [String: Any]) {
        guard !closed, let continuation = pending, message["method"] == nil,
              message["id"] as? Int == sequence else { close(); return }
        pending = nil
        // Neither JSON-RPC errors nor tool-level errors are safe for the chat.
        guard message["error"] == nil, let result = message["result"] as? [String: Any],
              result["isError"] == nil || result["isError"] as? Bool == false else {
            let content = (message["result"] as? [String: Any])?["content"] as? [[String: Any]]
            let permissions = content?.contains { ($0["text"] as? String)?.hasPrefix("permissions_pending:") == true } == true
            continuation.resume(throwing: ComputerError(permissions
                ? "Для CuaDriver нужны «Универсальный доступ» и «Запись экрана». Откройте настройки курсора."
                : "Cua Driver не подтвердил действие. Проверьте разрешения и состояние окна."))
            return
        }
        continuation.resume(returning: result)
    }

    func close() {
        guard !closed else { return }
        closed = true
        if process.isRunning { process.terminate() }
        let handle = input.fileHandleForWriting
        writer.async { try? handle.close() }
        pending?.resume(throwing: Self.disconnected)
        pending = nil
        for waiter in queue { waiter.resume(throwing: Self.disconnected) }
        queue.removeAll()
    }
}
