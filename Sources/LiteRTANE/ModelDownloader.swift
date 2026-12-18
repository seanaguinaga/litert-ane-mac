import Foundation

final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let destinationURL: URL
    private let onProgress: @Sendable (DownloadProgress) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var startTime: Date = Date()
    private var lastReportTime: Date = .distantPast

    init(
        destinationURL: URL,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
        super.init()
    }

    func setContinuation(_ continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        self.continuation = continuation
        self.startTime = Date()
        lock.unlock()
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        let shouldReport = now.timeIntervalSince(lastReportTime) >= 0.25 || totalBytesWritten == totalBytesExpectedToWrite
        if shouldReport {
            lastReportTime = now
        }
        let elapsed = max(0.1, now.timeIntervalSince(startTime))
        lock.unlock()

        guard shouldReport else { return }
        let speed = Double(totalBytesWritten) / elapsed
        onProgress(DownloadProgress(
            bytesWritten: totalBytesWritten,
            totalBytes: totalBytesExpectedToWrite,
            bytesPerSecond: speed
        ))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(NSError(
                domain: "ModelDownloader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) while downloading model."]
            )))
            return
        }

        do {
            let fm = FileManager.default
            let parent = destinationURL.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            finish(with: .success(destinationURL))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        }
    }
}

final class ActiveDownloadHandle: @unchecked Sendable {
    private let task: URLSessionDownloadTask
    private let session: URLSession

    init(task: URLSessionDownloadTask, session: URLSession) {
        self.task = task
        self.session = session
    }

    func cancel() {
        task.cancel()
        session.invalidateAndCancel()
    }
}

enum ModelDownloader {
    static func download(
        from url: URL,
        to destinationURL: URL,
        onHandle: @Sendable (ActiveDownloadHandle) -> Void,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let delegate = ModelDownloadDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 2
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.downloadTask(with: url)
        let handle = ActiveDownloadHandle(task: task, session: session)
        onHandle(handle)

        defer {
            session.finishTasksAndInvalidate()
        }

        return try await withCheckedThrowingContinuation { continuation in
            delegate.setContinuation(continuation)
            task.resume()
        }
    }
}
