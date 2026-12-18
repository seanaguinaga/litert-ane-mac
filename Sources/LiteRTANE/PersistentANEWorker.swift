import Foundation

enum WorkerEvent: Sendable {
    case loading(String)
    case ready(loadSeconds: Double)
    case chunk(String)
    case done(durationSeconds: Double)
    case resetOK
    case error(String)
    case terminated(Int32)
}

/// Keeps a single `litert_lm.Engine` + `Conversation` warm in memory so messages run in ~0.1–0.5s instead of reloading the 3.2GB model every turn.
final class PersistentANEWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var onEvent: (@Sendable (WorkerEvent) -> Void)?

    private(set) var loadedModelPath: String?
    private(set) var loadedMaxTokens: Int?

    static let workerPythonScript = """
import json, sys, time, traceback
import litert_lm

def emit(obj):
    sys.stdout.write("__ANE_JSON__" + json.dumps(obj, ensure_ascii=False) + "\\n")
    sys.stdout.flush()

def extract_text(msg):
    if isinstance(msg, str):
        return msg
    content = getattr(msg, "content", None)
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for item in content:
            if isinstance(item, dict):
                if item.get("type") == "text" and "text" in item:
                    parts.append(item["text"])
            else:
                t = getattr(item, "text", None)
                if t:
                    parts.append(t)
        return "".join(parts)
    if isinstance(msg, dict):
        c = msg.get("content", "")
        if isinstance(c, str):
            return c
        if isinstance(c, list):
            return "".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
    return ""

def main():
    model_path = sys.argv[1]
    max_tokens = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2] != "0" else None
    emit({"type": "loading", "message": "Loading model onto Apple Neural Engine..."})
    t0 = time.time()
    kwargs = dict(
        backend=litert_lm.Backend.NPU(),
        vision_backend=litert_lm.Backend.GPU(),
        audio_backend=litert_lm.Backend.CPU(),
    )
    if max_tokens is not None:
        kwargs["max_num_tokens"] = max_tokens

    try:
        engine = litert_lm.Engine(model_path, **kwargs)
        conv = engine.create_conversation()
    except Exception as e:
        emit({"type": "error", "message": f"Failed to load model: {e}"})
        return

    emit({"type": "ready", "load_seconds": round(time.time() - t0, 2)})

    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue
        try:
            req = json.loads(raw)
        except Exception:
            continue

        cmd = req.get("cmd")
        if cmd == "quit":
            break
        elif cmd == "reset":
            try:
                conv.close()
            except Exception:
                pass
            conv = engine.create_conversation()
            emit({"type": "reset_ok"})
        elif cmd == "send":
            prompt = req.get("prompt", "")
            attachments = req.get("attachments", [])
            t_start = time.time()
            try:
                if attachments:
                    parts = []
                    for att in attachments:
                        path = att["path"]
                        if att.get("kind") == "audio":
                            parts.append(litert_lm.Content.AudioFile(path))
                        else:
                            parts.append(litert_lm.Content.ImageFile(path))
                    parts.append(litert_lm.Content.Text(prompt))
                    payload = parts
                else:
                    payload = prompt

                for chunk in conv.send_message_stream(payload):
                    text = extract_text(chunk)
                    if text:
                        emit({"type": "chunk", "text": text})
                emit({"type": "done", "duration_seconds": round(time.time() - t_start, 3)})
            except Exception as e:
                emit({"type": "error", "message": f"{e}\\n{traceback.format_exc()}"})

    try:
        conv.close()
        engine.close()
    except Exception:
        pass

if __name__ == "__main__":
    main()
"""

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning == true
    }

    func start(
        pythonPath: String,
        modelPath: String,
        maxTokens: Int?,
        onEvent: @escaping @Sendable (WorkerEvent) -> Void
    ) throws {
        stop()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [
            "-u", "-c", Self.workerPythonScript,
            modelPath,
            String(maxTokens ?? 0)
        ]
        proc.environment = ProcessRunner.enrichedEnvironment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        lock.lock()
        self.process = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.stdoutBuffer = Data()
        self.onEvent = onEvent
        self.loadedModelPath = modelPath
        self.loadedMaxTokens = maxTokens
        lock.unlock()

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            self.handleStdoutData(data)
        }

        // Drain stderr so the pipe never blocks
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }

        proc.terminationHandler = { [weak self] p in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            self.lock.lock()
            let cb = self.onEvent
            self.process = nil
            self.stdinHandle = nil
            self.loadedModelPath = nil
            self.loadedMaxTokens = nil
            self.lock.unlock()
            cb?(.terminated(p.terminationStatus))
        }

        try proc.run()
    }

    func sendPrompt(_ prompt: String, attachments: [ChatAttachment]) {
        let attPayload: [[String: String]] = attachments.map {
            ["path": $0.url.path, "kind": $0.isAudio ? "audio" : "image"]
        }
        sendJSON(["cmd": "send", "prompt": prompt, "attachments": attPayload])
    }

    func resetConversation() {
        sendJSON(["cmd": "reset"])
    }

    func stop() {
        lock.lock()
        let proc = process
        let handle = stdinHandle
        process = nil
        stdinHandle = nil
        loadedModelPath = nil
        loadedMaxTokens = nil
        onEvent = nil
        lock.unlock()

        if let handle {
            if let data = "{\"cmd\":\"quit\"}\n".data(using: .utf8) {
                try? handle.write(contentsOf: data)
            }
            try? handle.close()
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func sendJSON(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              var line = String(data: data, encoding: .utf8) else { return }
        line.append("\n")
        lock.lock()
        let handle = stdinHandle
        lock.unlock()
        if let lineData = line.data(using: .utf8) {
            try? handle?.write(contentsOf: lineData)
        }
    }

    private func handleStdoutData(_ data: Data) {
        lock.lock()
        stdoutBuffer.append(data)
        var lines: [String] = []
        while let range = stdoutBuffer.range(of: Data([0x0A])) {
            let lineData = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<range.lowerBound)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...range.lowerBound)
            if let str = String(data: lineData, encoding: .utf8) {
                lines.append(str)
            }
        }
        let cb = onEvent
        lock.unlock()

        let prefix = "__ANE_JSON__"
        for line in lines {
            guard line.hasPrefix(prefix) else { continue }
            let jsonStr = String(line.dropFirst(prefix.count))
            guard let jsonData = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let type = obj["type"] as? String else { continue }

            switch type {
            case "loading":
                cb?(.loading(obj["message"] as? String ?? "Loading..."))
            case "ready":
                cb?(.ready(loadSeconds: obj["load_seconds"] as? Double ?? 0))
            case "chunk":
                if let text = obj["text"] as? String {
                    cb?(.chunk(text))
                }
            case "done":
                cb?(.done(durationSeconds: obj["duration_seconds"] as? Double ?? 0))
            case "reset_ok":
                cb?(.resetOK)
            case "error":
                cb?(.error(obj["message"] as? String ?? "Unknown worker error"))
            default:
                break
            }
        }
    }
}
