import Foundation

/// Mutable response state is confined to URLSession's serial delegate queue.
/// Set up the continuation before resuming the sole task.
final class UpdateTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let package: UpdateFile?
    private var metadata = Data()
    private var continuation: CheckedContinuation<Data, Error>?
    private var failure: Error?

    private let progress: @Sendable (Int) -> Void

    init(package: UpdateFile?, progress: @escaping @Sendable (Int) -> Void = { _ in }) {
        self.package = package
        self.progress = progress
    }

    static func permits(_ url: URL, binary: Bool) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              url.fragment == nil, let host = url.host else { return false }
        return binary ? host == "github.com" || host == "release-assets.githubusercontent.com"
                      : host == "api.github.com"
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("HoloDisc", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(package == nil ? "application/vnd.github+json" : "application/octet-stream",
                         forHTTPHeaderField: "Accept")
        return request
    }

    func fetch() async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = package == nil ? 30 : 600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pending in
                continuation = pending
                let url = package?.update.url ?? StableUpdate.metadataURL
                let task = session.dataTask(with: request(for: url))
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let package, response.url == package.update.url, let url = request.url,
              url.host == "release-assets.githubusercontent.com", Self.permits(url, binary: true) else {
            completionHandler(nil)
            return
        }
        // Never forward cookies, credentials, or headers from the redirect.
        completionHandler(self.request(for: url))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let limit = package?.update.size ?? StableUpdate.metadataLimit
        guard let url = response.url, Self.permits(url, binary: package != nil),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= limit else {
            failure = UpdateError.invalidResponse
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            if let package {
                let previous = package.percent
                try package.append(data)
                if package.percent != previous { progress(package.percent) }
            } else {
                guard data.count <= StableUpdate.metadataLimit - metadata.count else {
                    throw UpdateError.invalidResponse
                }
                metadata.append(data)
            }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let failure = failure ?? error {
            continuation?.resume(throwing: failure)
        } else {
            continuation?.resume(returning: metadata)
        }
        continuation = nil
    }
}
