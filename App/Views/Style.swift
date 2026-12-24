import SwiftUI

extension Color {
    /// 聊天页和侧边栏共用的底色：深色下是深灰而不是纯黑。
    static let canvas = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.098, alpha: 1) : UIColor(white: 0.985, alpha: 1) })
}

/// 悬浮底栏后面的过渡层：内容越靠下越模糊、越接近底色，没有硬边。
struct BottomFade: View {
    /// 在底栏上方额外延伸的过渡高度。
    static let rise: CGFloat = 36

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
                .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.5)], startPoint: .top, endPoint: .bottom) }
            LinearGradient(stops: [.init(color: .canvas.opacity(0), location: 0), .init(color: .canvas.opacity(0.55), location: 0.2),
                                   .init(color: .canvas.opacity(0.85), location: 0.45), .init(color: .canvas.opacity(0.97), location: 0.8)], startPoint: .top, endPoint: .bottom)
        }
        .padding(.top, -Self.rise)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum Greeting {
    static func text(hour: Int, name: String) -> String {
        let hello = switch hour {
        case 5..<11: "早上好"
        case 11..<13: "中午好"
        case 13..<18: "下午好"
        default: "晚上好"
        }
        return name.isEmpty ? hello : hello + "，" + name
    }
}

/// 上长下短的两道杠。
struct MenuIcon: View {
    // 导航栏会把自绘形状压淡，模板图片才跟其他按钮同色。
    private static let image = UIGraphicsImageRenderer(size: .init(width: 20, height: 12)).image { _ in
        for (y, w) in [(0.0, 20.0), (10.0, 12.0)] {
            UIBezierPath(roundedRect: .init(x: 0, y: y, width: w, height: 2), cornerRadius: 1).fill()
        }
    }.withRenderingMode(.alwaysTemplate)

    var body: some View { Image(uiImage: Self.image).frame(width: 24, height: 24) }
}
