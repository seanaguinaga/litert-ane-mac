import Foundation

enum RuntimeBootstrapper {
    static let uvReleaseURL = URL(string: "https://github.com/astral-sh/uv/releases/latest/download/uv-aarch64-apple-darwin.tar.gz")!
    static let targetPythonVersion = "3.13"

    static func bundledUVURL() -> URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("bin/uv"),
              FileManager.default.isExecutableFile(atPath: url.path) else {
            return nil
        }
        return url
    }

    static func managedUVURL(envRoot: URL) -> URL {
        envRoot.appendingPathComponent("bin/uv")
    }

    static func resolveExistingUV(envRoot: URL) -> (url: URL, source: String)? {
        if let bundled = bundledUVURL() {
            return (bundled, "Bundled in app")
        }
        let managed = managedUVURL(envRoot: envRoot)
        if FileManager.default.isExecutableFile(atPath: managed.path) {
            return (managed, "App-managed (\(managed.path))")
        }
        return nil
    }

    static func uvEnvironment(envRoot: URL) -> [String: String] {
        [
            "UV_PYTHON_INSTALL_DIR": envRoot.appendingPathComponent("python").path,
            "UV_CACHE_DIR": envRoot.appendingPathComponent("cache/uv").path,
            "UV_NO_PROGRESS": "1"
        ]
    }

    /// Returns a ready-to-use `uv` binary, downloading the official standalone arm64 release if not bundled/present.
    static func ensureUV(
        envRoot: URL,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        if let existing = resolveExistingUV(envRoot: envRoot) {
            onLog("Using \(existing.source) runtime manager: \(existing.url.path)\n")
            return existing.url
        }

        let fm = FileManager.default
        let binDir = envRoot.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        onLog("Downloading standalone uv runtime manager for Apple Silicon...\n")
        let (tempArchive, response) = try await URLSession.shared.download(from: uvReleaseURL)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "RuntimeBootstrapper",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Failed to download uv (HTTP \(http.statusCode))."]
            )
        }

        let extractDir = fm.temporaryDirectory.appendingPathComponent("litert-uv-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: extractDir) }

        let tarRes = try await ProcessRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-xzf", tempArchive.path, "-C", extractDir.path]
        )
        guard tarRes.succeeded else {
            throw ProcessRunnerError.nonZeroExit(tarRes.exitCode, tarRes.stderr + tarRes.stdout)
        }

        // Archive contains uv-aarch64-apple-darwin/uv
        let extractedUV = extractDir.appendingPathComponent("uv-aarch64-apple-darwin/uv")
        guard fm.fileExists(atPath: extractedUV.path) else {
            throw NSError(
                domain: "RuntimeBootstrapper",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Downloaded uv archive did not contain expected binary."]
            )
        }

        let dest = managedUVURL(envRoot: envRoot)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.moveItem(at: extractedUV, to: dest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)

        onLog("Installed standalone uv to \(dest.path)\n")
        return dest
    }
}
