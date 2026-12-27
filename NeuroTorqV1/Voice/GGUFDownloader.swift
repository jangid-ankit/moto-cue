import Foundation

@MainActor
final class GGUFDownloader: ObservableObject {
    static let modelsDirectory: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    @Published private(set) var isDownloading: Bool = false
    @Published private(set) var activeBackend: LLMBackendKind?
    @Published private(set) var progress: Double = 0
    @Published private(set) var bytesWritten: Int64 = 0
    @Published private(set) var bytesExpected: Int64 = 0
    @Published private(set) var statusMessage: String = ""
    @Published private(set) var cachedFiles: Set<String> = []

    private var downloadTask: Task<Void, Never>?

    init() {
        refreshFiles()
    }

    func refreshFiles() {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: Self.modelsDirectory.path)) ?? []
        cachedFiles = Set(contents.filter { !$0.hasSuffix(".part") })
    }

    func fileURL(for kind: LLMBackendKind) -> URL? {
        guard let name = kind.modelFilename else { return nil }
        return Self.modelsDirectory.appendingPathComponent(name)
    }

    func isPresent(_ kind: LLMBackendKind) -> Bool {
        guard let name = kind.modelFilename else { return true }
        return cachedFiles.contains(name)
    }

    func diskSizeMB(for kind: LLMBackendKind) -> Double? {
        guard let url = fileURL(for: kind),
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attrs[.size] as? Int64
        else { return nil }
        return Double(size) / (1024.0 * 1024.0)
    }

    func download(_ kind: LLMBackendKind) {
        guard !isDownloading, let url = kind.downloadURL, let dest = fileURL(for: kind) else { return }
        if FileManager.default.fileExists(atPath: dest.path) {
            refreshFiles()
            statusMessage = "\(kind.shortName) already downloaded."
            return
        }
        downloadTask = Task {
            _ = await performDownload(kind, url: url, dest: dest)
        }
    }

    @discardableResult
    func downloadAndWait(_ kind: LLMBackendKind) async -> Bool {
        if isPresent(kind) {
            refreshFiles()
            return true
        }
        if let activeTask = downloadTask, activeBackend == kind {
            await activeTask.value
            return isPresent(kind)
        }
        guard !isDownloading, let url = kind.downloadURL, let dest = fileURL(for: kind) else {
            return isPresent(kind)
        }
        let task = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            _ = await self.performDownload(kind, url: url, dest: dest)
        }
        downloadTask = task
        await task.value
        return isPresent(kind)
    }

    private func performDownload(_ kind: LLMBackendKind, url: URL, dest: URL) async -> Bool {
        if FileManager.default.fileExists(atPath: dest.path) {
            refreshFiles()
            statusMessage = "\(kind.shortName) already downloaded."
            return true
        }

        isDownloading = true
        activeBackend = kind
        progress = 0
        bytesWritten = 0
        bytesExpected = 0
        statusMessage = "Downloading \(kind.modelFilename ?? kind.shortName)…"

        var succeeded = false
        do {
            let delegate = GGUFDownloadDelegate { [weak self] written, expected in
                Task { @MainActor in
                    self?.bytesWritten = written
                    self?.bytesExpected = expected
                    self?.progress = expected > 0 ? Double(written) / Double(expected) : 0
                }
            }
            let config = URLSessionConfiguration.default
            config.waitsForConnectivity = true
            config.timeoutIntervalForRequest = 120
            config.timeoutIntervalForResource = 3600
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }

            let (tmpURL, response) = try await session.download(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmpURL, to: dest)
            refreshFiles()
            statusMessage = "\(kind.shortName) ready on device."
            succeeded = true
        } catch is CancellationError {
            statusMessage = "Download cancelled."
        } catch {
            statusMessage = "Download failed: \(error.localizedDescription)"
        }
        isDownloading = false
        activeBackend = nil
        progress = 0
        bytesWritten = 0
        bytesExpected = 0
        downloadTask = nil
        refreshFiles()
        return succeeded
    }

    func cancel() {
        downloadTask?.cancel()
        downloadTask = nil
    }

    func delete(_ kind: LLMBackendKind) {
        guard let url = fileURL(for: kind) else { return }
        try? FileManager.default.removeItem(at: url)
        refreshFiles()
        statusMessage = "Deleted \(kind.shortName)."
    }
}

private final class GGUFDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {}

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }
}
