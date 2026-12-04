#!/usr/bin/env swift
// Rebuilds every 60 fps clip in Art/Movies from the upstream 24 fps HEVC-alpha sources with interpolate-mov,
// adds return-to-idle tails where playback goes back to idle, and rewrites catalog.json frame counts plus each clip's
// crop: the encoded video covers only `cropX, cropY` (top-left, source pixels, y down) + the movie's own pixel size
// inside the full `sourceWidth x sourceHeight` source frame.
//
// Usage:
//   swiftc -O -o /tmp/interpolate-mov Scripts/interpolate-mov.swift
//   swift Scripts/rebuild-movies.swift <upstream-24fps-dir> <output-dir> /tmp/interpolate-mov [--jobs 4]
// Then review <output-dir> and copy the .mov files plus catalog.json into Art/Movies.
import Foundation

struct Entry: Codable {
    let id: String
    let name: String
    let group: String
    var frames: Int
    let width: Int
    let height: Int
    let top: Int
    let fps: Int?
    var cropX: Int?
    var cropY: Int?
    var sourceWidth: Int?
    var sourceHeight: Int?
}

let args = CommandLine.arguments
guard args.count >= 4 else {
    fputs("Usage: rebuild-movies <upstream-24fps-dir> <output-dir> <interpolate-mov binary> [--jobs N]\n", stderr)
    exit(2)
}
let sourceDir = URL(fileURLWithPath: args[1]), outputDir = URL(fileURLWithPath: args[2])
let tool = args[3]
let jobs = args.firstIndex(of: "--jobs").flatMap { args.count > $0 + 1 ? Int(args[$0 + 1]) : nil } ?? 4
let catalogURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../Art/Movies/catalog.json").standardized
var catalog = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: catalogURL))
guard let idle = catalog.first(where: { $0.id == "idle" }) else { fatalError("catalog has no idle clip") }
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

/// Clips that never hand back to idle's first frame: idle itself, the sleep chain, walking (it has its own stop
/// poses), the drag hold and the looping think pose.
let noTail: Set<String> = ["idle", "doze", "sleep", "wake", "walk", "lift", "think"]
/// After `turn` the app flips the pet, so its tail must land on the mirrored idle pose.
let mirroredTail: Set<String> = ["turn"]

func arguments(for entry: Entry) -> [String] {
    let src = sourceDir.appendingPathComponent(entry.name + ".mov").path
    let out = outputDir.appendingPathComponent(entry.name + ".mov").path
    // Full-frame output: union-cropping did not reduce decode cost measurably (hardware decode) but grew files ~60%.
    var list = [src, out, "--fps", "60", "--no-crop"]
    if !noTail.contains(entry.id) {
        list += ["--tail-target", sourceDir.appendingPathComponent(idle.name + ".mov").path,
                 "--tail-frames", "auto",
                 "--src-rect", "\(entry.width),\(entry.height),\(entry.top)",
                 "--tail-rect", "\(idle.width),\(idle.height),\(idle.top)"]
        if mirroredTail.contains(entry.id) { list.append("--tail-flip-x") }
    }
    return list
}

final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var lines: [String: String] = [:]
    private(set) var failures: [String] = []
    func record(_ name: String, line: String?) {
        lock.lock(); defer { lock.unlock() }
        if let line { lines[name] = line } else { failures.append(name) }
    }
}
let results = Results()
let queue = OperationQueue()
queue.maxConcurrentOperationCount = max(1, jobs)
for entry in catalog {
    queue.addOperation {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments(for: entry)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            let line = text.split(separator: "\n").last { $0.hasPrefix("RESULT|") }.map(String.init)
            results.record(entry.name, line: process.terminationStatus == 0 ? line : nil)
            print(process.terminationStatus == 0 ? (line ?? "?") : "FAILED \(entry.name)")
        } catch {
            results.record(entry.name, line: nil)
            print("FAILED \(entry.name): \(error)")
        }
    }
}
queue.waitUntilAllOperationsAreFinished()

guard results.failures.isEmpty else {
    fputs("Failed clips: \(results.failures.joined(separator: ", "))\n", stderr)
    exit(1)
}
// RESULT|name|sourceFrames|encodedFrames|srcBytes|outBytes|seconds|fb=..|st=..|tail=..|tailfb=..|src=W,H|crop=x,y,w,h
func tagged(_ fields: [Substring], _ tag: String) -> [Int]? {
    fields.first { $0.hasPrefix(tag + "=") }.map { $0.dropFirst(tag.count + 1).split(separator: ",").compactMap { Int($0) } }
}
for index in catalog.indices {
    guard let line = results.lines[catalog[index].name] else { continue }
    let fields = line.split(separator: "|")
    if fields.count > 3, let encoded = Int(fields[3]) { catalog[index].frames = encoded }
    guard let crop = tagged(fields, "crop"), crop.count == 4, let src = tagged(fields, "src"), src.count == 2 else {
        fputs("No crop/src in result for \(catalog[index].name): \(line)\n", stderr)
        exit(1)
    }
    catalog[index].cropX = crop[0]
    catalog[index].cropY = crop[1]
    catalog[index].sourceWidth = src[0]
    catalog[index].sourceHeight = src[1]
}
// Keep the one-entry-per-line layout of the shipped catalog.
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
let rows = try catalog.map { entry -> String in
    let fps = entry.fps ?? 60
    let pairs: [(String, String)] = [
        ("id", String(decoding: try encoder.encode(entry.id), as: UTF8.self)),
        ("name", String(decoding: try encoder.encode(entry.name), as: UTF8.self)),
        ("group", String(decoding: try encoder.encode(entry.group), as: UTF8.self)),
        ("frames", "\(entry.frames)"), ("width", "\(entry.width)"), ("height", "\(entry.height)"),
        ("top", "\(entry.top)"), ("fps", "\(fps)")
    ] + [("cropX", entry.cropX), ("cropY", entry.cropY), ("sourceWidth", entry.sourceWidth), ("sourceHeight", entry.sourceHeight)]
        .compactMap { key, value in value.map { (key, "\($0)") } }
    return "  {" + pairs.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}"
}
try ("[\n" + rows.joined(separator: ",\n") + "\n]\n").write(to: outputDir.appendingPathComponent("catalog.json"),
                                                         atomically: true, encoding: .utf8)
print("catalog.json written with \(catalog.count) entries")
