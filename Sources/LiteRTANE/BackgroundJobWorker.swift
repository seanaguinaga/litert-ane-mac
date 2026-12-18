import Foundation

struct BackgroundJobResult: Identifiable, Sendable {
    let id = UUID()
    let jobNumber: Int
    let prompt: String
    let output: String
    let durationMs: Int
    let cpuPercent: Double
    let rssMB: Double
    let timestamp: Date
}

enum BackgroundWorkerEvent: Sendable {
    case loading(String)
    case ready(loadSeconds: Double, rssMB: Double)
    case jobResult(BackgroundJobResult)
    case error(String)
    case stopped
}

/// Runs a continuous text-only background job loop on the Apple Neural Engine,
/// reporting per-job latency, CPU %, and RSS memory over JSON lines.
final class BackgroundJobWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var onEvent: (@Sendable (BackgroundWorkerEvent) -> Void)?

    static let script = """
import json, os, queue, sys, threading, time
import psutil
import litert_lm

def emit(obj):
    sys.stdout.write("__BG_JSON__" + json.dumps(obj, ensure_ascii=False) + "\\n")
    sys.stdout.flush()

def main():
    model_path = sys.argv[1]
    interval = float(sys.argv[2]) if len(sys.argv) > 2 else 1.0
    prompts = json.loads(sys.argv[3])

    proc = psutil.Process(os.getpid())
    proc.cpu_percent(interval=None)
    emit({"type": "loading", "message": "Loading text-only model onto ANE..."})

    t0 = time.perf_counter()
    try:
        engine = litert_lm.Engine(model_path, backend=litert_lm.Backend.NPU())
    except Exception as e:
        emit({"type": "error", "message": str(e)})
        return

    rss_mb = proc.memory_info().rss / (1024 * 1024)
    emit({"type": "ready", "load_seconds": round(time.perf_counter() - t0, 2), "rss_mb": round(rss_mb, 1)})

    stop_flag = threading.Event()
    custom_q = queue.Queue()

    def stdin_reader():
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            try:
                cmd = json.loads(raw)
            except Exception:
                continue
            if cmd.get("cmd") == "stop":
                stop_flag.set()
                break
            elif cmd.get("cmd") == "enqueue" and cmd.get("prompt"):
                custom_q.put(cmd["prompt"])
            elif cmd.get("cmd") == "set_interval":
                nonlocal interval
                interval = max(0.0, float(cmd.get("interval", interval)))

    threading.Thread(target=stdin_reader, daemon=True).start()

    job_num = 0
    idx = 0
    try:
        while not stop_flag.is_set():
            try:
                prompt = custom_q.get_nowait()
            except queue.Empty:
                if not prompts:
                    stop_flag.wait(0.2)
                    continue
                prompt = prompts[idx % len(prompts)]
                idx += 1

            job_num += 1
            proc.cpu_percent(interval=None)
            ts = time.perf_counter()
            try:
                with engine.create_conversation() as conv:
                    reply = conv.send_message(prompt)
                dt_ms = int((time.perf_counter() - ts) * 1000)
                cpu = proc.cpu_percent(interval=None)
                rss = proc.memory_info().rss / (1024 * 1024)
                emit({
                    "type": "job",
                    "job_number": job_num,
                    "prompt": prompt,
                    "output": str(reply).strip(),
                    "duration_ms": dt_ms,
                    "cpu_percent": round(cpu, 1),
                    "rss_mb": round(rss, 1),
                })
            except Exception as e:
                emit({"type": "error", "message": str(e)})

            if interval > 0 and custom_q.empty():
                stop_flag.wait(interval)
    finally:
        try:
            engine.close()
        except Exception:
            pass
        emit({"type": "stopped"})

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
        intervalSeconds: Double,
        prompts: [String],
        onEvent: @escaping @Sendable (BackgroundWorkerEvent) -> Void
    ) throws {
        stop()

        let promptsData = try JSONSerialization.data(withJSONObject: prompts)
        let promptsJSON = String(data: promptsData, encoding: .utf8) ?? "[]"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [
            "-u", "-c", Self.script,
            modelPath,
            String(intervalSeconds),
            promptsJSON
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
        lock.unlock()

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            self.handleStdout(data)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }

        proc.terminationHandler = { [weak self] _ in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            self.lock.lock()
            let cb = self.onEvent
            self.process = nil
            self.stdinHandle = nil
            self.lock.unlock()
            cb?(.stopped)
        }

        try proc.run()
    }

    func enqueue(prompt: String) {
        sendJSON(["cmd": "enqueue", "prompt": prompt])
    }

    func setInterval(_ seconds: Double) {
        sendJSON(["cmd": "set_interval", "interval": seconds])
    }

    func stop() {
        lock.lock()
        let proc = process
        let handle = stdinHandle
        process = nil
        stdinHandle = nil
        onEvent = nil
        lock.unlock()

        if let handle {
            if let data = "{\"cmd\":\"stop\"}\n".data(using: .utf8) {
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

    private func handleStdout(_ data: Data) {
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

        let prefix = "__BG_JSON__"
        for line in lines where line.hasPrefix(prefix) {
            let jsonStr = String(line.dropFirst(prefix.count))
            guard let jsonData = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let type = obj["type"] as? String else { continue }

            switch type {
            case "loading":
                cb?(.loading(obj["message"] as? String ?? "Loading..."))
            case "ready":
                cb?(.ready(
                    loadSeconds: obj["load_seconds"] as? Double ?? 0,
                    rssMB: obj["rss_mb"] as? Double ?? 0
                ))
            case "job":
                cb?(.jobResult(BackgroundJobResult(
                    jobNumber: obj["job_number"] as? Int ?? 0,
                    prompt: obj["prompt"] as? String ?? "",
                    output: obj["output"] as? String ?? "",
                    durationMs: obj["duration_ms"] as? Int ?? 0,
                    cpuPercent: obj["cpu_percent"] as? Double ?? 0,
                    rssMB: obj["rss_mb"] as? Double ?? 0,
                    timestamp: Date()
                )))
            case "error":
                cb?(.error(obj["message"] as? String ?? "Background job error"))
            case "stopped":
                cb?(.stopped)
            default:
                break
            }
        }
    }
}
