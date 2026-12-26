import Foundation
import Darwin

/// Main-queue ownership keeps replacement, cancellation and pending scans serialized.
@MainActor
final class DownloadsWatcher {
    private var directory: DispatchSourceFileSystemObject?
    private var files: [String: DispatchSourceFileSystemObject] = [:]
    private var pending: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private let changed: @MainActor () -> Void
    private let invalidated: @MainActor () -> Void
    private let delay: Duration
    private var generation = 0

    init(delay: Duration = .milliseconds(500), changed: @escaping @MainActor () -> Void,
         invalidated: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.changed = changed
        self.invalidated = invalidated
    }

    func stop() {
        generation &+= 1
        pending?.cancel()
        retry?.cancel()
        directory?.cancel()
        directory = nil
        for file in files.values { file.cancel() }
        files.removeAll()
    }

    private func observe(_ url: URL, folder: Bool) throws -> DispatchSourceFileSystemObject {
        let fd = open(url.path, O_EVTONLY | O_NOFOLLOW | (folder ? O_DIRECTORY : 0))
        guard fd >= 0 else { throw ScanError(step: "Watch Downloads", code: Int(errno)) }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .main)
        let token = generation
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, self.generation == token else { return }
            if folder, let flags = self.directory?.data,
               !flags.intersection([.rename, .delete, .revoke]).isEmpty {
                self.stop()
                self.invalidated()
                return
            }
            self.pending?.cancel()
            self.pending = self.after(self.delay)
        }
        source.activate()
        return source
    }

    private func after(_ delay: Duration) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.changed()
        }
    }

    // Directory notifications do not reliably include writes to existing files.
    // Bind individual candidates before reading them, including after atomic replacement.
    func prepare(_ downloads: URL) throws {
        if directory == nil { directory = try observe(downloads, folder: true) }
        let names = try FileManager.default.contentsOfDirectory(atPath: downloads.path)
        var keep = Set<String>()
        for name in names where Importer.title(name) != nil {
            let url = downloads.appendingPathComponent(name, isDirectory: false)
            var current = stat()
            guard lstat(url.path, &current) == 0, current.st_mode & S_IFMT == S_IFREG else { continue }
            keep.insert(name)
            if let old = files[name] {
                var previous = stat()
                if fstat(old.handle, &previous) == 0, previous.st_ino == current.st_ino,
                   previous.st_dev == current.st_dev { continue }
                old.cancel()
                files.removeValue(forKey: name)
            }
            do { files[name] = try observe(url, folder: false) }
            catch let failure as ScanError where failure.code == ENOENT { continue }
        }
        for name in Array(files.keys) where !keep.contains(name) {
            files.removeValue(forKey: name)?.cancel()
        }
    }

    // One deadline for recently written files. No scheduled work when idle.
    func scheduleFollowUp(_ seconds: TimeInterval?) {
        retry?.cancel()
        retry = seconds.map { after(.seconds($0 + 0.1)) }
    }
}
