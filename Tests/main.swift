import Foundation

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let input = root.appendingPathComponent("in")
let output = root.appendingPathComponent("out")
for url in [input, output] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
defer { try? fm.removeItem(at: root) }

let a = "Export Data-test.csv"
let b = "SnoreLab Remedies and Factors-test.csv"
let sample = "\"SnoreLab Data Export\"\n\"date\"\n\"device\"\n\"synthetic\"\n"
func write(_ file: String, _ text: String) throws {
    try Data(text.utf8).write(to: input.appendingPathComponent(file))
}
func check(_ value: Bool, line: Int = #line) {
    if !value { fatalError("Failed at line \(line)") }
}
try write(a, sample)
try write(b, "\u{feff}\"SnoreLab Remedies and Factors\"\r\ndate\r\ndevice\r\ntest\r\n")
try write("Export Data-other.csv", "different header\na\nb\nc")
try write("Export Data-short.csv", "\"SnoreLab Data Export\"\n")
try write("unrelated.csv", sample)
try write("Export Data-test.csv.part", sample)
try fm.createSymbolicLink(at: input.appendingPathComponent("Export Data-link.csv"), withDestinationURL: input.appendingPathComponent(a))
var importer = Importer(source: input, destination: output)
check(try importer.run().copied == 0)
importer.minimumAge = 0
check(try importer.run().copied == 2)
check(try importer.run().unchanged == 2)
check(try Data(contentsOf: input.appendingPathComponent(a)) == Data(sample.utf8))
let original = output.appendingPathComponent(a)
check(try fm.attributesOfItem(atPath: original.path)[.posixPermissions] as? Int == 0o600)
try write(a, sample + "changed")
check(try importer.run().copied == 1)
check(try Data(contentsOf: original) == Data(sample.utf8))
check(try importer.run().unchanged == 2)
check(try fm.contentsOfDirectory(atPath: output.path).count == 3)
let link = "Export Data-blocked.csv"
try write(link, sample)
try fm.createSymbolicLink(at: output.appendingPathComponent(link), withDestinationURL: original)
check(try importer.run().errors == 1)
check(try Data(contentsOf: original) == Data(sample.utf8))
do {
    _ = try Importer(source: input, destination: input).run()
    fatalError("Accepted same folder")
} catch CocoaError.fileWriteInvalidFileName {}
print("Synthetic import tests passed")
