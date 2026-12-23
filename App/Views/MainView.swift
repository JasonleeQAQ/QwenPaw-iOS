import SwiftUI

struct MainView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawerOpen = false
    @State private var showSettings = false
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        @Bindable var workspace = workspace
        GeometryReader { geo in
            let width = min(geo.size.width * 0.88, 400)
            // 聊天页整体右移露出下层侧边栏；横屏时还要让过左侧安全区。
            let full = width + geo.safeAreaInsets.leading
            let offset = max(0, min(full, (drawerOpen ? full : 0) + drag))
            let shape = RoundedRectangle(cornerRadius: offset > 0 ? 48 : 0, style: .continuous)
            ZStack(alignment: .leading) {
                Color.canvas.ignoresSafeArea()

                SidebarView(close: { setDrawer(false) }, openSettings: { showSettings = true })
                    .frame(width: width)
                    .offset(x: (offset - full) * 0.25)
                    .opacity(offset > 0 ? 1 : 0)
                    .simultaneousGesture(dragGesture(width: width), isEnabled: drawerOpen)
                    .accessibilityHidden(!drawerOpen)
                    .accessibilityAction(.escape) { setDrawer(false) }
                    .disabled(!drawerOpen)

                chat
                    .accessibilityHidden(drawerOpen)
                    .overlay {
                        Color.black.opacity(0.18 * offset / full).ignoresSafeArea()
                            .allowsHitTesting(drawerOpen)
                            .onTapGesture { setDrawer(false) }
                            .gesture(dragGesture(width: width))
                            .accessibilityHidden(true)
                    }
                    .mask { shape.ignoresSafeArea() }
                    .overlay { shape.strokeBorder(Color.primary.opacity(offset > 0 ? 0.14 : 0), lineWidth: 1).ignoresSafeArea().allowsHitTesting(false) }
                    .offset(x: offset)

                // 左缘滑动热区；侧边栏打开后由遮罩接管手势。
                if !drawerOpen {
                    Color.clear.frame(width: 18).contentShape(.rect)
                        .gesture(dragGesture(width: width))
                        .accessibilityHidden(true)
                }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .alert("操作失败", isPresented: .init(get: { workspace.alert != nil }, set: { if !$0 { workspace.alert = nil } })) {
            Button("好") {}
        } message: { Text(workspace.alert ?? "") }
        .task { await workspace.load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { workspace.sceneChanged(active: true) }
            if phase == .background { workspace.sceneChanged(active: false) }
        }
    }

    private var chat: some View {
        NavigationStack {
            if let c = workspace.current {
                ChatScreen(conversation: c, openDrawer: { setDrawer(true) }).id(c.id)
            } else if let error = workspace.listError {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: {
                    Button("重试") { Task { await workspace.load() } }.buttonStyle(.glassProminent)
                }
            } else {
                ProgressView("正在加载…")
            }
        }
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($drag) { v, state, _ in
                if abs(v.translation.width) > abs(v.translation.height) || state != 0 { state = v.translation.width }
            }
            .onEnded { v in
                guard abs(v.translation.width) > abs(v.translation.height) else { return }
                let predicted = v.predictedEndTranslation.width
                if predicted > width * 0.35 { setDrawer(true) } else if predicted < -width * 0.35 { setDrawer(false) }
            }
    }

    private func setDrawer(_ open: Bool) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { drawerOpen = open }
        if open { Task { await workspace.refreshChats() } }
    }
}
