import Foundation

enum PathCoding {
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func segment(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// 服务端文件地址 → `/api/files/preview/...` 的编码路径；不是服务器文件时返回 nil。
    /// 预览接口在框架解码之后又 `unquote` 一次，所以磁盘路径里的 `%` 要多编码一层；
    /// `file://` 地址本身已编码过一层，不再追加。
    static func previewPath(for raw: String) -> String? {
        var path = raw
        let isFileURL = raw.hasPrefix("file://")
        if isFileURL { path.removeFirst("file://".count) }
        guard path.hasPrefix("/"), !path.hasPrefix("//") else { return nil }
        path.removeFirst()
        if !isFileURL { path = path.replacingOccurrences(of: "%", with: "%25") }
        guard !path.isEmpty else { return nil }
        return "/api/files/preview/" + path.split(separator: "/", omittingEmptySubsequences: false)
            .map { segment(String($0)) }.joined(separator: "/")
    }

    static func normalizeServer(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        guard let c = URLComponents(string: s), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil else { return nil }
        let scheme = c.scheme?.lowercased()
        var allowed = scheme == "https"
        #if DEBUG
        // 仅调试构建允许连本机模拟服务器。
        if scheme == "http", ["localhost", "127.0.0.1"].contains(host) { allowed = true }
        #endif
        guard allowed else { return nil }
        var out = URLComponents()
        out.scheme = scheme
        out.host = host.lowercased()
        out.port = c.port
        return out.url
    }
}

/// 拦截跨主机重定向，避免 Token 被带到别的站点。
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let from = task.originalRequest?.url, let to = request.url,
              from.host == to.host, from.scheme == to.scheme, from.port == to.port else { return nil }
        return request
    }
}

actor APIClient {
    nonisolated let server: URL
    private var token: String?
    private let session: URLSession
    private let onUnauthorized: @Sendable () -> Void

    init(server: URL, token: String?, onUnauthorized: @escaping @Sendable () -> Void) {
        self.server = server
        self.token = token
        self.onUnauthorized = onUnauthorized
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 24 * 3600
        c.httpMaximumConnectionsPerHost = 12
        c.urlCache = nil
        c.httpCookieStorage = nil
        session = URLSession(configuration: c, delegate: RedirectGuard(), delegateQueue: nil)
    }

    func setToken(_ value: String?) { token = value }
    func invalidate() { token = nil; session.invalidateAndCancel() }

    /// `path` 必须已完成百分号编码。
    func makeRequest(_ method: String, _ path: String, query: [String: String] = [:], timeout: TimeInterval = 30)
        throws -> URLRequest {
        guard var c = URLComponents(url: server, resolvingAgainstBaseURL: false) else { throw APIError.invalidServer }
        c.percentEncodedPath = path
        if !query.isEmpty {
            c.percentEncodedQuery = query.sorted { $0.key < $1.key }
                .map { PathCoding.segment($0.key) + "=" + PathCoding.segment($0.value) }.joined(separator: "&")
        }
        guard let url = c.url else { throw APIError.invalidServer }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func check(_ response: URLResponse, body: Data, sentToken: Bool) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        guard !(200..<300).contains(http.statusCode) else { return }
        let json = try? JSONValue.parse(body)
        let detail = json?["detail"]?.string ?? json?["message"]?.string ?? json?["error"]?.string
        switch http.statusCode {
        case 401:
            if sentToken { onUnauthorized() }
            throw APIError.unauthorized(detail)
        case 404: throw APIError.notFound
        case 409: throw APIError.conflict(detail)
        case 423: throw APIError.locked
        case 429: throw APIError.rateLimited
        default: throw APIError.http(http.statusCode, detail)
        }
    }

    func perform(_ request: URLRequest) async throws -> Data {
        let hasToken = request.value(forHTTPHeaderField: "Authorization") != nil
        do {
            let (data, response) = try await session.data(for: request)
            try check(response, body: data, sentToken: hasToken && isCurrent(request))
            return data
        } catch let e as URLError {
            throw APIError.network(e.code)
        }
    }

    /// 旧 Token 的迟到 401 不应把新登录踢下线。
    private func isCurrent(_ request: URLRequest) -> Bool {
        guard let token else { return false }
        return request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)"
    }

    @discardableResult
    func send(_ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil,
              timeout: TimeInterval = 30) async throws -> JSONValue {
        var r = try makeRequest(method, path, query: query, timeout: timeout)
        if let body {
            r.httpBody = try body.data()
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data = try await perform(r)
        if data.isEmpty { return .null }
        guard let json = try? JSONValue.parse(data) else { throw APIError.badResponse }
        return json
    }

    /// 打开 SSE 流。返回前已确认 HTTP 状态为 2xx。
    func openStream(_ path: String, query: [String: String] = [:], body: JSONValue) async throws -> URLSession.AsyncBytes {
        var r = try makeRequest("POST", path, query: query, timeout: 600)
        r.httpBody = try body.data()
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: r)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                var body = Data()
                for try await b in bytes {
                    body.append(b)
                    if body.count >= 65536 { break }
                }
                try check(response, body: body, sentToken: isCurrent(r))
            }
            return bytes
        } catch let e as URLError {
            throw APIError.network(e.code)
        }
    }
}
