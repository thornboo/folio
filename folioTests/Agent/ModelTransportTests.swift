import Foundation
import Synchronization
import Testing

@testable import folio

/// Bound to one ephemeral session via protocolClasses. No global interception or sockets.
private final class ModelFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let visits = Mutex<[String: Int]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let path = url.lastPathComponent
        Self.visits.withLock { $0[path, default: 0] += 1 }
        switch path {
        case "waiting": return
        case "challenge":
            let space = URLProtectionSpace(
                host: "fixture.invalid", port: 443, protocol: "https", realm: "private",
                authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            let challenge = URLAuthenticationChallenge(
                protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil,
                error: nil, sender: self)
            client.urlProtocol(self, didReceive: challenge)
            return
        case "timeout", "offline", "tls":
            let code: URLError.Code =
                path == "timeout"
                ? .timedOut : path == "offline" ? .notConnectedToInternet : .serverCertificateUntrusted
            client.urlProtocol(self, didFailWithError: URLError(code, userInfo: [NSLocalizedDescriptionKey: "private"]))
            return
        case "same", "other":
            let target =
                path == "same"
                ? url.deletingLastPathComponent().appending(path: "followed")
                : URL(string: "https://other.invalid/followed")!
            let redirect = HTTPURLResponse(
                url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            var redirected = request
            redirected.url = target
            client.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: redirect)
            return
        default: break
        }
        let headers = path == "declared" ? ["Content-Length": "131073"] : nil
        let response = HTTPURLResponse(
            url: url, statusCode: Int(path) ?? 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        switch path {
        case "empty": break
        case "overflow", "boundary":
            let chunk = Data(repeating: 42, count: 65536)
            client.urlProtocol(self, didLoad: chunk)
            client.urlProtocol(self, didLoad: chunk)
            if path == "overflow" { client.urlProtocol(self, didLoad: Data([0])) }
        case "success":
            let privateRequest =
                request.cachePolicy == .reloadIgnoringLocalCacheData && !request.httpShouldHandleCookies
                && request.value(forHTTPHeaderField: "Cookie") == nil && request.httpMethod == "POST"
            client.urlProtocol(self, didLoad: Data((privateRequest ? "ok" : "bad headers").utf8))
        default: client.urlProtocol(self, didLoad: Data("private error detail".utf8))
        }
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension ModelFixtureProtocol: URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {
        Issue.record("Unexpected credential sent to HTTP authentication challenge")
    }

    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}

struct ModelTransportTests {
    private let network = SystemModelTransport(protocolClass: ModelFixtureProtocol.self)

    private func request(_ path: String) -> URLRequest {
        var post = URLRequest(url: URL(string: "https://fixture.invalid/" + path)!)
        post.httpMethod = "POST"
        post.httpBody = Data("{}".utf8)
        post.cachePolicy = .returnCacheDataDontLoad
        post.httpShouldHandleCookies = true
        return post
    }

    @Test func isolatedPOSTIgnoresCacheAndCookies() async throws {
        var post = request("success")
        post.setValue("unused=abc", forHTTPHeaderField: "Cookie")
        let data = try await network.send(post)
        #expect(data == Data("ok".utf8))
    }

    @Test func failsClosedBeforeStartingAnUnsafeRequest() async {
        for address in [
            "http://fixture.invalid/unsafe", "https://id@fixture.invalid/unsafe",
            "https://fixture.invalid/unsafe?key=value", "https://fixture.invalid/unsafe#fragment",
        ] {
            var post = request("unsafe")
            post.url = URL(string: address)
            await #expect(throws: RemoteModelError.invalidAddress) { try await network.send(post) }
        }
        var get = request("unsafe")
        get.httpMethod = "GET"
        await #expect(throws: RemoteModelError.invalidAddress) { try await network.send(get) }
        #expect(ModelFixtureProtocol.visits.withLock { $0["unsafe"] } == nil)
    }

    @Test func rejectsBothDeclaredAndChunkedOversizeResponses() async throws {
        let data = try await network.send(request("boundary"))
        #expect(data.count == 128 * 1024)
        for path in ["declared", "overflow"] {
            await #expect(throws: RemoteModelError.tooLarge) { try await network.send(request(path)) }
        }
        await #expect(throws: RemoteModelError.invalidReply) { try await network.send(request("empty")) }
    }

    @Test func errorsNeverIncludeTheServerBodyOrRetry() async {
        let outcomes: [(String, RemoteModelError)] = [
            ("204", .invalidReply), ("302", .redirect), ("401", .credentials), ("403", .credentials),
            ("404", .notFound), ("408", .timeout), ("429", .quota), ("503", .unavailable),
            ("400", .rejectedRequest), ("413", .rejectedRequest), ("415", .rejectedRequest), ("422", .rejectedRequest),
            ("timeout", .timeout), ("offline", .offline), ("tls", .unavailable), ("challenge", .credentials),
        ]
        for (path, failure) in outcomes {
            let before = ModelFixtureProtocol.visits.withLock { $0[path, default: 0] }
            await #expect(throws: failure) { try await network.send(request(path)) }
            #expect(ModelFixtureProtocol.visits.withLock { $0[path] } == before + 1)
        }
    }

    @Test func neverFollowsRedirectsEvenOnTheSameHost() async {
        for path in ["same", "other"] {
            await #expect(throws: RemoteModelError.redirect) { try await network.send(request(path)) }
        }
        #expect(ModelFixtureProtocol.visits.withLock { $0["followed"] } == nil)
    }

    @Test func cancellationEndsTheActiveTask() async throws {
        let before = ModelFixtureProtocol.visits.withLock { $0["waiting", default: 0] }
        let task = Task { try await network.send(request("waiting")) }
        for _ in 0..<200 {
            if ModelFixtureProtocol.visits.withLock({ $0["waiting", default: 0] > before }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        await #expect(throws: RemoteModelError.cancelled) { try await task.value }
        #expect(ModelFixtureProtocol.visits.withLock { $0["waiting"] } == before + 1)
    }

    @Test func cancellationBeforeSendNeverReachesTheNetwork() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await network.send(request("unstarted"))
        }
        await #expect(throws: RemoteModelError.cancelled) { try await task.value }
        #expect(ModelFixtureProtocol.visits.withLock { $0["unstarted"] } == nil)
    }
}
