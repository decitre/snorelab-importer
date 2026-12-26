import Foundation
import CryptoKit
import Darwin

struct Report {
    var copied = 0
    var unchanged = 0
    var errors = 0
    var followUp: TimeInterval?
}

struct ScanError: Error {
    let step: String
    let code: Int
}

struct Importer {
    let source: URL
    let destination: URL
    var minimumAge: TimeInterval = 15

    static func title(_ name: String) -> String? {
        guard name.lowercased().hasSuffix(".csv") else { return nil }
        if name.hasPrefix("Export Data-") { return "SnoreLab Data Export" }
        if name.hasPrefix("SnoreLab Remedies and Factors-") { return "SnoreLab Remedies and Factors" }
        return nil
    }

    func run() throws -> Report {
        var destInfo = stat(), srcInfo = stat()
        guard lstat(destination.path, &destInfo) == 0 else {
            throw ScanError(step: "Check destination", code: Int(errno))
        }
        let downloads = source.resolvingSymlinksInPath()
        guard stat(downloads.path, &srcInfo) == 0 else {
            throw ScanError(step: "Check Downloads", code: Int(errno))
        }
        guard destInfo.st_mode & S_IFMT == S_IFDIR,
              destInfo.st_dev != srcInfo.st_dev || destInfo.st_ino != srcInfo.st_ino
        else { throw CocoaError(.fileWriteInvalidFileName) }
        var result = Report()
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: downloads.path) }
        catch { throw ScanError(step: "List Downloads", code: (error as NSError).code) }
        for name in names {
            guard let header = Self.title(name) else { continue }
            let file = downloads.appendingPathComponent(name, isDirectory: false)
            do {
                guard let data = try snapshot(file, report: &result), valid(data, header: header) else { continue }
                if try save(data, name: file.lastPathComponent) { result.copied += 1 }
                else { result.unchanged += 1 }
            } catch { result.errors += 1 }
        }
        return result
    }

    private func isLink(_ url: URL) throws -> Bool {
        try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
    }

    private func snapshot(_ url: URL, report: inout Report) throws -> Data? {
        if try isLink(url) { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size <= 32 * 1024 * 1024 else { return nil }
        let modified = Double(before.st_mtimespec.tv_sec) + Double(before.st_mtimespec.tv_nsec) / 1e9
        let age = Date().timeIntervalSince1970 - modified
        if age >= 0 && age < minimumAge {
            report.followUp = min(report.followUp ?? minimumAge, minimumAge - age)
            return nil
        }
        guard let data = try handle.read(upToCount: Int(before.st_size) + 1),
              fstat(fd, &after) == 0, data.count == before.st_size,
              after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else { return nil }
        return data
    }

    private func valid(_ data: Data, header: String) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        let rows = text.split(whereSeparator: { $0.isNewline }).prefix(4)
        return rows.count == 4 && rows[0].trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")) == "\"\(header)\""
    }

    private func save(_ data: Data, name: String) throws -> Bool {
        let fm = FileManager.default
        var target = destination.appendingPathComponent(name)
        if fm.fileExists(atPath: target.path) {
            if try same(target, data) { return false }
            let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
            target = destination.appendingPathComponent(String(name.dropLast(4)) + "-" + digest + ".csv")
            if fm.fileExists(atPath: target.path) {
                if try same(target, data) { return false }
                throw CocoaError(.fileWriteFileExists)
            }
        }
        let temp = destination.appendingPathComponent(".snorelab-" + UUID().uuidString)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { try? fm.removeItem(at: temp) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        return true
    }

    private func same(_ url: URL, _ data: Data) throws -> Bool {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        guard info.st_size == data.count else { return false }
        return try handle.read(upToCount: data.count) == data
    }
}
