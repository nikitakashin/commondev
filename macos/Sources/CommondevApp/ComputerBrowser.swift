import AgentCore
import AppKit

struct ComputerError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
    static let closed = ComputerError("Связь с браузером прервана. Результат последнего действия неизвестен.")
    static let frame = ComputerError("Нельзя безопасно показать этот кадр.")
}

/// Transport for one temporary Chrome profile. Only compiled-in RPC operations
/// reach the helper. Frame data never enters the model's message dictionary.
@MainActor
final class ComputerBrowser {
    static let bounds = CGSize(width: 1024, height: 640)
    struct Box: Decodable {
        let left, top, width, height: Double
        var rect: CGRect { CGRect(x: left, y: top, width: width, height: height) }
    }
    struct Reply: Decodable {
        let id: Int
        let error, address, origin, observation, name, role: String?
        let x, y, left, top, width, height: Double?
        let ok, found, editable: Bool?
        let data: Data?
        let generation: Int?
        let rects: [Box]?

        func destination() throws -> (CGPoint, CGRect) {
            guard let x, let y, let left, let top, let width, let height else { throw ComputerError.closed }
            return (CGPoint(x: x, y: y), CGRect(x: left, y: top, width: width, height: height))
        }

        func previewImage(maskFields: Bool) throws -> CGImage {
            guard let data, let rects, let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
                  image.width == 1024, image.height == 640 else { throw ComputerError.frame }
            if !maskFields || rects.isEmpty { return image }
            guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw ComputerError.frame
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            context.setFillColor(CGColor(gray: 0.72, alpha: 1))
            for box in rects {
                let rect = box.rect
                context.fill(CGRect(x: rect.minX, y: CGFloat(image.height) - rect.maxY,
                                    width: rect.width, height: rect.height).integral)
            }
            guard let output = context.makeImage() else { throw ComputerError.frame }
            return output
        }
    }

    private struct Message: Encodable {
        let id: Int
        let op: String
        let request: ComputerUseRequest?
        let x, y: CGFloat?
    }

    private let process = Process()
    private let input = Pipe()
    private var sequence = 0
    private var pending = [Int: CheckedContinuation<Reply, Error>]()
    private var closed = false

    init(node: URL? = nil) throws {
        guard let runtime = node ?? Bundle.main.resourceURL?.appendingPathComponent("FreeLLMAPI/node"),
              FileManager.default.isExecutableFile(atPath: runtime.path),
              let script = Bundle.module.url(forResource: "computer-browser", withExtension: "mjs") else {
            throw ComputerError("Для управления браузером запустите собранное приложение с Node.js.")
        }
        let output = Pipe()
        process.executableURL = runtime
        process.arguments = [script.path]
        process.currentDirectoryURL = script.deletingLastPathComponent()
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let handle = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            let decoder = JSONDecoder()
            while true {
                let chunk = handle.availableData
                guard !chunk.isEmpty else { break }
                buffer.append(chunk)
                if buffer.count > 4_000_000 { break }
                while let end = buffer.firstIndex(of: 10) {
                    guard let reply = try? decoder.decode(Reply.self, from: buffer[..<end]) else {
                        DispatchQueue.main.async { [weak self] in self?.close() }
                        return
                    }
                    buffer.removeSubrange(...end)
                    DispatchQueue.main.async { [weak self] in self?.receive(reply) }
                }
            }
            DispatchQueue.main.async { [weak self] in self?.close() }
        }
    }

    private func receive(_ reply: Reply) {
        guard let continuation = pending.removeValue(forKey: reply.id) else { return }
        if let error = reply.error { continuation.resume(throwing: ComputerError(error)) }
        else { continuation.resume(returning: reply) }
    }

    @discardableResult
    func call(_ op: String, _ request: ComputerUseRequest? = nil, point: CGPoint? = nil) async throws -> Reply {
        try Task.checkCancellation()
        guard !closed, process.isRunning else { throw ComputerError.closed }
        sequence += 1
        let id = sequence
        var data = try JSONEncoder().encode(Message(id: id, op: op, request: request, x: point?.x, y: point?.y))
        data.append(10)
        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(25))
            if self?.pending[id] != nil { self?.close() }
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            let reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Reply, Error>) in
                pending[id] = continuation
                do { try input.fileHandleForWriting.write(contentsOf: data) }
                catch { close() }
            }
            try Task.checkCancellation()
            return reply
        } onCancel: {
            // Closing a preview needn't cancel the agent; stopping the agent
            // always destroys the profile, including any unfinished drag.
            if op != "frame" { Task { @MainActor in self.close() } }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        for continuation in pending.values { continuation.resume(throwing: ComputerError.closed) }
        pending.removeAll()
    }
}
