import AppKit
import Darwin
import Foundation
import DIShared

/// 只有用户明确发送才启动子进程。正文只进标准输入，不写命令行、日志或临时文件。
@MainActor
final class QuickReplyCLI {
    private let environment: [String: String]
    private let binaries: [AgentType: URL]
    private let timeout: TimeInterval
    private var workBuddyScript: URL?
    private var active: Set<UUID> = []
    private enum Event: Sendable {
        case receipt(QuickReplyResult)
        case finished(Bool)
    }

    init(binaries: [AgentType: URL]? = nil, environment: [String: String] = ProcessInfo.processInfo.environment,
         timeout: TimeInterval = 20) {
        self.timeout = timeout
        var env = environment
        for key in ["DI_SESSION_ID", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CODEX_THREAD_ID"] {
            env.removeValue(forKey: key)
        }
        if let binaries {
            self.binaries = binaries
        } else if AppPreferences.isIsolated {
            #if DEBUG
            if let client = Self.isolatedCodex(environment: env, arguments: CommandLine.arguments) {
                self.binaries = [.codex: client.executable]
                env = client.environment
            } else {
                self.binaries = [:]
            }
            #else
            self.binaries = [:]
            #endif
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let directories = IntegrationSetupDiscovery.executableDirectories(home: home, path: "")
            env["PATH"] = directories.map(\.path).joined(separator: ":")
            var found: [AgentType: URL] = [:]
            for (agent, name) in [(AgentType.codex, "codex"), (.claudeCode, "claude")] {
                var files = directories.map { $0.appendingPathComponent(name) }
                if agent == .codex, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
                    files.insert(contentsOf: IntegrationSetupDiscovery.codexExecutables(in: app), at: 0)
                }
                found[agent] = files.first { url in
                    var directory: ObjCBool = false
                    return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
                        && !directory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
                }
            }
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tencent.workbuddy.mac"),
               Bundle(url: app)?.bundleIdentifier == "com.tencent.workbuddy.mac",
               let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: FileManager.default.isExecutableFile) {
                let script = app.appendingPathComponent(WorkBuddyReplyProof.script)
                if FileManager.default.isReadableFile(atPath: script.path) {
                    workBuddyScript = script
                    found[.workBuddy] = URL(fileURLWithPath: node)
                }
            }
            self.binaries = found
        }
        self.environment = env
    }

    #if DEBUG
    /// 仅供显式启动的原生窗口验收。普通夹具、正式配置目录和缺少私有 socket 的进程不启用。
    static func isolatedCodex(environment: [String: String], arguments: [String])
        -> (executable: URL, environment: [String: String])? {
        guard arguments.contains("--ui-test-quick-reply"), arguments.contains("--ui-test-socket"),
              environment["X_ISLAND_TEST_MODE"] == "1", environment["X_ISLAND_TEST_ENFORCE_PEER_AUTH"] == "1",
              let runtime = environment["X_ISLAND_TEST_RUNTIME_DIR"],
              (try? DISocketConfig.validateTestRuntimeDirectory(runtime)) != nil,
              let app = environment["X_ISLAND_TEST_CODEX_BINARY"], app.hasPrefix("/"), app.hasSuffix("/codex"),
              FileManager.default.isExecutableFile(atPath: app) else { return nil }
        let root = URL(fileURLWithPath: runtime, isDirectory: true).resolvingSymlinksInPath()
        for (key, folder) in [("CFFIXED_USER_HOME", "home"), ("CODEX_HOME", "codex")] {
            guard let path = environment[key], path.hasPrefix("/"),
                  URL(fileURLWithPath: path).resolvingSymlinksInPath().path == root.appendingPathComponent(folder).path
            else { return nil }
        }
        // LaunchServices 会重写 HOME 和 PATH。子进程只使用已验证的临时目录与本机工具目录。
        let home = root.appendingPathComponent("home").path
        let keys = ["X_ISLAND_TEST_MODE", "X_ISLAND_TEST_RUNTIME_DIR", "X_ISLAND_TEST_ENFORCE_PEER_AUTH",
                    "NO_PROXY", "HTTP_PROXY", "HTTPS_PROXY", "LANG", "CODEX_HOME"]
        var child = environment.filter { keys.contains($0.key) }
        child["HOME"] = home
        child["CFFIXED_USER_HOME"] = home
        child["TMPDIR"] = root.appendingPathComponent("tmp").path
        child["XDG_CONFIG_HOME"] = home + "/.config"
        child["XDG_CACHE_HOME"] = home + "/.cache"
        child["XDG_DATA_HOME"] = home + "/.local/share"
        child["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        return (URL(fileURLWithPath: app), child)
    }
    #endif

    func executable(for agent: AgentType) -> URL? { binaries[agent] }

    func send(_ text: String, to target: QuickReplyTarget, stillCurrent: @escaping @MainActor () -> Bool,
              finished: @escaping @MainActor (Bool) -> Void) async -> QuickReplyResult {
        guard let binary = binaries[target.agent], [.codex, .claudeCode, .workBuddy].contains(target.agent),
              DIQuickReply.validText(text), active.count < 4, active.insert(target.identity).inserted
        else { return .unavailable }
        var childEnvironment = environment
        if target.agent == .codex { childEnvironment["X_ISLAND_RESUMING_CODEX_THREAD"] = target.nativeID }
        if target.agent == .workBuddy {
            for key in ["CODEBUDDY_CONFIG_DIR", "CODEBUDDY_SESSION_ID", "CODEBUDDY_API_KEY",
                        "CODEBUDDY_BASE_URL", "NODE_PATH", "NODE_OPTIONS"] { childEnvironment.removeValue(forKey: key) }
            let home = childEnvironment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
            childEnvironment["CODEBUDDY_CONFIG_DIR"] = home + "/.workbuddy"
        }
        let script = target.agent == .workBuddy ? workBuddyScript : nil
        let runner = QuickReplyProcess(binary: binary, script: script, environment: childEnvironment, timeout: timeout)
        let (events, writer) = AsyncStream<Event>.makeStream()
        DispatchQueue.global(qos: .userInitiated).async {
            let success = runner.run(target: target, text: text, stillCurrent: stillCurrent,
                                     report: { writer.yield(.receipt($0)) })
            if let success { writer.yield(.finished(success)) }
            writer.finish()
        }
        // 同一批输出可能含接收与结束两条消息，必须先更新接收状态再消费结束回执。
        var iterator = events.makeAsyncIterator()
        guard case .receipt(let receipt) = await iterator.next() else {
            active.remove(target.identity)
            return .unavailable
        }
        if receipt == .accepted {
            Task {
                defer { active.remove(target.identity) }
                if case .finished(let success) = await iterator.next() { finished(success) }
            }
        } else {
            active.remove(target.identity)
        }
        return receipt
    }
}

private struct QuickReplyProcess {
    let binary: URL
    let script: URL?
    let environment: [String: String]
    let timeout: TimeInterval
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func run(target: QuickReplyTarget, text: String, stillCurrent: @escaping @MainActor () -> Bool,
             report: (QuickReplyResult) -> Void) -> Bool? {
        var conversation = QuickReplyProtocol(target: target, text: text)
        let process = Process()
        let input = Pipe(), output = Pipe()
        let exited = DispatchSemaphore(value: 0)
        process.executableURL = binary
        process.environment = environment
        process.arguments = (script.map { [$0.path] } ?? []) + conversation.arguments
        process.currentDirectoryURL = URL(fileURLWithPath: target.directory, isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in exited.signal() }
        let readFD = output.fileHandleForReading.fileDescriptor
        let writeFD = input.fileHandleForWriting.fileDescriptor
        var submitted = false
        var deadline = now + timeout
        do {
            guard fcntl(writeFD, F_SETNOSIGPIPE, 1) != -1, fcntl(writeFD, F_SETFL, O_NONBLOCK) != -1 else { return nil }
            func currentHead() -> Bool {
                guard target.agent == .workBuddy else { return true }
                guard let profile = environment["CODEBUDDY_CONFIG_DIR"] else { return false }
                return WorkBuddyReplyProof.matches(target, home: URL(fileURLWithPath: profile).deletingLastPathComponent())
            }
            guard currentHead() else { report(.changed); return nil }
            try process.run()
            defer {
                try? input.fileHandleForWriting.close()
                if exited.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                    process.terminate()
                    if exited.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                    }
                }
                try? output.fileHandleForReading.close()
            }
            var step = conversation.start
            var buffer = Data()
            var bytes = [UInt8](repeating: 0, count: 32768)
            while now < deadline {
                switch step {
                case .write(let messages):
                    for message in messages { try write(message, to: writeFD, deadline: deadline) }
                case .submit(let object):
                    guard !submitted, currentHead(), DispatchQueue.main.sync(execute: { stillCurrent() }) else {
                        report(.changed)
                        return nil
                    }
                    submitted = true
                    try write(object, to: writeFD, deadline: deadline)
                    if target.agent != .codex { try input.fileHandleForWriting.close() }
                case .accepted:
                    report(.accepted)
                    deadline = now + 3600
                case .rejected(let reason):
                    if !conversation.accepted { report(reason) }
                    return conversation.accepted ? false : nil
                case .finished(let success):
                    if !conversation.accepted { report(.uncertain); return nil }
                    return success
                case .wait: break
                }
                guard let line = try readLine(readFD, deadline: deadline, buffer: &buffer, bytes: &bytes),
                      let frame = try JSONSerialization.jsonObject(with: line) as? QuickReplyProtocol.Object
                else { break }
                step = conversation.receive(frame)
            }
        } catch {
            // CLI 的 stderr 与输出可能包含私有上下文，界面只显示可操作的状态。
        }
        if conversation.accepted { return false }
        report(submitted ? .uncertain : .unavailable)
        return nil
    }

    private func readLine(_ fd: Int32, deadline: TimeInterval, buffer: inout Data, bytes: inout [UInt8]) throws -> Data? {
        var start = buffer.startIndex
        while now < deadline {
            if let end = buffer[start...].firstIndex(of: 10) {
                let line = buffer.prefix(upTo: end)
                buffer.removeSubrange(...end)
                if !line.isEmpty { return line }
                start = buffer.startIndex
                continue
            }
            guard buffer.count <= 8 * 1024 * 1024 else { return nil }
            try wait(for: fd, events: POLLIN, deadline: deadline)
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            start = buffer.endIndex
            buffer.append(contentsOf: bytes.prefix(count))
        }
        return nil
    }

    private func write(_ object: QuickReplyProtocol.Object, to fd: Int32, deadline: TimeInterval) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(10)
        while !data.isEmpty {
            try wait(for: fd, events: POLLOUT, deadline: deadline)
            let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { throw CocoaError(.fileWriteUnknown) }
            data.removeFirst(count)
        }
    }

    private func wait(for fd: Int32, events: Int32, deadline: TimeInterval) throws {
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        while now < deadline {
            let result = poll(&descriptor, 1, Int32(min(1000, max(1, (deadline - now) * 1000))))
            if result > 0 && descriptor.revents & Int16(events) != 0 { return }
            if result != 0 && !(result < 0 && errno == EINTR) { break }
        }
        throw CocoaError(.fileReadUnknown)
    }
}
