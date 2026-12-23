import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case launching, loggedOut, offline(String), loggedIn }

    private(set) var phase: Phase = .launching
    private(set) var username = ""
    private(set) var workspace: Workspace?
    var loginNotice: String?

    var serverAddress: String { Preferences.serverAddress }

    func start() async {
        guard phase == .launching || isOffline else { return }
        phase = .launching
        guard let server = PathCoding.normalizeServer(Preferences.serverAddress),
              let token = TokenStore.load(for: server) else {
            phase = .loggedOut
            return
        }
        let api = makeClient(server: server, token: token)
        do {
            username = try await api.verify()
            enter(api)
        } catch APIError.unauthorized {
            TokenStore.delete(for: server)
            phase = .loggedOut
            loginNotice = "登录已失效，请重新登录"
        } catch {
            phase = .offline(error.userMessage)
        }
    }

    /// 连不上时回到登录页改地址。旧 Token 留在钥匙串，恢复后重开 App 仍可用。
    func changeServer() {
        if isOffline { phase = .loggedOut }
    }

    private var isOffline: Bool { if case .offline = phase { true } else { false } }

    func login(server address: String, username: String, password: String) async throws {
        guard let server = PathCoding.normalizeServer(address) else { throw APIError.invalidServer }
        let api = makeClient(server: server, token: nil)
        do {
            let token = try await api.login(username: username, password: password)
            guard TokenStore.save(token, for: server) else { throw APIError.message("无法写入钥匙串，请重试") }
        } catch APIError.unauthorized {
            throw APIError.message("用户名或密码错误")
        }
        Preferences.serverAddress = server.absoluteString
        self.username = username
        loginNotice = nil
        enter(api)
    }

    func logout() async {
        guard let api = workspace?.api else { return }
        // 先吊销；断网时也要保证本机退出。
        try? await api.revokeToken()
        endSession(notice: nil)
    }

    private func makeClient(server: URL, token: String?) -> APIClient {
        let id = UUID()
        clientID = id
        return APIClient(server: server, token: token) { [weak self] in
            Task { @MainActor in
                guard let self, self.clientID == id, self.phase == .loggedIn else { return }
                self.endSession(notice: "登录已失效，请重新登录")
            }
        }
    }
    @ObservationIgnored private var clientID = UUID()

    private func enter(_ api: APIClient) {
        workspace = Workspace(api: api)
        phase = .loggedIn
    }

    private func endSession(notice: String?) {
        if let api = workspace?.api {
            TokenStore.delete(for: api.server)
            Task { await api.invalidate() }
        }
        workspace?.shutdown()
        workspace = nil
        username = ""
        loginNotice = notice
        phase = .loggedOut
    }
}
