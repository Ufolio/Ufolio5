import Foundation

/// Runs a system tool off the main thread and hands back its exit status and output.
enum ProcessRunner {
    struct Result {
        let status: Int32
        let output: String
        var succeeded: Bool { status == 0 }
    }

    /// A tool still running after `timeout` seconds is stopped (and fails), so a hung one can't leave
    /// "Downloading…" up for good with every later install refused.
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 120) async throws -> Result {
        // Waited for on a dispatch queue, not in a task: blocked inside one, it held one of the few threads every task
        // in Ufolio shares (hashing an update, reading Sync's files, loading extensions) for as long as the tool ran,
        // up to two minutes for codesign on a whole app.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: tool)
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { continuation.resume(throwing: error); return }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                    guard process.isRunning else { return }
                    process.terminate()
                    // One that ignores the polite stop is ended outright: otherwise it was never stopped at all.
                    let pid = process.processIdentifier
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
                        if process.isRunning { kill(pid, SIGKILL) }
                    }
                }
                // Read before waiting, so a chatty tool can't fill the pipe and stall.
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self)))
            }
        }
    }
}

/// Safety checks for folders Hush unpacks or copies in (extensions).
enum FolderSafety {
    /// Throws if the folder contains symbolic links (which could point an extension at your
    /// other files) or is unreasonably large.
    static func check(_ folder: URL, maxBytes: Int = 500_000_000, maxFiles: Int = 50_000) throws {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: []) else { return }
        var total = 0, count = 0
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { throw ExtensionError("This extension contains links to files outside itself, so Ufolio didn’t add it.") }
            total += values.fileSize ?? 0
            count += 1
            if total > maxBytes || count > maxFiles { throw ExtensionError("This extension is too large to add.") }
        }
    }
}
