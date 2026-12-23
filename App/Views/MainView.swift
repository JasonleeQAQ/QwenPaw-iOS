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
            let width = min(geo.size.width * 0.86, 380)
            // 抽屉背景延伸到屏幕边缘，因此收起时要多移出一段左侧安全区。
            let hidden = -(width + geo.safeAreaInsets.leading)
            let offset = min(0, max(hidden, (drawerOpen ? 0 : hidden) + drag))
            ZStack(alignment: .leading) {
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
                .accessibilityHidden(drawerOpen)

                // 左缘滑动热区；抽屉打开后由遮罩接管手势。
                if !drawerOpen {
                    Color.clear.frame(width: 18).contentShape(.rect)
                        .gesture(dragGesture(width: width))
                        .accessibilityHidden(true)
                }

                Color.black.opacity(0.35 * (1 - offset / hidden))
                    .ignoresSafeArea()
                    .allowsHitTesting(drawerOpen)
                    .onTapGesture { setDrawer(false) }
                    .gesture(dragGesture(width: width))
                    .accessibilityHidden(true)

                SidebarView(close: { setDrawer(false) }, openSettings: { showSettings = true })
                    .frame(width: width)
                    .background(Color(.systemBackground).ignoresSafeArea())
                    .offset(x: offset)
                    .simultaneousGesture(dragGesture(width: width), isEnabled: drawerOpen)
                    .accessibilityHidden(!drawerOpen)
                    .accessibilityAction(.escape) { setDrawer(false) }
                    .disabled(!drawerOpen)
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
