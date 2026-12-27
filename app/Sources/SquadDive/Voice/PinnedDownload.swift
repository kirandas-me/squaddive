import CryptoKit
import Foundation

/// One file an engine needs, fixed to exact contents: anything else that arrives under its name is thrown away.
struct PinnedFile: Equatable, Sendable {
    /// Where it goes, inside the engine's folder.
    let path: String
    let url: URL
    let bytes: Int64
    let sha256: String
}

/// Fetches pinned files into a folder. A download that stops carries on where it was, and no file gets its final name before its
/// SHA-256 has been checked, so whatever is in place is complete and is what it should be.
enum PinnedDownload {
    struct Failure: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// How a request for the rest of a file was answered, and so what to do with the part already here.
    enum Answer: Equatable { case carryOn, startOver, refused(Int) }
    static func answer(status: Int, asked offset: Int64) -> Answer {
        switch status {
        case 206: return .carryOn
        case 200: return .startOver
        case 416 where offset > 0: return .startOver
        default: return .refused(status)
        }
    }

    static func part(_ f: PinnedFile, in folder: URL) -> URL { folder.appendingPathComponent(f.path + ".part") }

    /// Bytes already here, finished or not.
    static func have(_ files: [PinnedFile], in folder: URL) -> Int64 {
        files.reduce(0) { $0 + min($1.bytes, size(folder.appendingPathComponent($1.path)) ?? size(part($1, in: folder)) ?? 0) }
    }

    /// Whether every file is in place. They were checked when they arrived, so their size is enough here.
    static func complete(_ files: [PinnedFile], in folder: URL) -> Bool {
        files.allSatisfy { size(folder.appendingPathComponent($0.path)) == $0.bytes }
    }

    static func size(_ url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    /// `progress` gets the bytes that are here so far, of all files.
    static func fetch(_ files: [PinnedFile], into folder: URL, session: URLSessionConfiguration = .ephemeral,
                      progress: @escaping @Sendable (Int64) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let missing = files.reduce(0) { $0 + $1.bytes } - have(files, in: folder)
        if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < missing + 500_000_000 {
            throw Failure(message: "Not enough free space: it needs \(ByteCountFormatter.string(fromByteCount: missing, countStyle: .file)).")
        }
        for f in files {
            let final = folder.appendingPathComponent(f.path), part = part(f, in: folder)
            if size(final) == f.bytes { continue }
            try fm.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
            let others = have(files.filter { $0 != f }, in: folder)
            if (size(part) ?? 0) < f.bytes {
                try await RangeRequest(f, to: part, configuration: session) { progress(others + $0) }.run()
            }
            try Task.checkCancellation()
            guard try sha256(part) == f.sha256 else {
                try? fm.removeItem(at: part)
                throw Failure(message: "\((f.path as NSString).lastPathComponent) didn't arrive intact, so it was deleted. Try again.")
            }
            try? fm.removeItem(at: final)
            try fm.moveItem(at: part, to: final)
            progress(others + f.bytes)
        }
    }

    static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hash = SHA256()
        while let d = try h.read(upToCount: 8 << 20), !d.isEmpty {
            try Task.checkCancellation()
            hash.update(data: d)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// One HTTPS request for what is still missing of a file, written straight to disk.
    private final class RangeRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let file: PinnedFile, part: URL, configuration: URLSessionConfiguration
        private let progress: @Sendable (Int64) -> Void
        private var handle: FileHandle?
        private var written: Int64 = 0
        private var asked: Int64 = 0
        private var shown = Date.distantPast
        private var failure: Error?
        private var done: CheckedContinuation<Void, Error>?

        init(_ file: PinnedFile, to part: URL, configuration: URLSessionConfiguration, progress: @escaping @Sendable (Int64) -> Void) {
            self.file = file; self.part = part; self.configuration = configuration; self.progress = progress
        }

        func run() async throws {
            if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
            handle = try FileHandle(forWritingTo: part)
            asked = Int64(try handle!.seekToEnd()); written = asked
            var r = URLRequest(url: file.url, timeoutInterval: 60)
            if asked > 0 { r.setValue("bytes=\(asked)-", forHTTPHeaderField: "Range") }
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            let task = session.dataTask(with: r)
            defer { session.finishTasksAndInvalidate(); try? handle?.close() }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { c in done = c; task.resume() }
            } onCancel: { task.cancel() }
        }

        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? {
            newRequest.url?.scheme == "https" || newRequest.url?.host == file.url.host ? newRequest : nil
        }

        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
            switch PinnedDownload.answer(status: (response as? HTTPURLResponse)?.statusCode ?? 0, asked: asked) {
            case .carryOn: return .allow
            case .startOver:
                do { try handle?.truncate(atOffset: 0) } catch { failure = error; return .cancel }
                written = 0
                if (response as? HTTPURLResponse)?.statusCode == 416 { failure = Failure(message: "The download has to start over. Try again."); return .cancel }
                return .allow
            case .refused(let code):
                failure = Failure(message: "\(file.url.host ?? "The server") answered with error \(code). Try again later."); return .cancel
            }
        }

        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            // Never more than the file is supposed to hold.
            guard failure == nil, written + Int64(data.count) <= file.bytes else {
                if failure == nil {
                    failure = Failure(message: "The file on the server isn't the expected one.")
                    try? handle?.truncate(atOffset: 0)
                }
                dataTask.cancel(); return
            }
            do { try handle?.write(contentsOf: data) } catch { failure = error; dataTask.cancel(); return }
            written += Int64(data.count)
            if Date().timeIntervalSince(shown) > 0.2 { shown = Date(); progress(written) }
        }

        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let c = done; done = nil
            if let failure { c?.resume(throwing: failure) }
            else if (error as? URLError)?.code == .cancelled { c?.resume(throwing: CancellationError()) }
            else if let error { c?.resume(throwing: Failure(message: "The download stopped: \(error.localizedDescription) It carries on from here when you try again.")) }
            else if written != file.bytes { c?.resume(throwing: Failure(message: "The download stopped early. It carries on from here when you try again.")) }
            else { c?.resume() }
        }
    }
}
