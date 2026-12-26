import Foundation

@main @MainActor
struct WatchTests {
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let input = root.appendingPathComponent("input", isDirectory: true)
        let output = root.appendingPathComponent("out", isDirectory: true)
        for folder in [input, output] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }
        let test = Harness(input, output)
        defer { test.monitor.stop() }
        test.scan()
        let a = "Export Data-test.csv"
        let b = "SnoreLab Remedies and Factors-test.csv"
        let first = Data("\"SnoreLab Data Export\"\n1\n2\n3\n".utf8)
        let second = Data("\"SnoreLab Remedies and Factors\"\n1\n2\n3\n".utf8)
        let csv = input.appendingPathComponent(a)
        let target = output.appendingPathComponent(a)
        let temp = input.appendingPathComponent("temporary.part")
        try first.write(to: csv)
        try second.write(to: temp)
        try fm.moveItem(at: temp, to: input.appendingPathComponent(b))
        try await wait { test.count > 1 }
        let extra = Data("4\n".utf8)
        let handle = try FileHandle(forWritingTo: csv)
        try handle.seekToEnd()
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(150))
            try handle.write(contentsOf: extra)
            precondition(!fm.fileExists(atPath: target.path))
        }
        try handle.close()
        try await wait { fm.fileExists(atPath: target.path) }
        let copied = try Data(contentsOf: target)
        precondition(copied == first + extra + extra + extra + extra)
        let other = try Data(contentsOf: output.appendingPathComponent(b))
        precondition(other == second)
        let quiet = test.count
        try await Task.sleep(for: .seconds(1))
        precondition(test.count == quiet, "Unexpected idle scan")
        try first.write(to: csv, options: .atomic)
        try await wait { (try? fm.contentsOfDirectory(atPath: output.path).count) == 3 }
        let append = try FileHandle(forWritingTo: csv)
        try append.seekToEnd()
        try append.write(contentsOf: extra)
        try append.close()
        try await wait { (try? fm.contentsOfDirectory(atPath: output.path).count) == 4 }
        try fm.moveItem(at: input, to: root.appendingPathComponent("old"))
        try await wait { test.invalid }
        try fm.createDirectory(at: input, withIntermediateDirectories: false)
        test.scan()
        test.monitor.stop()
        let stopped = test.count
        try first.write(to: csv)
        try await Task.sleep(for: .milliseconds(500))
        precondition(test.count == stopped)
        print("Filesystem event tests passed")
    }

    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        fatalError("Missing filesystem event or import")
    }
}

@MainActor
final class Harness {
    var count = 0
    var invalid = false
    let importer: Importer
    lazy var monitor = DownloadsWatcher(delay: .milliseconds(40), changed: { [weak self] in self?.scan() },
                                       invalidated: { [weak self] in self?.invalid = true })
    init(_ input: URL, _ output: URL) {
        importer = Importer(source: input, destination: output, minimumAge: 0.4)
    }
    func scan() {
        count += 1
        do {
            try monitor.prepare(importer.source)
            let report = try importer.run()
            precondition(report.errors == 0)
            monitor.scheduleFollowUp(report.followUp)
        } catch { fatalError("Watch test failed: \(error)") }
    }
}
