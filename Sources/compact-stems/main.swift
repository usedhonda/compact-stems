import CompactStems
import Foundation

let usage = """
Usage: compact-stems [--model PATH] [--background] INPUT OUTPUT_DIRECTORY

Splits a 44.1 kHz stereo file into vocals, drums, bass and other (16-bit WAV).

  --model PATH   compiled model (default: $COMPACT_STEMS_MODEL, then model/CompactStems.mlmodelc)
  --background   drop to background priority once the first seconds are written
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var model = ProcessInfo.processInfo.environment["COMPACT_STEMS_MODEL"] ?? "model/CompactStems.mlmodelc"
var background = false
var places: [String] = []
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "-h", "--help":
        print(usage)
        exit(0)
    case "--model":
        guard !arguments.isEmpty else { fail(usage, code: 2) }
        model = arguments.removeFirst()
    case "--background": background = true
    default:
        guard !argument.hasPrefix("--") else { fail("Unknown option \(argument)\n\n\(usage)", code: 2) }
        places.append(argument)
    }
}
guard places.count == 2 else { fail(usage, code: 2) }
guard FileManager.default.fileExists(atPath: model) else {
    fail("No model at \(model). Run scripts/download-model.sh or pass --model.")
}

let source = URL(fileURLWithPath: places[0]), folder = URL(fileURLWithPath: places[1], isDirectory: true)
do {
    let clock = ContinuousClock(), start = clock.now
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let files = try StemSeparator(modelURL: URL(fileURLWithPath: model)).separateFile(
        source, into: folder, name: source.deletingPathExtension().lastPathComponent,
        onFirstWindow: { if background { ProcessPriority.background() } })
    for stem in StemSeparator.stems { print(files[stem]!.path) }
    let spent = (clock.now - start).components
    FileHandle.standardError.write(Data(String(format: "Done in %.2f s\n", Double(spent.seconds) + Double(spent.attoseconds) / 1e18).utf8))
} catch {
    fail("Error: \(error.localizedDescription)")
}
