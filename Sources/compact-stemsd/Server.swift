import CompactStems
import Darwin
import Foundation

private struct Request: Decodable {
    let id: Int
    let operation: String
    let source: String
    let directory: String
    let name: String
}

private struct Reply: Encodable {
    let id: Int
    let ok: Bool
    var files: [String: String]?
    var error: String?
}

/// Requests from standard input. Windows overtake songs.
private final class Inbox: @unchecked Sendable {
    private let condition = NSCondition()
    private var requests: [Request] = []
    private var closed = false
    /// Whether this process put itself at background priority. A client may also raise it from outside
    /// just before it sends a window, so change the priority only on transitions.
    private var low = false

    func read(reject: (String) -> Void) {
        while let line = readLine() {
            guard let item = try? JSONDecoder().decode(Request.self, from: Data(line.utf8)) else {
                reject("Malformed request.")
                continue
            }
            condition.withLock {
                requests.append(item)
                if item.operation == "window" { pace(low: false) }
                condition.signal()
            }
        }
        condition.withLock {
            closed = true
            condition.broadcast()
        }
    }

    var isClosed: Bool { condition.withLock { closed } }

    func next() -> Request? {
        condition.withLock {
            while requests.isEmpty && !closed { condition.wait() }
            return takeWindow() ?? (requests.isEmpty ? nil : requests.removeFirst())
        }
    }

    /// Takes a window during a song. Waits up to `wait` seconds for one, then lowers the priority again.
    func nextWindow(wait: TimeInterval) -> Request? {
        condition.withLock {
            let limit = Date(timeIntervalSinceNow: wait)
            while !requests.contains(where: { $0.operation == "window" }), !closed, wait > 0,
                  condition.wait(until: limit) {}
            let window = takeWindow()
            if window == nil { pace(low: true) }
            return window
        }
    }

    func songFinished() { condition.withLock { pace(low: false) } }

    private func pace(low next: Bool) {
        if next != low { next ? ProcessPriority.background() : ProcessPriority.normal() }
        low = next
    }

    private func takeWindow() -> Request? {
        requests.firstIndex { $0.operation == "window" }.map { requests.remove(at: $0) }
    }
}

@main
struct Server {
    private let root: URL
    private let inbox = Inbox()
    private let separator: StemSeparator
    private static let output = NSLock()

    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            FileHandle.standardError.write(Data("Usage: compact-stemsd MODEL ROOT_DIRECTORY\nSee docs/helper.md.\n".utf8))
            exit(2)
        }
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0)
        do {
            let separator = try StemSeparator(modelURL: URL(fileURLWithPath: arguments[1]))
            try separator.warmUp()
            let server = Server(root: URL(fileURLWithPath: arguments[2]).resolvingSymlinksInPath(), separator: separator)
            emit(Reply(id: 0, ok: true))
            DispatchQueue.global(qos: .userInitiated).async {
                server.inbox.read { emit(Reply(id: -1, ok: false, error: $0)) }
            }
            while let request = server.inbox.next() { server.handle(request) }
        } catch {
            FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private init(root: URL, separator: StemSeparator) {
        self.root = root
        self.separator = separator
    }

    private static func emit(_ reply: Reply) {
        guard let data = try? JSONEncoder().encode(reply) else { return }
        output.withLock { FileHandle.standardOutput.write(data + Data([10])) }
    }

    /// Input and output must both lie inside the root directory.
    private func paths(_ request: Request) throws -> (source: URL, directory: URL) {
        guard request.name.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil else {
            throw StemError.invalidRequest("`name` may contain only letters, digits, _ and - (at most 128).")
        }
        let directory = URL(fileURLWithPath: request.directory).resolvingSymlinksInPath()
        let source = URL(fileURLWithPath: request.source).resolvingSymlinksInPath()
        guard (directory.path + "/").hasPrefix(root.path + "/"), source.path.hasPrefix(root.path + "/") else {
            throw StemError.invalidRequest("`source` and `directory` must be inside the root directory.")
        }
        return (source, directory)
    }

    private func window(_ request: Request) throws -> [String: String] {
        let (source, directory) = try paths(request)
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        guard data.count == 2 * StemSeparator.windowFrames * MemoryLayout<Float>.stride else {
            throw StemError.invalidRequest("A window is \(StemSeparator.windowFrames) interleaved stereo Float32 frames.")
        }
        var out = try data.withUnsafeBytes { try separator.separateWindow($0.bindMemory(to: Float.self)) }
        let url = directory.appendingPathComponent("\(request.name)-stems.f32le")
        try out.withUnsafeMutableBytes {
            try Data(bytesNoCopy: $0.baseAddress!, count: $0.count, deallocator: .none).write(to: url, options: .withoutOverwriting)
        }
        return ["pcm": url.path]
    }

    private func song(_ request: Request) throws -> [String: String] {
        let (source, directory) = try paths(request)
        defer { inbox.songFinished() }
        return try separator.separateFile(source, into: directory, name: request.name, betweenWindows: {
            if inbox.isClosed { throw CancellationError() }
            // Windows tend to arrive in bursts. After one, wait briefly before going back to the song.
            var wait = 0.0
            while let window = inbox.nextWindow(wait: wait) {
                handle(window)
                wait = 0.03
            }
        }).mapValues(\.path)
    }

    private func handle(_ request: Request) {
        do {
            let files = try autoreleasepool {
                switch request.operation {
                case "window": return try window(request)
                case "separate": return try song(request)
                default: throw StemError.invalidRequest("Unknown operation \(request.operation).")
                }
            }
            Self.emit(Reply(id: request.id, ok: true, files: files))
        } catch {
            Self.emit(Reply(id: request.id, ok: false, error: error.localizedDescription))
        }
    }
}
