import Foundation

extension APIClient {
    func version() async throws -> String? { try await send("GET", "/api/version", timeout: 15)["version"]?.string }

    func authEnabled() async throws -> Bool { try await send("GET", "/api/auth/status", timeout: 15)["enabled"]?.bool ?? true }

    func login(username: String, password: String) async throws -> String {
        let r = try await send("POST", "/api/auth/login", body: [
            "username": .string(username), "password": .string(password), "expires_in": 2_592_000,
        ])
        guard let token = r["token"]?.string else { throw APIError.badResponse }
        setToken(token.isEmpty ? nil : token)
        return token
    }

    func verify() async throws -> String {
        let r = try await send("GET", "/api/auth/verify", timeout: 15)
        return r["username"]?.string ?? ""
    }

    func revokeToken() async throws { try await send("POST", "/api/auth/revoke-token", body: [:], timeout: 10) }
}
