import Darwin
import Foundation

/// 只看用户主动启用的独立目录。目录变动时在串行后台队列扫描，不轮询聊天记录。
final class MuseReportMonitor: @unchecked Sendable {
    enum MonitorError: Error { case unavailable, occupied, tooManyFiles }
    enum Event: Sendable { case reports([MuseTaskReport]), unavailable }

    private let queue = DispatchQueue(label: "dev.xisland.muse-reports", qos: .utility)
    private let descriptor: Int32
    private let source: DispatchSourceFileSystemObject
    private let directory: URL
    private let receive: @MainActor @Sendable (Event) -> Void
    private var latest = [String: Int]()
    private var finished = Set<String>()
    private var pending: DispatchWorkItem?
    private static let marker = ".xisland-muse-v1"

    init(directory: URL, create: Bool, receive: @escaping @MainActor @Sendable (Event) -> Void) throws {
        let file = try Self.openDirectory(directory, create: create)
        self.directory = directory
        self.descriptor = file
        self.receive = receive
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file,
            eventMask: [.write, .rename, .delete, .revoke], queue: queue)
        source.setCancelHandler { close(file) }
        // 已在磁盘上的文件仅用于建立序号基线，重启、重新开启时不会重复触发提醒。
        do {
            for name in try names() {
                guard let key = MuseTaskReport.identity(name) else { continue }
                latest[key.task] = max(latest[key.task] ?? 0, key.sequence)
            }
        } catch {
            source.cancel()
            source.resume()
            throw error
        }
        source.setEventHandler { [weak self] in self?.directoryChanged() }
        source.resume()
        queue.async { [weak self] in self?.schedule(after: .milliseconds(150), retry: true) }
    }

    deinit { source.cancel() }

    func stop() { source.cancel() }

    private static func openDirectory(_ directory: URL, create: Bool) throws -> Int32 {
        guard directory.isFileURL, directory.lastPathComponent == MuseTaskReport.directoryName else {
            throw MonitorError.unavailable
        }
        let created = create && mkdir(directory.path, 0o700) == 0
        let fd = open(directory.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw MonitorError.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            throw MonitorError.occupied
        }
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let markerFD = openat(fd, marker, created ? flags | O_CREAT | O_EXCL : flags, 0o600)
        guard markerFD >= 0 else {
            close(fd)
            throw MonitorError.occupied
        }
        defer { close(markerFD) }
        guard fstat(markerFD, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_size == 0 else {
            close(fd)
            throw MonitorError.occupied
        }
        return fd
    }

    private func names() throws -> [String] {
        var path = stat(), original = stat()
        guard lstat(directory.path, &path) == 0, fstat(descriptor, &original) == 0,
              path.st_ino == original.st_ino, path.st_dev == original.st_dev,
              original.st_mode & 0o077 == 0 else { throw MonitorError.unavailable }
        var marker = stat()
        guard fstatat(descriptor, Self.marker, &marker, AT_SYMLINK_NOFOLLOW) == 0,
              marker.st_mode & S_IFMT == S_IFREG, marker.st_nlink == 1, marker.st_uid == getuid(),
              marker.st_size == 0 else { throw MonitorError.unavailable }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        guard names.count <= 4096 else { throw MonitorError.tooManyFiles }
        return names
    }

    private func read(_ name: String) -> MuseTaskReport? {
        let fd = openat(descriptor, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, info.st_size > 0, info.st_size <= MuseTaskReport.maxBytes else { return nil }
        var bytes = [UInt8](repeating: 0, count: MuseTaskReport.maxBytes + 1)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard count == info.st_size else { return nil }
        return MuseTaskReport.decode(name: name, data: Data(bytes.prefix(count)))
    }

    private func directoryChanged() {
        guard !source.isCancelled else { return }
        if !source.data.intersection([.delete, .rename, .revoke]).isEmpty {
            invalidate()
            return
        }
        schedule(after: .milliseconds(150), retry: true)
    }

    private func schedule(after delay: DispatchTimeInterval, retry: Bool) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan(retry: retry) }
        pending = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scan(retry: Bool) {
        guard !source.isCancelled else { return }
        guard let names = try? names() else { invalidate(); return }
        var reports = [String: MuseTaskReport]()
        var incomplete = false
        // 同一批次里先按序号处理，已结束状态不能被晚到的 running 覆盖。
        let candidates = names.compactMap { name -> (String, Int)? in
            guard let id = MuseTaskReport.identity(name), id.sequence > (latest[id.task] ?? 0),
                  !finished.contains(id.task) else { return nil }
            return (name, id.sequence)
        }.sorted { $0.1 < $1.1 }
        for (name, _) in candidates {
            guard let report = read(name) else { incomplete = true; continue }
            guard !finished.contains(report.task) else { continue }
            latest[report.task] = report.sequence
            reports[report.task] = report
            if report.state.terminal { finished.insert(report.task) }
        }
        // 某些写入先创建空文件，稍后才写完。只延迟重读一次，不常驻计时器。
        if retry && incomplete { schedule(after: .milliseconds(800), retry: false) }
        guard !reports.isEmpty else { return }
        let batch = reports.values.sorted { $0.task < $1.task }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.source.isCancelled else { return }
            self.receive(.reports(batch))
        }
    }

    private func invalidate() {
        pending?.cancel()
        source.cancel()
        DispatchQueue.main.async { [weak self] in self?.receive(.unavailable) }
    }
}
