import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var manager: ANEEnvironmentManager
    @State private var selectedSection: SidebarSection? = .setup

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: $selectedSection) { section in
                Label {
                    HStack {
                        Text(section.rawValue)
                        Spacer()
                        if section == .setup && manager.status.isReadyForInference {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.caption)
                        } else if section == .backgroundJobs && manager.isBgLoopRunning {
                            Circle()
                                .fill(.green)
                                .frame(width: 8, height: 8)
                        } else if section == .embeddings && manager.isServerRunning {
                            Circle()
                                .fill(.green)
                                .frame(width: 8, height: 8)
                        }
                    }
                } icon: {
                    Image(systemName: section.systemImage)
                }
                .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            switch selectedSection ?? .setup {
            case .setup:
                SetupView(manager: manager)
            case .models:
                ModelsView(manager: manager)
            case .playground:
                PlaygroundView(manager: manager)
            case .backgroundJobs:
                BackgroundJobsView(manager: manager)
            case .embeddings:
                EmbeddingsServerView(manager: manager)
            }
        }
        .task {
            await manager.refreshStatus()
        }
    }
}

// MARK: - Setup View

struct SetupView: View {
    @Bindable var manager: ANEEnvironmentManager
    @State private var includeDefaultModel = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                // System & Environment Checks
                GroupBox("Environment Status") {
                    VStack(spacing: 10) {
                        StatusRow(
                            title: "Apple Silicon",
                            detail: manager.status.architecture.isEmpty ? "Checking..." : manager.status.architecture,
                            isOK: manager.status.isAppleSilicon
                        )
                        Divider()
                        StatusRow(
                            title: "macOS 27+",
                            detail: manager.status.macOSVersionString.isEmpty ? "Checking..." : "macOS \(manager.status.macOSVersionString)",
                            isOK: manager.status.meetsMacOSRequirement
                        )
                        Divider()
                        StatusRow(
                            title: "Standalone Runtime Manager (uv)",
                            detail: manager.status.uvSource ?? "Will download automatically during setup",
                            isOK: manager.status.uvPath != nil
                        )
                        Divider()
                        StatusRow(
                            title: "Python Runtime",
                            detail: manager.status.pythonPath.map {
                                let tag = manager.status.isManagedPython ? "App-managed" : "External"
                                return "Python \(manager.status.pythonVersion ?? "") (\(tag)) — \($0)"
                            } ?? "Will install standalone Python 3.13 automatically",
                            isOK: manager.status.pythonPath != nil
                        )
                        Divider()
                        StatusRow(
                            title: "Virtual Environment",
                            detail: manager.status.venvExists ? manager.venvURL.path : "Not created yet",
                            isOK: manager.status.venvExists
                        )
                        Divider()
                        StatusRow(
                            title: "LiteRT-LM CLI",
                            detail: manager.status.litertCLIPath ?? "Not installed",
                            isOK: manager.status.litertCLIPath != nil
                        )
                        Divider()
                        StatusRow(
                            title: "Apple Core AI Dispatch Library",
                            detail: manager.status.dispatchLibDir ?? "Not verified",
                            isOK: manager.status.dispatchLibDir != nil
                        )
                    }
                    .padding(8)
                }

                // Actions
                GroupBox("Automated Setup") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Also download Gemma 4 E2B (4K, 3.19 GB) if not present", isOn: $includeDefaultModel)
                            .disabled(manager.isRunningSetup)

                        HStack(spacing: 12) {
                            Button {
                                Task { await manager.runFullSetup(downloadDefaultModel: includeDefaultModel) }
                            } label: {
                                Label(
                                    manager.status.isReadyForInference ? "Re-verify & Complete Setup" : "Run Full Setup",
                                    systemImage: "play.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(manager.isRunningSetup)

                            Button {
                                Task { await manager.runFullSetup(downloadDefaultModel: includeDefaultModel, forceRebuildVenv: true) }
                            } label: {
                                Label("Rebuild Self-Contained Runtime", systemImage: "arrow.counterclockwise")
                            }
                            .disabled(manager.isRunningSetup)

                            Button {
                                Task { await manager.upgradePackages() }
                            } label: {
                                Label("Upgrade Nightlies", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(manager.isRunningSetup || !manager.status.venvExists)

                            Button {
                                Task { await manager.refreshStatus() }
                            } label: {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                            .disabled(manager.isRefreshing || manager.isRunningSetup)
                        }

                        if manager.isRunningSetup {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(manager.currentSetupStage.isEmpty ? "Working..." : manager.currentSetupStage)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let err = manager.setupError {
                            Label(err, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .font(.callout)
                        }
                    }
                    .padding(8)
                }

                // Live Logs
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Setup Logs")
                                .font(.headline)
                            Spacer()
                            Button("Clear") { manager.clearLogs() }
                                .buttonStyle(.borderless)
                                .disabled(manager.setupLogs.isEmpty)
                        }

                        ScrollViewReader { proxy in
                            ScrollView {
                                Text(manager.setupLogs.isEmpty ? "Run setup to view live output here." : manager.setupLogs)
                                    .font(.system(.caption, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                                    .id("logBottom")
                            }
                            .frame(height: 220)
                            .padding(8)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .onChange(of: manager.setupLogs) { _, _ in
                                proxy.scrollTo("logBottom", anchor: .bottom)
                            }
                        }
                    }
                    .padding(4)
                }
            }
            .padding(24)
        }
        .navigationTitle("Apple Neural Engine Setup")
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "cpu.fill")
                .font(.system(size: 36))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text("LiteRT-LM for Apple Neural Engine")
                    .font(.title2.bold())
                Text("Self-contained one-app setup: bundles its own runtime manager, installs standalone Python 3.13, LiteRT-LM nightly, Apple Core AI SDK, and ANE models—no Homebrew or system Python needed.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct StatusRow: View {
    let title: String
    let detail: String
    let isOK: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: isOK ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(isOK ? .green : .orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
        }
    }
}

// MARK: - Models View

struct ModelsView: View {
    @Bindable var manager: ANEEnvironmentManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ANE-Compiled Models")
                            .font(.title2.bold())
                        Text("Stored in \(manager.modelsDirURL.path)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(manager.modelsDirURL)
                    } label: {
                        Label("Open Models Folder", systemImage: "folder")
                    }
                }

                ForEach(ModelSpec.all) { spec in
                    ModelCard(spec: spec, manager: manager)
                }
            }
            .padding(24)
        }
        .navigationTitle("Models")
    }
}

struct ModelCard: View {
    let spec: ModelSpec
    @Bindable var manager: ANEEnvironmentManager

    var body: some View {
        let downloaded = manager.isDownloaded(spec)
        let progress = manager.activeDownloads[spec.id]

        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(spec.name)
                                .font(.headline)
                            Text(spec.contextLabel)
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(.quaternary)
                                .clipShape(Capsule())
                            if downloaded {
                                Label("Downloaded", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                        }
                        Text(spec.subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if let _ = progress {
                        Button("Cancel", role: .destructive) {
                            manager.cancelDownload(spec)
                        }
                    } else if downloaded {
                        HStack(spacing: 8) {
                            Button {
                                manager.revealModelInFinder(spec)
                            } label: {
                                Image(systemName: "folder")
                            }
                            .help("Reveal in Finder")

                            Button(role: .destructive) {
                                manager.deleteModel(spec)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .help("Delete model")
                        }
                    } else {
                        Button {
                            Task { await manager.downloadModel(spec) }
                        } label: {
                            Label("Download (\(spec.formattedSize))", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                HStack(spacing: 16) {
                    Label(spec.inputs, systemImage: "waveform.and.magnifyingglass")
                    Label(spec.aneCoverage, systemImage: "cpu")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let progress {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress.fraction)
                        HStack {
                            Text("\(ByteCountFormatter.string(fromByteCount: progress.bytesWritten, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: progress.totalBytes, countStyle: .file))")
                            Spacer()
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(progress.bytesPerSecond), countStyle: .file))/s")
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
        }
    }
}

// MARK: - Playground View

struct PlaygroundView: View {
    @Bindable var manager: ANEEnvironmentManager
    @State private var promptText: String = ""
    @State private var attachments: [ChatAttachment] = []
    @State private var showingFileImporter = false

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar bar
            HStack(spacing: 12) {
                Picker("Model", selection: $manager.selectedModelID) {
                    if manager.downloadedLLMModels.isEmpty {
                        Text("No LLM model downloaded").tag("")
                    } else {
                        ForEach(manager.downloadedLLMModels) { model in
                            Text(model.name).tag(model.id)
                        }
                    }
                }
                .frame(maxWidth: 280)

                if let selected = ModelSpec.all.first(where: { $0.id == manager.selectedModelID }), selected.supports32K {
                    Toggle("32K Context", isOn: $manager.use32KContext)
                }

                Spacer()

                workerStatusBadge

                Button("Clear Chat") {
                    manager.clearChat()
                }
                .disabled(manager.messages.isEmpty || manager.isGenerating)
            }
            .padding()
            .background(.bar)

            Divider()

            // Messages
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if manager.messages.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                                Text("Run Gemma 4 E2B on the Apple Neural Engine")
                                    .font(.headline)
                                Text("Send a text prompt, or attach an image (.png/.jpg) or audio clip (.wav). The model loads once onto the ANE (~25s), then replies stream in under a second.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 420)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 80)
                        } else {
                            ForEach(manager.messages) { msg in
                                MessageBubble(message: msg)
                                    .id(msg.id)
                            }
                        }
                    }
                    .padding()
                }
                .onChange(of: manager.messages.count) { _, _ in
                    if let last = manager.messages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }

            Divider()

            // Attachments strip
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { att in
                            HStack(spacing: 6) {
                                Image(systemName: att.isAudio ? "waveform" : "photo")
                                Text(att.filename)
                                    .lineLimit(1)
                                Button {
                                    attachments.removeAll { $0.id == att.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                            }
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.quaternary)
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                }
            }

            // Input bar
            HStack(spacing: 10) {
                Button {
                    showingFileImporter = true
                } label: {
                    Image(systemName: "paperclip")
                }
                .help("Attach image or audio file")
                .disabled(manager.isGenerating)

                TextField("Ask Gemma 4 E2B on ANE...", text: $promptText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onSubmit {
                        sendCurrentPrompt()
                    }
                    .disabled(manager.isGenerating || !manager.status.isReadyForInference)

                Button {
                    sendCurrentPrompt()
                } label: {
                    if manager.isGenerating {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Send", systemImage: "arrow.up.circle.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manager.isGenerating || !manager.status.isReadyForInference)
            }
            .padding()
        }
        .navigationTitle("ANE Playground")
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.image, .audio],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                for url in urls {
                    attachments.append(ChatAttachment(url: url))
                }
            }
        }
    }

    @ViewBuilder
    private var workerStatusBadge: some View {
        switch manager.workerState {
        case .unloaded:
            Button {
                Task { await manager.preloadSelectedModel() }
            } label: {
                Label("Preload on ANE", systemImage: "bolt.fill")
            }
            .disabled(!manager.status.isReadyForInference || manager.downloadedLLMModels.isEmpty)

        case .loading(let msg):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

        case .ready(_, let secs):
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle().fill(.green).frame(width: 8, height: 8)
                    Text(String(format: "Warm on ANE (%.1fs load)", secs))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Unload") {
                    manager.unloadWorker()
                }
                .disabled(manager.isGenerating)
            }

        case .error(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    private func sendCurrentPrompt() {
        let prompt = promptText
        let currentAttachments = attachments
        promptText = ""
        attachments = []
        Task {
            await manager.sendPrompt(prompt, attachments: currentAttachments)
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(message.role == .user ? "You" : (message.role == .assistant ? "Gemma 4 E2B (ANE)" : "System"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if let dur = message.durationSeconds {
                    Text(String(format: "%.1fs", dur))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            if !message.attachments.isEmpty {
                HStack(spacing: 6) {
                    ForEach(message.attachments) { att in
                        Label(att.filename, systemImage: att.isAudio ? "waveform" : "photo")
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary)
                            .clipShape(Capsule())
                    }
                }
            }

            Text(message.text.isEmpty ? "Thinking on ANE..." : message.text)
                .textSelection(.enabled)
                .padding(12)
                .background(message.role == .user ? Color.accentColor.opacity(0.16) : Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
    }
}

// MARK: - Background Jobs View

struct BackgroundJobsView: View {
    @Bindable var manager: ANEEnvironmentManager
    @State private var customPrompt: String = ""

    var body: some View {
        VStack(spacing: 0) {
            // Controls bar
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Circle()
                        .fill(manager.isBgLoopRunning ? .green : (manager.isBgLoopLoading ? .orange : .gray))
                        .frame(width: 10, height: 10)

                    Text(manager.bgLoopStatus)
                        .font(.headline)
                        .lineLimit(1)

                    Spacer()

                    Picker("Interval", selection: Binding(
                        get: { manager.bgLoopInterval },
                        set: { manager.updateBackgroundInterval($0) }
                    )) {
                        Text("0.2s").tag(0.2)
                        Text("1s").tag(1.0)
                        Text("2s").tag(2.0)
                        Text("5s").tag(5.0)
                    }
                    .frame(width: 120)

                    if manager.isBgLoopRunning || manager.isBgLoopLoading {
                        Button("Stop Loop", role: .destructive) {
                            manager.stopBackgroundLoop()
                        }
                    } else {
                        Button {
                            manager.startBackgroundLoop()
                        } label: {
                            Label("Start ANE Background Loop", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!manager.status.isReadyForInference || manager.downloadedLLMModels.isEmpty)
                    }
                }

                // Live telemetry strip
                HStack(spacing: 16) {
                    MetricPill(title: "Jobs Completed", value: "\(manager.bgJobResults.count)")
                    MetricPill(title: "Avg Latency", value: manager.bgJobResults.isEmpty ? "—" : "\(manager.bgAvgLatencyMs) ms")
                    MetricPill(title: "Process CPU", value: manager.bgJobResults.isEmpty ? "—" : String(format: "%.1f%%", manager.bgLatestCPU))
                    MetricPill(title: "Memory (RSS)", value: manager.bgJobResults.isEmpty ? "—" : String(format: "%.0f MB", manager.bgLatestRSS))
                    Spacer()
                    Button("Clear Feed") {
                        manager.bgJobResults.removeAll()
                    }
                    .disabled(manager.bgJobResults.isEmpty)
                }

                // Enqueue custom job into live loop
                HStack(spacing: 8) {
                    TextField("Inject a custom text job into the running ANE loop...", text: $customPrompt)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { enqueueCustom() }
                        .disabled(!manager.isBgLoopRunning)
                    Button("Enqueue") { enqueueCustom() }
                        .disabled(!manager.isBgLoopRunning || customPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let err = manager.bgLoopError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding()
            .background(.bar)

            Divider()

            // Live Job Feed
            if manager.bgJobResults.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bolt.badge.clock")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Continuous Text-Only ANE Background Worker")
                        .font(.headline)
                    Text("Loads Gemma 4 E2B onto the Apple Neural Engine (~5.6s warm) and continuously runs classification, JSON extraction, summarization, and tagging jobs using <1% total Mac CPU.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(manager.bgJobResults) { item in
                            GroupBox {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 10) {
                                        Text("#\(item.jobNumber)")
                                            .font(.caption.bold().monospacedDigit())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15))
                                            .clipShape(Capsule())
                                        Text("\(item.durationMs) ms")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.green)
                                        Text(String(format: "CPU %.1f%%", item.cpuPercent))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text(String(format: "RSS %.0f MB", item.rssMB))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text(item.timestamp, style: .time)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(item.prompt)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Text(item.output)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                }
                                .padding(4)
                            }
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("ANE Background Jobs")
    }

    private func enqueueCustom() {
        let p = customPrompt
        customPrompt = ""
        manager.enqueueBackgroundJob(p)
    }
}

struct MetricPill: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.bold().monospacedDigit())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Embeddings Server View

struct EmbeddingsServerView: View {
    @Bindable var manager: ANEEnvironmentManager
    @State private var textA: String = "A cat is sleeping on the sofa."
    @State private var textB: String = "A kitten is napping on the couch."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox("OpenAI-Compatible Embeddings Server") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Circle()
                                .fill(manager.isServerRunning ? .green : .gray)
                                .frame(width: 10, height: 10)
                            Text(manager.isServerRunning ? "Running on http://127.0.0.1:\(String(manager.serverPort))/v1/embeddings" : "Server Stopped")
                                .font(.headline)
                            Spacer()
                            if manager.isServerRunning {
                                Button("Stop Server", role: .destructive) {
                                    manager.stopEmbeddingsServer()
                                }
                            } else {
                                Button("Start ANE Server") {
                                    manager.startEmbeddingsServer()
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!manager.status.isReadyForInference)
                            }
                        }

                        Text("Writes `{\"default\": {\"backend\": \"npu\"}}` to `~/litert-lm-ane/embedding_config.json` and launches `litert-lm serve`.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                }

                GroupBox("Semantic Similarity Tester (EmbeddingGemma 2)") {
                    VStack(alignment: .leading, spacing: 12) {
                        if !manager.isDownloaded(manager.embeddingModelSpec) {
                            HStack {
                                Label("EmbeddingGemma 2 (0.49 GB) is not downloaded yet.", systemImage: "info.circle")
                                    .foregroundStyle(.orange)
                                Spacer()
                                Button("Download Now") {
                                    Task { await manager.downloadModel(manager.embeddingModelSpec) }
                                }
                            }
                        }

                        TextField("Text A", text: $textA)
                            .textFieldStyle(.roundedBorder)
                        TextField("Text B", text: $textB)
                            .textFieldStyle(.roundedBorder)

                        HStack {
                            Button {
                                Task { await manager.compareEmbeddings(textA: textA, textB: textB) }
                            } label: {
                                Label("Compute ANE Embeddings & Cosine Similarity", systemImage: "function")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!manager.isServerRunning || manager.isTestingEmbeddings || !manager.isDownloaded(manager.embeddingModelSpec))

                            if manager.isTestingEmbeddings {
                                ProgressView().controlSize(.small)
                            }
                        }

                        if let result = manager.similarityResult {
                            HStack(spacing: 16) {
                                Label("Dimensions: \(result.dim)", systemImage: "number")
                                Label(String(format: "Cosine Similarity: %.4f", result.cosine), systemImage: "checkmark.seal.fill")
                                    .foregroundStyle(.green)
                                Text(String(format: "(%.2fs)", result.duration))
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .font(.headline.monospacedDigit())
                        }

                        Text("Note: The first request loads EmbeddingGemma 2 onto the ANE (~10s); subsequent requests run in milliseconds.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let err = manager.similarityError {
                            Label(err, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .font(.callout)
                        }
                    }
                    .padding(8)
                }

                GroupBox("Server Logs") {
                    ScrollView {
                        Text(manager.serverLogs.isEmpty ? "Start the server to view logs." : manager.serverLogs)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 180)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(24)
        }
        .navigationTitle("Embeddings Server")
    }
}
