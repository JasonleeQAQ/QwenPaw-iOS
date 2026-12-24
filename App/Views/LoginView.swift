import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var app
    @State private var server = Preferences.serverAddress
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
    @FocusState private var focus: Field?

    private enum Field { case server, username, password }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    Image(systemName: "pawprint.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("QwenPaw").font(.largeTitle.bold())
                    Text("登录到你的服务器").foregroundStyle(.secondary)
                }
                .padding(.top, 48)

                VStack(spacing: 0) {
                    row("服务器") {
                        TextField("https://example.com", text: $server)
                            .keyboardType(.URL).textContentType(.URL)
                            .focused($focus, equals: .server)
                            .submitLabel(.next).onSubmit { focus = .username }
                    }
                    Divider().padding(.leading, 16)
                    row("用户名") {
                        TextField("必填", text: $username)
                            .textContentType(.username).keyboardType(.asciiCapable)
                            .focused($focus, equals: .username)
                            .submitLabel(.next).onSubmit { focus = .password }
                    }
                    Divider().padding(.leading, 16)
                    row("密码") {
                        SecureField("必填", text: $password)
                            .textContentType(.password)
                            .focused($focus, equals: .password)
                            .submitLabel(.go).onSubmit(submit)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))

                if let message = error ?? app.loginNotice {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.red)
                        .accessibilityIdentifier("login.error")
                }

                Button(action: submit) {
                    HStack {
                        if busy { ProgressView().tint(.white) }
                        Text(busy ? "正在登录" : "登录").fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(busy || username.isEmpty || password.isEmpty || server.isEmpty)
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func row(_ title: String, @ViewBuilder field: () -> some View) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(title).frame(width: 64, alignment: .leading)
                field().frame(minWidth: 180)
            }
            VStack(alignment: .leading) { Text(title); field() }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .accessibilityElement(children: .contain)
    }

    private func submit() {
        guard !busy, !username.isEmpty, !password.isEmpty else { return }
        focus = nil
        busy = true
        error = nil
        app.loginNotice = nil
        Task {
            defer { busy = false }
            do {
                try await app.login(server: server, username: username, password: password)
                password = ""
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
