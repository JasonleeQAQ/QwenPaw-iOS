import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Button("退出登录") { Task { await app.logout() } }
    }
}
