import Foundation
import Synchronization

protocol ModelTransport: Sendable {
    func send(_ request: URLRequest) async throws -> Data
}

/// Each authorization allows one foreground POST. No cookies, shared credentials,
/// redirects, background transfers, or application-level retries.
struct SystemModelTransport: ModelTransport {
    private let protocolClass: URLProtocol.Type?

    init(protocolClass: URLProtocol.Type? = nil) {
        self.protocolClass = protocolClass
    }

    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 35
        config.timeoutIntervalForResource = 60
        if let protocolClass { config.protocolClasses = [protocolClass] }
        return config
    }

    func send(_ request: URLRequest) async throws -> Data {
        guard let url = request.url, url.scheme?.lowercased() == "https",
            let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
            url.query == nil, url.fragment == nil, request.httpMethod == "POST"
        else { throw RemoteModelError.invalidAddress }

        var post = request
        post.setValue(nil, forHTTPHeaderField: "Cookie")
        post.cachePolicy = .reloadIgnoringLocalCacheData
        post.httpShouldHandleCookies = false
        post.timeoutInterval = 35
        let pending = Mutex<URLSessionDataTask?>(nil)
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                let receiver = ModelResponseReceiver(completion)
                let session = URLSession(configuration: configuration(), delegate: receiver, delegateQueue: nil)
                let task = session.dataTask(with: post)
                pending.withLock { $0 = task }
                // Cancellation before publication must also prevent the first send.
                if Task.isCancelled { task.cancel() } else { task.resume() }
                session.finishTasksAndInvalidate()
            }
        } onCancel: {
            pending.withLock { $0 }?.cancel()
        }
        guard !Task.isCancelled else { throw RemoteModelError.cancelled }
        return data
    }
}

/// A single task owns this receiver. URLSession's private serial delegate queue
/// owns both mutable fields. Only didCompleteWithError resumes the caller.
private final class ModelResponseReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let limit = 128 * 1024
    private let completion: CheckedContinuation<Data, any Error>
    private var body = Data()
    private var failure: RemoteModelError?

    init(_ completion: CheckedContinuation<Data, any Error>) {
        self.completion = completion
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        failure = .redirect
        task.cancel()
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            failure = .credentials
            task.cancel()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        failure = failure ?? Self.reject(response, expected: dataTask.originalRequest?.url)
        completionHandler(failure == nil ? .allow : .cancel)
    }

    private static func reject(_ response: URLResponse, expected: URL?) -> RemoteModelError? {
        guard let http = response as? HTTPURLResponse else { return .invalidReply }
        guard http.url == expected else { return .redirect }
        switch http.statusCode {
        case 200: return http.expectedContentLength > limit ? .tooLarge : nil
        case 300...399: return .redirect
        case 401, 403: return .credentials
        case 404: return .notFound
        case 408, 504: return .timeout
        case 429: return .quota
        case 400...499: return .rejectedRequest
        case 500...599: return .unavailable
        default: return .invalidReply
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        // Content-Length can be missing or refer to the compressed wire bytes.
        guard data.count <= Self.limit - body.count else {
            failure = .tooLarge
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let failure {
            completion.resume(throwing: failure)
        } else if let error {
            completion.resume(throwing: Self.sanitized(error))
        } else if body.isEmpty {
            completion.resume(throwing: RemoteModelError.invalidReply)
        } else {
            completion.resume(returning: body)
        }
    }

    private static func sanitized(_ error: any Error) -> RemoteModelError {
        switch (error as? URLError)?.code {
        case .cancelled: .cancelled
        case .timedOut: .timeout
        case .httpTooManyRedirects, .redirectToNonExistentLocation: .redirect
        case .userAuthenticationRequired, .userCancelledAuthentication: .credentials
        case .dataLengthExceedsMaximum: .tooLarge
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
            .dataNotAllowed:
            .offline
        default: .unavailable
        }
    }
}
