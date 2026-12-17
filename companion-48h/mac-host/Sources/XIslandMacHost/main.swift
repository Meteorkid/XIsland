import Foundation

// Entry point. Top-level code (no @main) so the executable target stays a
// plain SwiftPM command-line tool; package it into a .app bundle when a
// stable TCC identity is needed (see Packaging/ + README).

func printLine(_ line: String = "") {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func runPermissionsCommand() -> Int32 {
    var status = Permissions.status()
    printLine("XIslandMacHost permission status:")
    for line in Permissions.guidanceLines(status) { printLine(line) }
    if !status.screenRecording {
        printLine("Requesting Screen Recording (system prompt may appear)…")
        Permissions.requestScreenRecording()
        Permissions.openSettings(.screenRecording)
    }
    if !status.accessibility {
        printLine("Requesting Accessibility (system prompt may appear)…")
        Permissions.requestAccessibility()
        Permissions.openSettings(.accessibility)
    }
    status = Permissions.status()
    printLine("After granting Screen Recording, relaunch the host — macOS applies it per process.")
    return (status.screenRecording && status.accessibility) ? 0 : 2
}

func runWindowsCommand() -> Int32 {
    let semaphore = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0
    Task {
        do {
            let windows = try await WindowCatalog.listWindows()
            let objects = windows.map { window -> [String: Any] in
                var object: [String: Any] = [
                    "id": Int(window.id), "title": window.title,
                    "appName": window.appName, "pid": Int(window.pid),
                    "width": window.width, "height": window.height,
                ]
                if let bundleID = window.bundleID { object["bundleID"] = bundleID }
                return object
            }
            if let data = JSONWire.encodeObject(["windows": objects]),
               let text = String(data: data, encoding: .utf8) {
                printLine(text)
            }
        } catch {
            FileHandle.standardError.write(Data("windows failed: \(error)\n".utf8))
            exitCode = 2
        }
        semaphore.signal()
    }
    semaphore.wait()
    return exitCode
}

func runServer(config: HostConfig) -> Int32 {
    let status = Permissions.status()
    printLine("XIslandMacHost — companion Mac host")
    for line in Permissions.guidanceLines(status) { printLine(line) }
    if !status.screenRecording {
        // Prompt once at startup so first-run setup is one click, but keep
        // serving: /health and the PWA can explain what is missing.
        Permissions.requestScreenRecording()
    }
    if !status.accessibility {
        Permissions.requestAccessibility(prompt: false)
    }

    let core = HostCore(config: config)
    let server = HTTPServer(core: core)
    do {
        try server.start()
    } catch {
        FileHandle.standardError.write(Data("failed to start server: \(error)\n".utf8))
        return 1
    }

    let hostForURL = config.isLoopback ? "127.0.0.1" : "<this-Mac-LAN-IP>"
    var url = "http://\(hostForURL):\(config.port)/"
    if let token = config.token {
        url += "?token=\(token)"
        printLine("Pairing token: \(token)")
    }
    printLine("Smoke test page: \(url)")
    if !config.isLoopback {
        printLine("LAN mode: plain HTTP, token-gated. Do NOT port-forward to the internet.")
    }
    printLine("Press Ctrl+C to stop.")

    // Keep the process alive; NWListener/SCStream callbacks run on their
    // own queues, AppKit pasteboard work hops to its injector queue.
    RunLoop.main.run()
    return 0
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch HostConfig.parse(arguments) {
case .help:
    printLine(HostConfig.usage)
    exit(0)
case .error(let message):
    FileHandle.standardError.write(Data("error: \(message)\n\n\(HostConfig.usage)\n".utf8))
    exit(64)
case .permissions:
    exit(runPermissionsCommand())
case .windows:
    exit(runWindowsCommand())
case .run(let config):
    exit(runServer(config: config))
}
