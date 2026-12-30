import Foundation
import Network

/// 只读的本机静态服务：把 bundle 里的 PWA 用 http://127.0.0.1:<port>/ 供出来。
///
/// 为什么不用 file://：file 源不是安全上下文，WebCrypto（配对签名要 Ed25519）
/// 和 Service Worker 都会失效；127.0.0.1 天然是安全上下文，规矩最省。
/// 该服务只监听回环、只处理 GET/HEAD、只映射 bundle 目录内的文件。
final class LocalWebServer {

    static let shared = LocalWebServer()

    private let queue = DispatchQueue(label: "dev.xisland.companion.localweb")
    private var listener: NWListener?
    private var root: URL?
    private(set) var port: UInt16 = 0

    private init() {}

    private let portKey = "companion.localPort"

    func owns(_ url: URL) -> Bool {
        port != 0 && url.scheme == "http" && url.host == "127.0.0.1" && url.port == Int(port)
    }

    func start(rootDirectory: URL) throws -> UInt16 {
        if port != 0, root == rootDirectory.standardizedFileURL { return port }
        stop()
        root = rootDirectory.standardizedFileURL
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback

        // WKWebView 以 scheme + host + port 分隔存储。沿用本安装首次分配的回环端口，
        // 端口冲突时不能加载占用方页面，也不能悄悄换空白存储，导致误以为配对丢失。
        let previous = UserDefaults.standard.integer(forKey: portKey)
        let requested = UInt16(exactly: previous).flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        let listener = try NWListener(using: params, on: requested)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }

        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled:
                ready.signal()
            default:
                break
            }
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success, case .ready = listener.state,
              let rawPort = listener.port?.rawValue else {
            listener.cancel()
            throw NSError(domain: "XIslandLocalWeb", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "本地静态服务端口未就绪"])
        }
        UserDefaults.standard.set(Int(rawPort), forKey: portKey)
        self.listener = listener
        self.port = rawPort
        return rawPort
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
    }

    // MARK: - 请求处理

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            guard let data, !data.isEmpty, let request = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let response = self.response(for: request)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    private func response(for request: String) -> Data {
        guard let firstLine = request.split(separator: "\r\n").first else {
            return Self.badRequest()
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return Self.badRequest() }
        let method = String(parts[0])
        guard method == "GET" || method == "HEAD" else { return Self.badRequest() }

        var path = String(parts[1])
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        path = path.removingPercentEncoding ?? path
        if path == "/" || path.isEmpty { path = "/index.html" }
        // 目录逃逸防护：拼接后必须仍在 bundle 的 PWA 目录内
        guard let root else { return Self.notFound() }
        let candidate = URL(fileURLWithPath: root.path + path).standardizedFileURL
        guard candidate.path.hasPrefix(root.path + "/") else { return Self.forbidden() }
        guard let fileData = try? Data(contentsOf: candidate) else { return Self.notFound() }

        let mime = Self.mimeType(for: candidate.pathExtension)
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: \(mime)\r\n"
        header += "Content-Length: \(fileData.count)\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"
        var out = Data(header.utf8)
        if method == "GET" { out.append(fileData) }
        return out
    }

    // MARK: - 小工具

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "webmanifest": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    private static func status(_ code: String, _ text: String) -> Data {
        Data("HTTP/1.1 \(code) \(text)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }
    private static func badRequest() -> Data { status("400", "Bad Request") }
    private static func notFound() -> Data { status("404", "Not Found") }
    private static func forbidden() -> Data { status("403", "Forbidden") }
}
