import Foundation
import Observation
import AppKit

@MainActor
@Observable
final class ANEEnvironmentManager {
    // Directories matching the Google AI Edge LiteRT-LM ANE guide
    let envRootURL: URL
    let venvURL: URL
    let modelsDirURL: URL
    let embeddingConfigURL: URL

    var status = EnvironmentStatus()
    var isRefreshing = false
    var isRunningSetup = false
    var currentSetupStage: String = ""
    var setupLogs: String = ""
    var setupError: String? = nil

    // Model state
    var downloadedModelSizes: [String: Int64] = [:]
    var activeDownloads: [String: DownloadProgress] = [:]
    private var downloadHandles: [String: ActiveDownloadHandle] = [:]

    // Playground state (backed by persistent warm ANE worker)
    enum WorkerState: Equatable {
        case unloaded
        case loading(String)
        case ready(modelName: String, loadSeconds: Double)
        case error(String)
    }

    var selectedModelID: String = ModelSpec.all[0].id
    var use32KContext: Bool = false
    var messages: [ChatMessage] = []
    var isGenerating: Bool = false
    var workerState: WorkerState = .unloaded
    private let worker = PersistentANEWorker()
    private var activeReplyID: UUID?
    private var readyContinuation: CheckedContinuation<Bool, Never>?

    // Background text-job loop state
    var isBgLoopRunning: Bool = false
    var isBgLoopLoading: Bool = false
    var bgLoopStatus: String = "Stopped"
    var bgLoopInterval: Double = 1.0
    var bgLoopLoadSeconds: Double? = nil
    var bgJobResults: [BackgroundJobResult] = []
    var bgLoopError: String? = nil
    private let bgWorker = BackgroundJobWorker()

    static let defaultBgPrompts: [String] = [
        "Classify this support ticket as billing, bug, or feature (one word): 'My invoice charged twice this month.'",
        "Extract JSON with keys {action, due} from: 'Remind me to renew my passport next Friday.'",
        "Summarize in <= 12 words: 'Apple Silicon unified memory lets CPU, GPU, and Neural Engine share tensors.'",
        "Rewrite in one concise sentence: 'Due to the fact that the server was down, we could not finish the deploy.'",
        "Generate 3 comma-separated tags for: 'Sourdough focaccia with rosemary, sea salt, and olive oil.'"
    ]

    // Embeddings server state
    var isServerRunning: Bool = false
    var serverLogs: String = ""
    var serverPort: Int = 9379
    private var serverProcess: Process?
    var similarityResult: (dim: Int, cosine: Double, duration: Double)? = nil
    var similarityError: String? = nil
    var isTestingEmbeddings: Bool = false

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.envRootURL = home.appendingPathComponent("litert-lm-ane", isDirectory: true)
        self.venvURL = envRootURL.appendingPathComponent("venv", isDirectory: true)
        self.modelsDirURL = home.appendingPathComponent("models", isDirectory: true)
        self.embeddingConfigURL = envRootURL.appendingPathComponent("embedding_config.json")
    }

    var venvPythonPath: String {
        venvURL.appendingPathComponent("bin/python").path
    }

    var venvLitertPath: String {
        venvURL.appendingPathComponent("bin/litert-lm").path
    }

    func modelURL(for spec: ModelSpec) -> URL {
        modelsDirURL.appendingPathComponent(spec.filename)
    }

    func isDownloaded(_ spec: ModelSpec) -> Bool {
        downloadedModelSizes[spec.id] != nil
    }

    var downloadedLLMModels: [ModelSpec] {
        ModelSpec.all.filter { $0.kind == .llm && isDownloaded($0) }
    }

    var embeddingModelSpec: ModelSpec {
        ModelSpec.all.first { $0.kind == .embedding }!
    }

    // MARK: - Logging

    func appendLog(_ text: String) {
        setupLogs.append(text)
        if setupLogs.count > 40_000 {
            setupLogs = String(setupLogs.suffix(30_000))
        }
    }

    func clearLogs() {
        setupLogs = ""
        setupError = nil
    }

    // MARK: - Environment Inspection

    func refreshStatus() async {
        isRefreshing = true
        defer { isRefreshing = false }

        var next = EnvironmentStatus()

        // 1. Architecture
        if let res = try? await ProcessRunner.run(executable: "/usr/bin/uname", arguments: ["-m"]) {
            let arch = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            next.architecture = arch
            next.isAppleSilicon = (arch == "arm64")
        }

        // 2. macOS version
        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        next.macOSMajorVersion = osVer.majorVersion
        next.macOSVersionString = "\(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)"
        next.meetsMacOSRequirement = osVer.majorVersion >= 27

        // 3. Bundled or managed uv runtime manager
        if let uv = RuntimeBootstrapper.resolveExistingUV(envRoot: envRootURL) {
            next.uvPath = uv.url.path
            next.uvSource = uv.source
        }

        // 4. Venv + Python version + CLI + Core AI dispatch lib
        let fm = FileManager.default
        next.venvExists = fm.isExecutableFile(atPath: venvPythonPath)
        if fm.isExecutableFile(atPath: venvLitertPath) {
            next.litertCLIPath = venvLitertPath
        }

        if next.venvExists {
            if let pyInfo = try? await ProcessRunner.run(
                executable: venvPythonPath,
                arguments: ["-c", "import sys, os; print(f'{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}|{os.path.realpath(sys.executable)}')"]
            ), pyInfo.succeeded {
                let parts = pyInfo.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    next.pythonVersion = parts[0]
                    next.pythonPath = parts[1]
                    next.isManagedPython = parts[1].hasPrefix(envRootURL.path)
                }
            }

            let check = try? await ProcessRunner.run(
                executable: venvPythonPath,
                arguments: ["-c", "import ai_edge_litert_sdk_apple_coreai as sdk; print(sdk.get_dispatch_lib_dir())"]
            )
            if let check, check.succeeded {
                let dir = check.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if !dir.isEmpty {
                    next.dispatchLibDir = dir
                }
            }
        } else if let uvPath = next.uvPath {
            // Check if managed standalone Python is already downloaded in ~/litert-lm-ane/python
            if let findPy = try? await ProcessRunner.run(
                executable: uvPath,
                arguments: ["python", "find", "--python-preference", "only-managed", RuntimeBootstrapper.targetPythonVersion],
                extraEnvironment: RuntimeBootstrapper.uvEnvironment(envRoot: envRootURL)
            ), findPy.succeeded {
                let foundPath = findPy.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if !foundPath.isEmpty {
                    next.pythonPath = foundPath
                    next.pythonVersion = RuntimeBootstrapper.targetPythonVersion
                    next.isManagedPython = true
                }
            }
        }

        self.status = next
        refreshDownloadedModels()

        // Keep selectedModelID valid
        if !downloadedLLMModels.contains(where: { $0.id == selectedModelID }),
           let first = downloadedLLMModels.first {
            selectedModelID = first.id
        }
    }

    func refreshDownloadedModels() {
        let fm = FileManager.default
        var sizes: [String: Int64] = [:]
        for spec in ModelSpec.all {
            let path = modelURL(for: spec).path
            if fm.fileExists(atPath: path),
               let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? Int64,
               size > 1_000_000 {
                sizes[spec.id] = size
            }
        }
        downloadedModelSizes = sizes
    }

    // MARK: - Automated Zero-Dependency Setup Pipeline

    func runFullSetup(downloadDefaultModel: Bool = true, forceRebuildVenv: Bool = false) async {
        guard !isRunningSetup else { return }
        isRunningSetup = true
        setupError = nil
        appendLog("=== Starting Self-Contained LiteRT-LM ANE Setup ===\n")

        defer {
            isRunningSetup = false
            currentSetupStage = ""
        }

        do {
            currentSetupStage = "Checking system requirements..."
            await refreshStatus()

            guard status.isAppleSilicon else {
                throw NSError(domain: "LiteRTANE", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Apple Silicon (arm64) Mac is required for Apple Neural Engine execution."
                ])
            }
            guard status.meetsMacOSRequirement else {
                throw NSError(domain: "LiteRTANE", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "macOS 27 or later is required (detected macOS \(status.macOSVersionString))."
                ])
            }

            try FileManager.default.createDirectory(at: envRootURL, withIntermediateDirectories: true)
            let uvEnv = RuntimeBootstrapper.uvEnvironment(envRoot: envRootURL)

            // Step 1: Ensure standalone uv binary (bundled in .app or auto-downloaded)
            currentSetupStage = "Preparing standalone runtime manager..."
            appendLog("\n[1/5] Preparing standalone runtime manager (uv)...\n")
            let uvURL = try await RuntimeBootstrapper.ensureUV(envRoot: envRootURL) { msg in
                Task { @MainActor in self.appendLog(msg) }
            }

            // Step 2: Install standalone relocatable CPython 3.13 (no Homebrew / system Python needed)
            currentSetupStage = "Installing standalone Python \(RuntimeBootstrapper.targetPythonVersion)..."
            appendLog("\n[2/5] Installing standalone Python \(RuntimeBootstrapper.targetPythonVersion) into \(envRootURL.path)/python...\n")
            let pyInstall = try await ProcessRunner.run(
                executable: uvURL.path,
                arguments: ["python", "install", RuntimeBootstrapper.targetPythonVersion],
                extraEnvironment: uvEnv,
                onOutput: { chunk in
                    Task { @MainActor in self.appendLog(chunk) }
                }
            )
            guard pyInstall.succeeded else {
                throw ProcessRunnerError.nonZeroExit(pyInstall.exitCode, pyInstall.stderr + pyInstall.stdout)
            }

            // Step 3: Create isolated virtual environment backed by our managed Python
            if forceRebuildVenv && FileManager.default.fileExists(atPath: venvURL.path) {
                appendLog("\nRemoving existing virtual environment for clean rebuild...\n")
                try FileManager.default.removeItem(at: venvURL)
            }

            if forceRebuildVenv || !FileManager.default.isExecutableFile(atPath: venvPythonPath) {
                currentSetupStage = "Creating isolated virtual environment..."
                appendLog("\n[3/5] Creating virtual environment at \(venvURL.path)...\n")
                let venvRes = try await ProcessRunner.run(
                    executable: uvURL.path,
                    arguments: [
                        "venv",
                        "--python", RuntimeBootstrapper.targetPythonVersion,
                        "--python-preference", "only-managed",
                        "--clear",
                        venvURL.path
                    ],
                    extraEnvironment: uvEnv,
                    onOutput: { chunk in
                        Task { @MainActor in self.appendLog(chunk) }
                    }
                )
                guard venvRes.succeeded else {
                    throw ProcessRunnerError.nonZeroExit(venvRes.exitCode, venvRes.stderr + venvRes.stdout)
                }
            } else {
                appendLog("\n[3/5] Virtual environment already exists at \(venvURL.path).\n")
            }

            // Step 4: Install/upgrade LiteRT-LM nightly & Apple Core AI SDK via uv pip
            try await installPackagesInternal(uvURL: uvURL)

            // Step 5: Verify Core AI dispatch library
            currentSetupStage = "Verifying Apple Core AI dispatch library..."
            appendLog("\n[5/5] Verifying Apple Core AI dispatch library...\n")
            let verify = try await ProcessRunner.run(
                executable: venvPythonPath,
                arguments: ["-c", "import ai_edge_litert_sdk_apple_coreai as sdk; print(sdk.get_dispatch_lib_dir())"],
                onOutput: { chunk in
                    Task { @MainActor in self.appendLog(chunk) }
                }
            )
            guard verify.succeeded else {
                throw ProcessRunnerError.nonZeroExit(verify.exitCode, verify.stderr + verify.stdout)
            }

            await refreshStatus()
            appendLog("\n✅ Self-contained ANE environment ready! Dispatch library: \(status.dispatchLibDir ?? "verified")\n")

            // Optional: Download default 4K Gemma 4 E2B model if not present
            let defaultModel = ModelSpec.all[0]
            if downloadDefaultModel && !isDownloaded(defaultModel) {
                currentSetupStage = "Downloading \(defaultModel.name)..."
                appendLog("\nDownloading \(defaultModel.name) to \(modelURL(for: defaultModel).path)...\n")
                await downloadModel(defaultModel)
            }
        } catch {
            setupError = error.localizedDescription
            appendLog("\n❌ Setup failed: \(error.localizedDescription)\n")
        }
    }

    func upgradePackages() async {
        guard !isRunningSetup else { return }
        isRunningSetup = true
        setupError = nil
        defer {
            isRunningSetup = false
            currentSetupStage = ""
        }
        do {
            let uvURL = try await RuntimeBootstrapper.ensureUV(envRoot: envRootURL) { msg in
                Task { @MainActor in self.appendLog(msg) }
            }
            try await installPackagesInternal(uvURL: uvURL)
            await refreshStatus()
            appendLog("\n✅ Nightly packages upgraded.\n")
        } catch {
            setupError = error.localizedDescription
            appendLog("\n❌ Upgrade failed: \(error.localizedDescription)\n")
        }
    }

    private func installPackagesInternal(uvURL: URL) async throws {
        currentSetupStage = "Installing litert-lm-nightly & ai-edge-litert-sdk-apple-coreai-nightly..."
        appendLog("\n[4/5] Installing litert-lm-nightly and ai-edge-litert-sdk-apple-coreai-nightly...\n")
        let pkgInstall = try await ProcessRunner.run(
            executable: uvURL.path,
            arguments: [
                "pip", "install",
                "--python", venvPythonPath,
                "--prerelease=allow",
                "--upgrade",
                "litert-lm-nightly",
                "ai-edge-litert-sdk-apple-coreai-nightly"
            ],
            extraEnvironment: RuntimeBootstrapper.uvEnvironment(envRoot: envRootURL),
            onOutput: { chunk in
                Task { @MainActor in self.appendLog(chunk) }
            }
        )
        guard pkgInstall.succeeded else {
            throw ProcessRunnerError.nonZeroExit(pkgInstall.exitCode, pkgInstall.stderr + pkgInstall.stdout)
        }
    }

    // MARK: - Model Downloads

    func downloadModel(_ spec: ModelSpec) async {
        guard activeDownloads[spec.id] == nil else { return }
        let dest = modelURL(for: spec)
        activeDownloads[spec.id] = DownloadProgress(bytesWritten: 0, totalBytes: spec.expectedSizeBytes, bytesPerSecond: 0)

        do {
            _ = try await ModelDownloader.download(
                from: spec.downloadURL,
                to: dest,
                onHandle: { handle in
                    Task { @MainActor in
                        self.downloadHandles[spec.id] = handle
                    }
                },
                onProgress: { progress in
                    Task { @MainActor in
                        self.activeDownloads[spec.id] = progress
                    }
                }
            )
            activeDownloads.removeValue(forKey: spec.id)
            downloadHandles.removeValue(forKey: spec.id)
            refreshDownloadedModels()
            appendLog("✅ Downloaded \(spec.filename)\n")
        } catch {
            activeDownloads.removeValue(forKey: spec.id)
            downloadHandles.removeValue(forKey: spec.id)
            let nsErr = error as NSError
            if nsErr.code != NSURLErrorCancelled {
                setupError = "Download failed for \(spec.name): \(error.localizedDescription)"
                appendLog("❌ Download failed for \(spec.name): \(error.localizedDescription)\n")
            }
        }
    }

    func cancelDownload(_ spec: ModelSpec) {
        downloadHandles[spec.id]?.cancel()
        downloadHandles.removeValue(forKey: spec.id)
        activeDownloads.removeValue(forKey: spec.id)
    }

    func deleteModel(_ spec: ModelSpec) {
        let dest = modelURL(for: spec)
        try? FileManager.default.removeItem(at: dest)
        refreshDownloadedModels()
    }

    func revealModelInFinder(_ spec: ModelSpec) {
        let dest = modelURL(for: spec)
        if FileManager.default.fileExists(atPath: dest.path) {
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } else {
            NSWorkspace.shared.open(modelsDirURL)
        }
    }

    // MARK: - Playground Inference (Persistent Warm ANE Engine)

    func shutdownAll() {
        stopEmbeddingsServer()
        stopBackgroundLoop()
        unloadWorker()
    }

    // MARK: - Background Text-Job Loop (Text-Only ANE)

    var bgAvgLatencyMs: Int {
        guard !bgJobResults.isEmpty else { return 0 }
        let total = bgJobResults.reduce(0) { $0 + $1.durationMs }
        return total / bgJobResults.count
    }

    var bgLatestCPU: Double {
        bgJobResults.first?.cpuPercent ?? 0
    }

    var bgLatestRSS: Double {
        bgJobResults.first?.rssMB ?? 0
    }

    func startBackgroundLoop() {
        guard !isBgLoopRunning && !isBgLoopLoading else { return }
        guard let spec = ModelSpec.all.first(where: { $0.id == selectedModelID }), isDownloaded(spec) else {
            bgLoopError = "Download a Gemma 4 E2B model in the Models tab first."
            return
        }
        guard status.isReadyForInference else {
            bgLoopError = "Complete Setup first."
            return
        }

        bgLoopError = nil
        isBgLoopLoading = true
        bgLoopStatus = "Loading \(spec.name) onto ANE (text-only)..."

        do {
            try bgWorker.start(
                pythonPath: venvPythonPath,
                modelPath: modelURL(for: spec).path,
                intervalSeconds: bgLoopInterval,
                prompts: Self.defaultBgPrompts
            ) { [weak self] event in
                Task { @MainActor in
                    self?.handleBgWorkerEvent(event)
                }
            }
        } catch {
            isBgLoopLoading = false
            isBgLoopRunning = false
            bgLoopError = error.localizedDescription
            bgLoopStatus = "Failed"
        }
    }

    func stopBackgroundLoop() {
        bgWorker.stop()
        isBgLoopRunning = false
        isBgLoopLoading = false
        bgLoopStatus = "Stopped"
    }

    func enqueueBackgroundJob(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isBgLoopRunning else { return }
        bgWorker.enqueue(prompt: trimmed)
    }

    func updateBackgroundInterval(_ seconds: Double) {
        bgLoopInterval = seconds
        if isBgLoopRunning {
            bgWorker.setInterval(seconds)
        }
    }

    private func handleBgWorkerEvent(_ event: BackgroundWorkerEvent) {
        switch event {
        case .loading(let msg):
            isBgLoopLoading = true
            bgLoopStatus = msg

        case .ready(let loadSeconds, let rssMB):
            isBgLoopLoading = false
            isBgLoopRunning = true
            bgLoopLoadSeconds = loadSeconds
            bgLoopStatus = String(format: "Running on ANE (loaded in %.2fs · %.0f MB)", loadSeconds, rssMB)

        case .jobResult(let result):
            bgJobResults.insert(result, at: 0)
            if bgJobResults.count > 100 {
                bgJobResults.removeLast(bgJobResults.count - 100)
            }

        case .error(let msg):
            bgLoopError = msg

        case .stopped:
            isBgLoopLoading = false
            isBgLoopRunning = false
            bgLoopStatus = "Stopped"
        }
    }

    func unloadWorker() {
        worker.stop()
        workerState = .unloaded
        isGenerating = false
        activeReplyID = nil
        if let cont = readyContinuation {
            readyContinuation = nil
            cont.resume(returning: false)
        }
    }

    func clearChat() {
        messages.removeAll()
        if worker.isRunning {
            worker.resetConversation()
        }
    }

    func preloadSelectedModel() async {
        _ = await ensureWorkerReady()
    }

    @discardableResult
    private func ensureWorkerReady() async -> Bool {
        guard let spec = ModelSpec.all.first(where: { $0.id == selectedModelID }), isDownloaded(spec) else {
            workerState = .error("Download a Gemma 4 E2B model in the Models tab first.")
            return false
        }
        guard status.isReadyForInference else {
            workerState = .error("Complete Setup first.")
            return false
        }

        let targetPath = modelURL(for: spec).path
        let targetMaxTokens: Int? = (spec.supports32K && use32KContext) ? 32768 : nil

        if worker.isRunning,
           worker.loadedModelPath == targetPath,
           worker.loadedMaxTokens == targetMaxTokens,
           case .ready = workerState {
            return true
        }

        // Start a fresh warm worker for this model/context
        unloadWorker()
        workerState = .loading("Loading \(spec.name) onto ANE (one-time ~25s)...")

        let modelName = spec.name
        return await withCheckedContinuation { continuation in
            self.readyContinuation = continuation
            do {
                try worker.start(
                    pythonPath: venvPythonPath,
                    modelPath: targetPath,
                    maxTokens: targetMaxTokens
                ) { [weak self] event in
                    Task { @MainActor in
                        self?.handleWorkerEvent(event, modelName: modelName)
                    }
                }
            } catch {
                self.workerState = .error(error.localizedDescription)
                if let cont = self.readyContinuation {
                    self.readyContinuation = nil
                    cont.resume(returning: false)
                }
            }
        }
    }

    private func handleWorkerEvent(_ event: WorkerEvent, modelName: String) {
        switch event {
        case .loading(let msg):
            workerState = .loading(msg)

        case .ready(let loadSeconds):
            workerState = .ready(modelName: modelName, loadSeconds: loadSeconds)
            if let cont = readyContinuation {
                readyContinuation = nil
                cont.resume(returning: true)
            }

        case .chunk(let text):
            if let replyID = activeReplyID,
               let idx = messages.firstIndex(where: { $0.id == replyID }) {
                messages[idx].text.append(text)
            }

        case .done(let durationSeconds):
            if let replyID = activeReplyID,
               let idx = messages.firstIndex(where: { $0.id == replyID }) {
                messages[idx].durationSeconds = durationSeconds
            }
            activeReplyID = nil
            isGenerating = false

        case .resetOK:
            break

        case .error(let msg):
            if let cont = readyContinuation {
                readyContinuation = nil
                workerState = .error(msg)
                cont.resume(returning: false)
            } else if let replyID = activeReplyID,
                      let idx = messages.firstIndex(where: { $0.id == replyID }) {
                messages[idx].text = "Error: \(msg)"
                activeReplyID = nil
                isGenerating = false
            } else {
                workerState = .error(msg)
            }

        case .terminated:
            if let cont = readyContinuation {
                readyContinuation = nil
                workerState = .error("Worker terminated unexpectedly while loading model.")
                cont.resume(returning: false)
            } else if case .ready = workerState {
                workerState = .unloaded
            }
            isGenerating = false
            activeReplyID = nil
        }
    }

    func sendPrompt(_ prompt: String, attachments: [ChatAttachment]) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating else { return }

        let ready = await ensureWorkerReady()
        guard ready else {
            messages.append(ChatMessage(
                role: .system,
                text: "Model could not be loaded onto ANE. Check Setup or Models tab.",
                attachments: [],
                timestamp: Date()
            ))
            return
        }

        messages.append(ChatMessage(role: .user, text: trimmed, attachments: attachments, timestamp: Date()))
        let replyMessage = ChatMessage(role: .assistant, text: "", attachments: [], timestamp: Date())
        messages.append(replyMessage)
        activeReplyID = replyMessage.id
        isGenerating = true

        worker.sendPrompt(trimmed, attachments: attachments)
    }

    // MARK: - Embeddings Server

    func startEmbeddingsServer() {
        guard !isServerRunning else { return }
        guard status.isReadyForInference else {
            serverLogs.append("Environment is not ready. Complete Setup first.\n")
            return
        }

        do {
            try FileManager.default.createDirectory(at: envRootURL, withIntermediateDirectories: true)
            let configJSON = #"{"default": {"backend": "npu"}}"#
            try configJSON.write(to: embeddingConfigURL, atomically: true, encoding: .utf8)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: venvLitertPath)
            process.arguments = ["serve", "--config=\(embeddingConfigURL.path)"]
            process.environment = ProcessRunner.enrichedEnvironment

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    self.serverLogs.append(chunk)
                }
            }

            process.terminationHandler = { _ in
                pipe.fileHandleForReading.readabilityHandler = nil
                Task { @MainActor in
                    self.isServerRunning = false
                    self.serverProcess = nil
                    self.serverLogs.append("\n[Server stopped]\n")
                }
            }

            try process.run()
            self.serverProcess = process
            self.isServerRunning = true
            self.serverLogs.append("Started litert-lm serve on http://127.0.0.1:\(serverPort) with ANE backend.\n")
        } catch {
            self.serverLogs.append("Failed to start server: \(error.localizedDescription)\n")
        }
    }

    func stopEmbeddingsServer() {
        serverProcess?.terminate()
        serverProcess = nil
        isServerRunning = false
    }

    func compareEmbeddings(textA: String, textB: String) async {
        guard isServerRunning else {
            similarityError = "Start the embeddings server first."
            return
        }
        let spec = embeddingModelSpec
        guard isDownloaded(spec) else {
            similarityError = "Download EmbeddingGemma 2 in the Models tab first."
            return
        }

        isTestingEmbeddings = true
        similarityError = nil
        similarityResult = nil
        defer { isTestingEmbeddings = false }

        do {
            let start = Date()
            let vA = try await fetchEmbedding(for: textA, modelPath: modelURL(for: spec).path)
            let vB = try await fetchEmbedding(for: textB, modelPath: modelURL(for: spec).path)
            let elapsed = Date().timeIntervalSince(start)
            guard vA.count == vB.count, !vA.isEmpty else {
                throw NSError(domain: "Embeddings", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unexpected embedding vector size."])
            }
            let dot = zip(vA, vB).reduce(0.0) { $0 + $1.0 * $1.1 }
            let normA = sqrt(vA.reduce(0.0) { $0 + $1 * $1 })
            let normB = sqrt(vB.reduce(0.0) { $0 + $1 * $1 })
            let cosine = (normA > 0 && normB > 0) ? dot / (normA * normB) : 0
            similarityResult = (dim: vA.count, cosine: cosine, duration: elapsed)
        } catch {
            similarityError = error.localizedDescription
        }
    }

    private func fetchEmbedding(for text: String, modelPath: String) async throws -> [Double] {
        let url = URL(string: "http://127.0.0.1:\(serverPort)/v1/embeddings")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": modelPath, "input": text]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "Embeddings", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        struct EmbeddingResponse: Decodable {
            struct Item: Decodable { let embedding: [Double] }
            let data: [Item]
        }
        let decoded = try JSONDecoder().decode(EmbeddingResponse.self, from: data)
        guard let first = decoded.data.first else {
            throw NSError(domain: "Embeddings", code: 2, userInfo: [NSLocalizedDescriptionKey: "No embedding returned."])
        }
        return first.embedding
    }
}
