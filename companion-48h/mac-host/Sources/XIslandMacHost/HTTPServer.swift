import Foundation
import Network

/// Single-port HTTP + WebSocket server on Network.framework.
///
/// Routes:
///   GET  /                 PWA index when --pwa-dir is set (same-origin
///                          hosting, bridge-protocol-v2 §五), otherwise the
///                          embedded smoke-test page (no auth either way;
///                          the page still needs the token for /ws)
///   GET  /<asset>          PWA static files from --pwa-dir (no auth,
///                          path-traversal guarded)
///   GET  /health           liveness + permission status (no auth, no data)
///   GET  /api/windows      window list            (token)
///   GET  /api/permissions  permission status      (token)
///   POST /api/inject       {text, submit, mode, pid} (token)
///   POST /api/approval-request  agent submits approval (token) -> 202
///   GET  /api/approval-requests pending list (token)
///   GET  /api/approval-requests/<id>  status + receipt, agent polls (token)
///   POST /api/approval-requests/<id>/cancel (token)
///   POST /api/task-event   categorized push to followers (token) -> 202
///   GET  /api/devices      paired devices + scopes (token)
///   POST /api/devices/<pairingId>/revoke (token)
///   WS   /ws?token=...     control + frame stream (token)
///
/// Token sources: `Authorization: Bearer <t>`, `X-Host-Token: <t>`, or
/// `?token=<t>` (browsers cannot set headers on WebSocket, hence query).
/// Plain HTTP on purpose for the LAN spike: no TLS, so never port-forward
/// this to the internet; use Tailscale / a TLS reverse proxy for remote.
final class HTTPServer {
    private let core: HostCore
    fileprivate let config: HostConfig
    private let queue = DispatchQueue(label: "xisland.machost.server", qos: .userInitiated)
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: ClientSession] = [:]
    private let lock = NSLock()

    init(core: HostCore) {
        self.core = core
        self.config = core.config
    }

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: config.port) else {
            throw ServerError.badPort(config.port)
        }
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host(config.bindAddress), port: port
        )
        let listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                FileHandle.standardError.write(Data(
                    "XIslandMacHost listening on \(self?.config.bindAddress ?? "?"):\(self?.config.port ?? 0)\n".utf8
                ))
            case .failed(let error):
                FileHandle.standardError.write(Data("listener failed: \(error)\n".utf8))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    enum ServerError: Error, CustomStringConvertible {
        case badPort(UInt16)
        var description: String {
            switch self { case .badPort(let port): return "invalid port \(port)" }
        }
    }

    /// Hard cap on concurrent sessions: the LAN/loopback spike serves one
    /// phone; unbounded accepts are a trivial memory/queue DoS.
    static let maxSessions = 64
    /// Bodies are small JSON (inject text / approval request). Anything
    /// larger is rejected before it is buffered, authenticated or not.
    static let maxBodyBytes = 256 * 1024

    private func accept(_ connection: NWConnection) {
        lock.lock()
        let full = sessions.count >= Self.maxSessions
        lock.unlock()
        if full { connection.cancel(); return }
        let session = ClientSession(connection: connection, server: self, core: core, queue: queue)
        lock.lock()
        sessions[ObjectIdentifier(session)] = session
        lock.unlock()
        session.start()
    }

    fileprivate func sessionEnded(_ session: ClientSession) {
        lock.lock()
        sessions.removeValue(forKey: ObjectIdentifier(session))
        lock.unlock()
        core.unregister(session)
    }

    /// CSRF / DNS-rebinding guard for the no-token loopback mode: without
    /// a token, any website the user visits could otherwise WebSocket or
    /// POST to 127.0.0.1 and inject text / start capture. Browsers always
    /// send Origin on such requests; non-browser local agents do not.
    /// When a token is configured it is the gate and cross-origin PWA
    /// hosting stays possible.
    static func browserOriginAllowed(headers: [String: String],
                                     tokenConfigured: Bool) -> Bool {
        if tokenConfigured { return true }
        // Host must be a loopback name or an IP literal; a rebinding
        // hostname (evil.example -> 127.0.0.1) is rejected outright.
        let hostHeader = (headers["host"] ?? "").lowercased()
        let hostName: String
        if hostHeader.hasPrefix("[") {
            hostName = hostHeader.split(separator: "]").first.map { String($0) + "]" } ?? ""
        } else {
            hostName = hostHeader.split(separator: ":").first.map(String.init) ?? ""
        }
        let hostOK = hostName == "localhost" || hostName.hasSuffix(".localhost")
            || hostName == "127.0.0.1" || hostName == "[::1]"
            || (!hostName.isEmpty
                && hostName.allSatisfy({ $0.isNumber || $0 == "." })
                && hostName.contains("."))
        guard hostOK else { return false }
        guard let origin = headers["origin"], !origin.isEmpty else { return true }
        guard let url = URL(string: origin), let originHost = url.host?.lowercased()
        else { return false }
        // Exact authority match: same host on another port is another
        // origin (a local dev server must not drive the host either).
        let bracketed = originHost.contains(":") ? "[\(originHost)]" : originHost
        let originAuthority = url.port.map { "\(bracketed):\($0)" } ?? bracketed
        return originAuthority == hostHeader
    }

    fileprivate func authorized(headers: [String: String], query: [String: String]) -> Bool {
        if let auth = headers["authorization"], auth.hasPrefix("Bearer ") {
            return config.accepts(token: String(auth.dropFirst("Bearer ".count)))
        }
        if let header = headers["x-host-token"] {
            return config.accepts(token: header)
        }
        return config.accepts(token: query["token"])
    }
}

// MARK: - Per-connection session

final class ClientSession: ClientSink {
    private let connection: NWConnection
    private weak var server: HTTPServer?
    private let core: HostCore
    private let queue: DispatchQueue
    private var buffer = Data()
    private var upgraded = false
    private let parser = WSFrameParser()
    private let sendLock = NSLock()
    private var binaryInFlight = false
    private var closed = false

    init(connection: NWConnection, server: HTTPServer, core: HostCore, queue: DispatchQueue) {
        self.connection = connection
        self.server = server
        self.core = core
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop()
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.handleIncoming(data)
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            // If close() already cancelled the connection, the next receive
            // completes with an error and close() is idempotent.
            self.receiveLoop()
        }
    }

    private func handleIncoming(_ data: Data) {
        if upgraded {
            feedWebSocket(data)
            return
        }
        buffer.append(data)
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > 64 * 1024 { close() } // header flood guard
            return
        }
        let headerData = buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound)
        let rest = buffer.subdata(in: headerEnd.upperBound..<buffer.endIndex)
        guard let request = HTTPRequest.parse(headerData) else {
            respond(status: 400, contentType: "text/plain", body: Data("bad request".utf8))
            return
        }
        if request.contentLength > HTTPServer.maxBodyBytes {
            respondJSON(status: 413, object: ["error": "bodyTooLarge",
                                              "message": "body exceeds \(HTTPServer.maxBodyBytes) bytes"])
            return
        }
        // Wait for the full body before routing POSTs.
        if request.contentLength > rest.count {
            return // buffer keeps header+partial body; next chunk re-enters here
        }
        let body = rest.prefix(request.contentLength)
        let leftover = rest.dropFirst(request.contentLength)
        buffer = Data()
        route(request, body: Data(body), leftover: Data(leftover))
    }

    // MARK: Routing

    private func route(_ request: HTTPRequest, body: Data, leftover: Data) {
        guard HTTPServer.browserOriginAllowed(
            headers: request.headers,
            tokenConfigured: server?.config.token != nil) else {
            respondJSON(status: 403, object: ["error": "forbiddenOrigin",
                                              "message": "cross-origin browser requests require a token"])
            return
        }
        let isUpgrade = (request.headers["upgrade"] ?? "").lowercased() == "websocket"
        if isUpgrade {
            handleUpgrade(request, leftover: leftover)
            return
        }
        switch (request.method, request.path) {
        case ("OPTIONS", _):
            respond(status: 204, contentType: "text/plain", body: Data())
        case ("GET", "/"), ("HEAD", "/"):
            if let pwaDirectory = server?.config.pwaDirectory {
                serveStaticFile(root: pwaDirectory, requestPath: "/index.html",
                                headOnly: request.method == "HEAD")
            } else {
                respond(status: 200, contentType: "text/html; charset=utf-8",
                        body: Data(EmbeddedPage.html.utf8),
                        headOnly: request.method == "HEAD")
            }
        case ("GET", "/health"):
            respondJSON(status: 200, object: [
                "ok": true, "version": 1, "permissions": core.permissionObject(),
            ])
        case ("GET", "/api/permissions"):
            guard requireAuth(request) else { return }
            respondJSON(status: 200, object: ["permissions": core.permissionObject()])
        case ("GET", "/api/windows"):
            guard requireAuth(request) else { return }
            Task { [weak self] in
                guard let self = self else { return }
                do {
                    let windows = try await WindowCatalog.listWindows()
                    self.respondJSON(status: 200, object: [
                        "windows": windows.map { self.core.windowObject($0) },
                    ])
                } catch {
                    self.respondJSON(status: 503, object: [
                        "error": "listWindowsFailed", "message": String(describing: error),
                    ])
                }
            }
        case ("POST", "/api/inject"):
            guard requireAuth(request) else { return }
            guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let text = object["text"] as? String else {
                respondJSON(status: 400, object: ["error": "badRequest",
                                                  "message": "JSON body with text is required"])
                return
            }
            core.inject(text: text,
                        mode: object["mode"] as? String,
                        submit: object["submit"] as? Bool ?? false,
                        pid: (object["pid"] as? NSNumber)?.int32Value) { [weak self] result in
                switch result {
                case .success:
                    self?.respondJSON(status: 200, object: ["ok": true])
                case .failure(let error):
                    self?.respondJSON(status: 503, object: ["error": "injectFailed",
                                                            "message": error.description])
                }
            }
        case ("POST", "/api/approval-request"):
            guard requireAuth(request) else { return }
            guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                respondJSON(status: 400, object: ["error": "badRequest",
                                                  "message": "JSON approval request body is required"])
                return
            }
            var params: [String: String] = [:]
            if let raw = object["params"] as? [String: Any] {
                for (key, value) in raw { params[key] = "\(value)" }
            }
            do {
                let submitted = try core.submitApprovalRequest(
                    id: object["id"] as? String ?? object["requestId"] as? String,
                    sessionId: object["sessionId"] as? String,
                    agent: object["agent"] as? String,
                    title: object["title"] as? String,
                    category: object["category"] as? String,
                    risk: object["risk"] as? String,
                    action: object["action"] as? String,
                    params: params,
                    ttlMs: (object["ttlMs"] as? NSNumber)?.doubleValue)
                respondJSON(status: 202, object: ["ok": true,
                                                  "request": submitted.wireObject()])
            } catch let error as ApprovalRouter.SubmitError {
                respondJSON(status: 400, object: ["error": error.code,
                                                  "message": error.description])
            } catch {
                respondJSON(status: 500, object: ["error": "approvalSubmitFailed",
                                                  "message": String(describing: error)])
            }
        case ("POST", "/api/task-event"):
            guard requireAuth(request) else { return }
            guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let category = object["category"] as? String,
                  FollowRegistry.categories.contains(category) else {
                respondJSON(status: 400, object: [
                    "error": "badRequest",
                    "message": "category must be supplement|approval|completion"])
                return
            }
            let delivered = core.submitTaskEvent(
                category: category,
                windowID: (object["windowID"] as? NSNumber)?.intValue,
                sessionId: object["sessionId"] as? String,
                title: object["title"] as? String,
                detail: object["detail"] as? String,
                state: object["state"] as? String)
            respondJSON(status: 202, object: ["ok": true,
                                              "delivered": delivered])
        case ("GET", "/api/devices"):
            guard requireAuth(request) else { return }
            guard let provider = core.deviceListProvider else {
                respondJSON(status: 503, object: [
                    "error": "deviceListUnavailable",
                    "message": "signaling bridge not configured on this host"])
                return
            }
            provider { [weak self] object in
                guard let object = object else {
                    self?.respondJSON(status: 503, object: [
                        "error": "deviceListFailed",
                        "message": "signaling device list fetch failed"])
                    return
                }
                self?.respondJSON(status: 200, object: object)
            }
        case ("GET", "/api/approval-requests"):
            guard requireAuth(request) else { return }
            respondJSON(status: 200, object: [
                "requests": core.approvalRouter.pending().map { $0.wireObject() },
            ])
        default:
            if request.method == "POST",
               request.path.hasPrefix("/api/devices/"),
               request.path.hasSuffix("/revoke") {
                guard requireAuth(request) else { return }
                let rest = String(request.path.dropFirst("/api/devices/".count)
                    .dropLast("/revoke".count))
                guard !rest.isEmpty, !rest.contains("/") else {
                    respondJSON(status: 404, object: ["error": "notFound",
                                                      "path": request.path])
                    return
                }
                guard let provider = core.deviceRevokeProvider else {
                    respondJSON(status: 503, object: [
                        "error": "deviceRevokeUnavailable",
                        "message": "signaling bridge not configured on this host"])
                    return
                }
                // Local token-authenticated API: may revoke any device
                // of this host (selfOnly=false), unlike the phone.
                provider(rest, false) { [weak self] object in
                    guard let object = object else {
                        self?.respondJSON(status: 503, object: [
                            "error": "deviceRevokeFailed",
                            "message": "signaling device revoke failed"])
                        return
                    }
                    if let error = object["error"] as? String {
                        self?.respondJSON(status: 404, object: [
                            "error": error,
                            "message": object["message"] as? String ?? error])
                        return
                    }
                    self?.respondJSON(status: 200, object: object)
                }
                return
            }
            if request.path.hasPrefix("/api/approval-requests/") {
                guard requireAuth(request) else { return }
                let rest = String(request.path.dropFirst("/api/approval-requests/".count))
                let parts = rest.split(separator: "/").map(String.init)
                if request.method == "GET", parts.count == 1,
                   let found = core.approvalRouter.request(id: parts[0]) {
                    respondJSON(status: 200, object: ["request": found.wireObject()])
                } else if request.method == "POST", parts.count == 2,
                          parts[1] == "cancel",
                          let cancelled = core.cancelApprovalRequest(id: parts[0]) {
                    respondJSON(status: 200, object: ["ok": true,
                                                      "request": cancelled.wireObject()])
                } else {
                    respondJSON(status: 404, object: ["error": "approvalUnknownRequest",
                                                      "path": request.path])
                }
                return
            }
            if (request.method == "GET" || request.method == "HEAD"),
               let pwaDirectory = server?.config.pwaDirectory,
               !request.path.hasPrefix("/api/") {
                serveStaticFile(root: pwaDirectory, requestPath: request.path,
                                headOnly: request.method == "HEAD")
            } else {
                respondJSON(status: 404, object: ["error": "notFound", "path": request.path])
            }
        }
    }

    /// Same-origin PWA hosting. The page and its assets are public (the
    /// WebSocket/API token is still the gate), but the filesystem is not:
    /// percent-decoding happens before component checks, ".." and hidden
    /// components are rejected, and the symlink-resolved target must stay
    /// under the symlink-resolved root.
    private func serveStaticFile(root: String, requestPath: String, headOnly: Bool) {
        guard let resolved = StaticFiles.resolve(root: root, requestPath: requestPath) else {
            respondJSON(status: 404, object: ["error": "notFound", "path": requestPath])
            return
        }
        guard let data = try? Data(contentsOf: resolved) else {
            respondJSON(status: 404, object: ["error": "notFound", "path": requestPath])
            return
        }
        let name = resolved.lastPathComponent
        // index.html and the service worker must revalidate so PWA
        // updates land; hashed/long-lived assets can cache briefly.
        let cache = (name == "index.html" || name == "sw.js")
            ? "no-cache" : "public, max-age=3600"
        respond(status: 200,
                contentType: StaticFiles.mimeType(forPathExtension: resolved.pathExtension),
                body: data,
                extraHeaders: ["Cache-Control": cache],
                headOnly: headOnly)
    }

    private func requireAuth(_ request: HTTPRequest) -> Bool {
        guard let server = server,
              server.authorized(headers: request.headers, query: request.query) else {
            respondJSON(status: 401, object: ["error": "unauthorized",
                                              "message": "missing or wrong token"])
            return false
        }
        return true
    }

    private func handleUpgrade(_ request: HTTPRequest, leftover: Data) {
        guard request.path == "/ws" else {
            respondJSON(status: 404, object: ["error": "notFound", "path": request.path])
            return
        }
        guard requireAuth(request) else { return }
        guard let key = request.headers["sec-websocket-key"], !key.isEmpty else {
            respond(status: 400, contentType: "text/plain", body: Data("missing Sec-WebSocket-Key".utf8))
            return
        }
        let accept = WebSocketCodec.acceptKey(for: key)
        let response = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
        upgraded = true
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            guard let self = self else { return }
            self.core.register(self)
            if !leftover.isEmpty { self.feedWebSocket(leftover) }
        })
    }

    private func feedWebSocket(_ data: Data) {
        do {
            for frame in try parser.feed(data) {
                switch frame.opcode {
                case .text:
                    if let message = JSONWire.decodeControlMessage(frame.payload) {
                        core.handle(message, from: self)
                    } else {
                        sendText(JSONWire.encodeObject(
                            ["type": "error", "code": "badJSON",
                             "message": "control messages must be JSON"]) ?? Data())
                    }
                case .ping:
                    sendRaw(WebSocketCodec.encode(opcode: .pong, payload: frame.payload))
                case .close:
                    sendRaw(WebSocketCodec.encode(opcode: .close, payload: Data()))
                    close()
                    return
                case .binary, .pong, .continuation:
                    break // clients send control as text; binary/pong need no action
                }
            }
        } catch {
            close() // protocol violation (unmasked / oversized / reserved opcode)
        }
    }

    // MARK: Sending

    func sendText(_ data: Data) {
        guard upgraded, !data.isEmpty else { return }
        sendRaw(WebSocketCodec.encode(opcode: .text, payload: data))
    }

    func sendBinary(_ data: Data) {
        // Latest-frame-wins on the socket too: if the previous frame has not
        // flushed yet, drop this one instead of building a stale backlog.
        sendLock.lock()
        if binaryInFlight || closed || !upgraded {
            sendLock.unlock()
            return
        }
        binaryInFlight = true
        sendLock.unlock()
        let framed = WebSocketCodec.encode(opcode: .binary, payload: data)
        connection.send(content: framed, completion: .contentProcessed { [weak self] _ in
            guard let self = self else { return }
            self.sendLock.lock()
            self.binaryInFlight = false
            self.sendLock.unlock()
        })
    }

    private func sendRaw(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func respondJSON(status: Int, object: [String: Any]) {
        respond(status: status, contentType: "application/json",
                body: JSONWire.encodeObject(object) ?? Data("{}".utf8))
    }

    private func respond(status: Int, contentType: String, body: Data,
                         extraHeaders: [String: String] = [:],
                         headOnly: Bool = false) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 204: reason = "No Content"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 413: reason = "Payload Too Large"
        case 404: reason = "Not Found"
        case 503: reason = "Service Unavailable"
        default: reason = "Status"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Access-Control-Allow-Headers: Authorization, Content-Type, X-Host-Token\r\n"
        head += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        for (key, value) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            head += "\(key): \(value)\r\n"
        }
        head += "Connection: close\r\n\r\n"
        var payload = Data(head.utf8)
        if !headOnly { payload.append(body) }
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }

    private func close() {
        sendLock.lock()
        if closed {
            sendLock.unlock()
            return
        }
        closed = true
        sendLock.unlock()
        connection.cancel()
        server?.sessionEnded(self)
    }
}

// MARK: - HTTP request parsing

struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String] // lowercased keys
    var contentLength: Int

    static func parse(_ headerData: Data) -> HTTPRequest? {
        guard let text = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])

        var path = target
        var query: [String: String] = [:]
        if let qIndex = target.firstIndex(of: "?") {
            path = String(target[..<qIndex])
            let queryString = String(target[target.index(after: qIndex)...])
            for pair in queryString.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    query[String(kv[0])] = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                } else if kv.count == 1 {
                    query[String(kv[0])] = ""
                }
            }
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return HTTPRequest(
            method: method,
            path: path,
            query: query,
            headers: headers,
            contentLength: max(0, Int(headers["content-length"] ?? "0") ?? 0)
        )
    }
}

// MARK: - Static PWA files

enum StaticFiles {
    /// Resolve a request path to a regular file under `root`, or nil when
    /// the path escapes the root, names a hidden file, or does not exist.
    /// A directory resolves to its index.html.
    static func resolve(root: String, requestPath: String) -> URL? {
        guard let decoded = requestPath.removingPercentEncoding,
              !decoded.contains("\0") else { return nil }
        var components: [String] = []
        for component in decoded.split(separator: "/") {
            let part = String(component)
            if part == "." { continue }
            // ".." (traversal), dotfiles (.env, .git) and backslash
            // separators never reach the filesystem.
            if part == ".." || part.hasPrefix(".") || part.contains("\\") {
                return nil
            }
            components.append(part)
        }
        if components.isEmpty { components = ["index.html"] }

        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        var target = rootURL
        for component in components {
            target.appendPathComponent(component)
        }
        target = target.resolvingSymlinksInPath().standardizedFileURL
        guard target.path == rootURL.path
                || target.path.hasPrefix(rootURL.path + "/") else { return nil }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path,
                                             isDirectory: &isDirectory) else {
            return nil
        }
        if isDirectory.boolValue {
            target.appendPathComponent("index.html")
            target = target.resolvingSymlinksInPath().standardizedFileURL
            guard target.path.hasPrefix(rootURL.path + "/") else { return nil }
            guard FileManager.default.fileExists(atPath: target.path) else { return nil }
        }
        // Refuse absurdly large files; PWA assets are small by design.
        let attributes = try? FileManager.default.attributesOfItem(atPath: target.path)
        if let size = (attributes?[.size] as? NSNumber)?.intValue,
           size > 16 * 1024 * 1024 {
            return nil
        }
        return target
    }

    static func mimeType(forPathExtension ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "json", "map": return "application/json; charset=utf-8"
        case "webmanifest": return "application/manifest+json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "ico": return "image/x-icon"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "txt": return "text/plain; charset=utf-8"
        case "wasm": return "application/wasm"
        default: return "application/octet-stream"
        }
    }
}
