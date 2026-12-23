import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct Composer: View {
    @Environment(Workspace.self) private var workspace
    @Bindable var conversation: Conversation
    let onSend: () -> Void
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var photos: [PhotosPickerItem] = []
    @FocusState private var focused: Bool

    var body: some View {
        if !conversation.isWritable {
            Label(conversation.chat?.archived == true ? "已归档的会话只能查看" : "来自 \(conversation.chat?.channel ?? "其他渠道") 的会话只能查看",
                  systemImage: "lock")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
        } else {
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    Menu {
                        Button("照片或视频", systemImage: "photo.on.rectangle") { showPhotos = true }
                        Button("文件", systemImage: "doc") { showFiles = true }
                    } label: {
                        Image(systemName: "plus").font(.title3.weight(.medium)).frame(width: 46, height: 46).contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("添加附件")

                    VStack(alignment: .leading, spacing: 0) {
                        if !conversation.uploads.isEmpty { uploads }
                        HStack(alignment: .bottom, spacing: 6) {
                            TextField("发消息", text: $conversation.draft, axis: .vertical)
                                .lineLimit(1...7)
                                .focused($focused)
                                .padding(.leading, 16).padding(.vertical, 12)
                                .accessibilityIdentifier("composer.text")
                            action.padding(5)
                        }
                    }
                    .glassEffect(.regular, in: .rect(cornerRadius: 23))
                }
            }
            .photosPicker(isPresented: $showPhotos, selection: $photos, maxSelectionCount: 9, matching: .any(of: [.images, .videos]))
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { urls.forEach { conversation.attach(file: $0) } }
                if case .failure(let e) = result { conversation.alert = e.localizedDescription }
            }
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                items.forEach { conversation.attach(photo: $0) }
            }
        }
    }

    @ViewBuilder private var action: some View {
        if conversation.isBusy {
            Button { Task { await conversation.stop() } } label: { icon("stop.fill", Color(.label)) }
                .disabled(conversation.phase == .stopping || conversation.chat == nil)
                .accessibilityLabel("停止生成")
        } else {
            Button {
                conversation.send()
                onSend()
            } label: { icon("arrow.up", .accentColor) }
                .disabled(!conversation.canSend)
                .opacity(conversation.canSend ? 1 : 0.35)
                .accessibilityLabel("发送")
        }
    }

    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: 16, weight: .bold))
            .foregroundStyle(Color(.systemBackground))
            .frame(width: 36, height: 36)
            .background(color, in: .circle)
            .contentShape(.circle)
    }

    private var uploads: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(conversation.uploads) { u in
                    HStack(spacing: 8) {
                        if let d = u.preview, let image = UIImage(data: d) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 8))
                        } else {
                            Image(systemName: u.kind == .video ? "film" : "doc").frame(width: 28, height: 40)
                        }
                        VStack(alignment: .leading) {
                            Text(u.name).lineLimit(1).truncationMode(.middle).font(.caption)
                            switch u.state {
                            case .uploading: Text("上传中…").font(.caption2).foregroundStyle(.secondary)
                            case .ready: Text("已就绪").font(.caption2).foregroundStyle(.secondary)
                            case .failed(let why): Text(why).font(.caption2).foregroundStyle(.red).lineLimit(2)
                            }
                        }
                        .frame(maxWidth: 140, alignment: .leading)
                        Button { conversation.removeUpload(u.id) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 32, height: 40)
                        }
                        .accessibilityLabel("移除 \(u.name)")
                    }
                    .padding(.leading, 6)
                    .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 12))
                }
            }
            .padding(.horizontal, 12).padding(.top, 10)
        }
        .scrollIndicators(.hidden)
    }
}
