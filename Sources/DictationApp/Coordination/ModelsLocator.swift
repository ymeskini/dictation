import Foundation

enum ModelsLocator {
    /// The bundled models, or for unbundled development runs `$DICTATION_MODELS`,
    /// then `./Resources/Models`. Falls back to the bundle path so a missing
    /// directory is reported by the engine with a path the user can act on.
    static func modelsDirectory() -> URL {
        let fileManager = FileManager.default
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("Models", isDirectory: true)
        let fromEnvironment = ProcessInfo.processInfo.environment["DICTATION_MODELS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let local = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("Resources/Models", isDirectory: true)

        let candidates = [bundled, fromEnvironment, local].compactMap { $0 }
        return candidates.first { isDirectory($0) } ?? bundled ?? local
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
