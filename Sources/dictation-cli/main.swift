import DictationCore
import Foundation

// dictation-cli: transcribe an audio file or the live microphone from the terminal.

let usage = """
usage: dictation-cli <file.wav|.aiff|.m4a> [--lang en|fr|ar|auto] [--models <dir>] [--stream] [--start-lang en|fr|ar]
       dictation-cli --mic [--seconds N] [--lang en|fr|ar|auto] [--device <uid>] [--models <dir>]
       dictation-cli --devices

  --lang        language of the speech (default: auto, detected from the audio)
  --models      directory of the model files (default: ./Resources/Models, else next to the executable)
  --stream      print the live transcript while the file is processed
  --start-lang  auto mode: the language to start in before detection (default: the last one used)
  --seconds     how long to record with --mic (default: 5)
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

var file: String?
var lang = "auto"
var modelsArg: String?
var stream = false
var mic = false
var seconds = 5.0
var listDevices = false
var deviceUID: String?
var startLang: String?

var args = Array(CommandLine.arguments.dropFirst())
func value(_ flag: String) -> String {
    guard !args.isEmpty else { fail("\(flag) needs a value\n\n\(usage)") }
    return args.removeFirst()
}
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--lang": lang = value(a)
    case "--models": modelsArg = value(a)
    case "--stream": stream = true
    case "--mic": mic = true
    case "--seconds": seconds = Double(value(a)) ?? 5
    case "--devices": listDevices = true
    case "--device": deviceUID = value(a)
    case "--start-lang": startLang = value(a)
    case "-h", "--help": print(usage); exit(0)
    default:
        if a.hasPrefix("--") { fail("unknown option \(a)\n\n\(usage)") }
        file = a
    }
}

if listDevices {
    for d in DictationEngine.inputDevices() {
        print("\(d.isDefault ? "*" : " ") \(d.name)  [\(d.id)]")
    }
    exit(0)
}

let selection: LanguageSelection
if lang == "auto" {
    selection = .auto
} else if let l = DictationLanguage(rawValue: lang.lowercased()) {
    selection = .fixed(l)
} else {
    fail("unknown language \(lang) (en, fr, ar or auto)")
}

func modelsDirectory() -> URL {
    let fm = FileManager.default
    if let modelsArg { return URL(fileURLWithPath: modelsArg, isDirectory: true) }
    let cwd = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/Models", isDirectory: true)
    if fm.fileExists(atPath: cwd.path) { return cwd }
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    for candidate in [exe.appendingPathComponent("Models"), exe.appendingPathComponent("Resources/Models"), exe] {
        if fm.fileExists(atPath: candidate.appendingPathComponent("silero_vad.onnx").path) { return candidate }
    }
    return cwd
}

func format(_ s: TimeInterval) -> String { String(format: "%.2f s", s) }

func show(_ u: TranscriptUpdate) {
    let lang = u.language?.rawValue ?? "??"
    let text = u.committed.isEmpty ? u.partial : (u.partial.isEmpty ? u.committed : u.committed + " | " + u.partial)
    print("[\(lang)] \(text.replacingOccurrences(of: "\n", with: "⏎"))")
}

let engine = DictationEngine(modelsDirectory: modelsDirectory())
if let startLang {
    guard let l = DictationLanguage(rawValue: startLang.lowercased()) else { fail("unknown language \(startLang)") }
    engine.initialAutoLanguage = l
}

guard mic || file != nil else { fail(usage) }

Task {
    do {
        if mic {
            var peak: Float = 0
            engine.onUpdate = show
            engine.onLevel = { peak = max(peak, $0) }
            engine.onFailure = { fail("recording failed: \($0.localizedDescription)") }
            let t0 = Date()
            try await engine.start(language: selection, inputDeviceUID: deviceUID)
            print("recording for \(format(seconds)) (started in \(format(Date().timeIntervalSince(t0))))…")
            try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            let r = await engine.stop()
            print("text:     \(r.text)")
            print("language: \(r.language?.rawValue ?? "none")")
            print("audio:    \(format(r.audioDuration))   finalize: \(format(r.finalizeDuration))   peak level: \(String(format: "%.2f", peak))")
        } else if let file {
            let samples = try AudioFileReader.loadSamples(from: URL(fileURLWithPath: file))
            let t0 = Date()
            if case .fixed(let l) = selection { try await engine.preload([l]) }
            let loaded = Date()
            let r = try await engine.transcribe(samples: samples, language: selection,
                                                autoCandidates: DictationLanguage.allCases,
                                                onUpdate: stream ? show : nil)
            let total = Date().timeIntervalSince(loaded)
            print("text:     \(r.text)")
            print("language: \(r.language?.rawValue ?? "none")")
            print("audio:    \(format(r.audioDuration))   recognition: \(format(total)) (finalize \(format(r.finalizeDuration)))   preload: \(format(loaded.timeIntervalSince(t0)))")
        }
        exit(0)
    } catch {
        fail("error: \(error.localizedDescription)")
    }
}
dispatchMain()
