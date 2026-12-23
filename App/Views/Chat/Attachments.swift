import ImageIO
import QuickLook
import SwiftUI

/// 带 Token 读取服务器文件；`AsyncImage` 无法附加鉴权头。
@MainActor
enum MediaLoader {
    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.totalCostLimit = 80 << 20; return c }()

    static func data(_ url: String, api: APIClient) async throws -> Data {
        if url.hasPrefix("data:") {
            guard let comma = url.firstIndex(of: ","), let d = Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters)
            else { throw APIError.badResponse }
            return d
        }
        guard let path = PathCoding.previewPath(for: url) else { throw APIError.message("不支持的文件地址") }
        return try await api.file(path)
    }

    static func image(_ url: String, maxPixel: Int, api: APIClient) async throws -> UIImage {
        let key = "\(maxPixel)|\(url)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let data = try await data(url, api: api)
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                           kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options).map { UIImage(cgImage: $0) }
        }.value
        guard let image else { throw APIError.message("图片无法显示") }
        cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        return image
    }
}

struct AttachmentsView: View {
    let files: [Attachment]
    let alignment: HorizontalAlignment
    var body: some View {
        VStack(alignment: alignment, spacing: 8) {
            ForEach(Array(files.enumerated()), id: \.offset) { _, f in
                if f.kind == .image { ServerImage(attachment: f) } else { FileChip(attachment: f) }
            }
        }
    }
}

private struct ServerImage: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.openImage) private var openImage
    let attachment: Attachment
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Group {
            if let image {
                Button { openImage(attachment) } label: {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxWidth: 260, maxHeight: 300, alignment: .leading)
                        .clipShape(.rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("图片 \(attachment.name)，点按查看大图")
            } else if failed {
                Button { failed = false; retry += 1 } label: { Label("图片加载失败，点按重试", systemImage: "photo.badge.exclamationmark").font(.footnote) }
            } else {
                RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)).frame(width: 200, height: 150)
                    .overlay { ProgressView() }
            }
        }
        .task(id: retry) {
            guard image == nil else { return }
            do { image = try await MediaLoader.image(attachment.url, maxPixel: 900, api: workspace.api) }
            catch { if !error.isCancellation { failed = true } }
        }
    }
}

private struct FileChip: View {
    @Environment(Workspace.self) private var workspace
    let attachment: Attachment
    @State private var preview: URL?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open() } label: {
                HStack(spacing: 10) {
                    if busy { ProgressView().controlSize(.small) } else { Image(systemName: symbol).foregroundStyle(.tint) }
                    Text(attachment.name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
            }
            .buttonStyle(.plain).disabled(busy)
            .accessibilityLabel("文件 \(attachment.name)，点按预览")
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in
            if new == nil, let old { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
        }
    }

    private var symbol: String {
        switch attachment.kind { case .video: "film"; case .audio: "waveform"; default: "doc" }
    }

    private func open() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let data = try await MediaLoader.data(attachment.url, api: workspace.api)
                let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let name = attachment.name.replacingOccurrences(of: "/", with: "_")
                let url = dir.appending(path: name.isEmpty || name.hasPrefix(".") ? "文件" + name : name)
                try data.write(to: url, options: .completeFileProtection)
                preview = url
            } catch { if !error.isCancellation { self.error = error.userMessage } }
        }
    }
}

struct ImageViewer: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    let attachment: Attachment
    @State private var image: UIImage?
    @State private var error: String?
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var pan: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .scaleEffect(scale * pinch)
                    .offset(x: offset.width + pan.width, y: offset.height + pan.height)
                    .gesture(
                        MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }
                            .onEnded { v in
                                scale = min(max(scale * v.magnification, 1), 6)
                                if scale == 1 { offset = .zero }
                            }
                            .simultaneously(with: DragGesture().updating($pan) { v, s, _ in s = v.translation }
                                .onEnded { v in
                                    if scale > 1 { offset.width += v.translation.width; offset.height += v.translation.height }
                                    else if v.translation.height > 120 { dismiss() }
                                })
                    )
                    .onTapGesture(count: 2) { withAnimation { scale = scale > 1 ? 1 : 2.5; offset = .zero } }
                    .accessibilityLabel("图片 \(attachment.name)")
            } else if let error { Text(error).foregroundStyle(.white) } else { ProgressView().tint(.white) }
        }
        // 按钮留在安全区内：竖屏避开顶部灵动岛，横屏避开侧边。
        .overlay(alignment: .topTrailing) {
            HStack {
                if let image {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview(attachment.name)) { Image(systemName: "square.and.arrow.up").frame(width: 30, height: 30) }
                        .accessibilityLabel("分享")
                }
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 30, height: 30) }
                    .accessibilityLabel("关闭")
            }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .padding(12)
        }
        .environment(\.colorScheme, .dark)
        .task {
            do { image = try await MediaLoader.image(attachment.url, maxPixel: 4000, api: workspace.api) }
            catch { self.error = error.userMessage }
        }
    }
}
