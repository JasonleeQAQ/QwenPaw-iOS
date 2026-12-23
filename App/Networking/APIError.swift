import Foundation

enum APIError: Error, Equatable, LocalizedError {
    case invalidServer
    case unauthorized(String?)
    case locked
    case rateLimited
    case conflict(String?)
    case notFound
    case http(Int, String?)
    case badResponse
    case network(URLError.Code)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .invalidServer: "服务器地址无效，请填写 https 地址"
        case .unauthorized: "登录已失效，请重新登录"
        case .locked: "账号或当前网络已被临时锁定，请稍后再试"
        case .rateLimited: "请求过于频繁，请稍后再试"
        case .conflict(let d): d ?? "操作冲突，请刷新后重试"
        case .notFound: "内容不存在或已被删除"
        case .http(413, _): "文件超过服务器允许的大小"
        case .http(let code, let d): d.map { "\($0)（\(code)）" } ?? "服务器返回错误 \(code)"
        case .badResponse: "服务器返回了无法识别的内容"
        case .network(let code):
            switch code {
            case .notConnectedToInternet, .dataNotAllowed: "网络未连接"
            case .timedOut: "连接超时"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: "无法连接到服务器"
            case .networkConnectionLost: "网络连接中断"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot: "服务器证书校验失败"
            default: "网络请求失败（\(code.rawValue)）"
            }
        case .message(let m): m
        }
    }

    /// 请求是否可能已送达服务端但客户端没收到结果。
    var isAmbiguous: Bool {
        switch self {
        case .network(let code):
            ![.notConnectedToInternet, .dataNotAllowed, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
              .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
              .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot].contains(code)
        case .http(let code, _): code >= 500
        case .badResponse: true
        default: false
        }
    }
}

extension Error {
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled || (self as? APIError) == .network(.cancelled)
    }
    var userMessage: String {
        (self as? APIError)?.errorDescription ?? (self as? URLError).map { APIError.network($0.code).errorDescription ?? "" }
            ?? localizedDescription
    }
}
