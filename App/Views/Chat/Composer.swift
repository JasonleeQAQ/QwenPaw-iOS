import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 平时是一行胶囊；点开后变成两行：上面输入，下面是附件、模型与思考强度、发送。
struct Composer: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var conversation: Conversation
    let onSend: () -> Void
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showModels = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var focused = false
    @State private var showCamera = false
    @State private var showVoiceSetup = false
    @State private var voice = VoiceInput()
    @State private var serverTranscribes = false
    @Environment(\.scenePhase) private var scenePhase

    private var expanded: Bool { focused || showModels || voice.isActive || !conversation.draft.isEmpty || !conversation.uploads.isEmpty }

    var body: some View {
        if !conversation.isWritable {
            Label(conversation.chat?.archived == true ? "已归档的会话只能查看" : "来自 \(conversation.chat?.channel ?? "其他渠道") 的会话只能查看",
                  systemImage: "lock")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if !conversation.uploads.isEmpty { uploads }
                HStack(alignment: .bottom, spacing: 8) {
                    if !expanded { addButton.padding(.vertical, 8) }
                    input.padding(.horizontal, expanded ? 8 : 0).padding(.vertical, expanded ? 0 : 4)
                    if !expanded { micButton.padding(.vertical, 8); action.padding(.vertical, 8) }
                }
                if voice.isActive {
                    voiceBar.padding(.bottom, 8)
                } else if expanded {
                    HStack(spacing: 8) {
                        addButton
                        modelButton
                        Spacer(minLength: 0)
                        micButton
                        action
                    }
                    .padding(.bottom, 8)
                }
            }
            .padding(.horizontal, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 27))
            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: expanded)
            .photosPicker(isPresented: $showPhotos, selection: $photos, maxSelectionCount: 9, matching: .any(of: [.images, .videos]))
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { urls.forEach { conversation.attach(file: $0) } }
                if case .failure(let e) = result { conversation.alert = e.localizedDescription }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker { conversation.attach(camera: $0) }.ignoresSafeArea()
            }
            .sheet(isPresented: $showVoiceSetup) {
                NavigationStack {
                    VoiceSettingsView { showVoiceSetup = false }
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showVoiceSetup = false } } }
                }
            }
            .sensoryFeedback(.impact, trigger: voice.phase == .recording)
            .onChange(of: scenePhase) { _, phase in if phase == .background { voice.finish() } }
            .onDisappear { voice.cancel() }
            .sheet(isPresented: $showModels) { ModelSheet(conversation: conversation) }
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                items.forEach { conversation.attach(photo: $0) }
            }
            .task(id: ThinkingKey(expanded: expanded, chat: conversation.chat?.id, model: workspace.model(for: conversation))) {
                guard expanded, !showModels else { return }
                await conversation.reloadThinking(workspace.api)
            }
        }
    }

    private struct ThinkingKey: Hashable { let expanded: Bool; let chat: String?; let model: ModelSlot? }

    private var input: some View {
        ComposerTextView(text: $conversation.draft, label: "发消息", onFocus: { focused = $0 },
                         onPaste: { $0.forEach { conversation.attach(pasted: $0) } })
            .overlay(alignment: .topLeading) {
                if conversation.draft.isEmpty {
                    Text("发消息").foregroundStyle(.secondary).padding(.vertical, 12)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    private var addButton: some View {
        Menu {
            if CameraPicker.available {
                Button("拍照", systemImage: "camera") {
                    if CameraPicker.denied { conversation.alert = "没有相机权限，请在系统设置的 QwenPaw 里打开“相机”" } else { showCamera = true }
                }
            }
            Button("照片或视频", systemImage: "photo.on.rectangle") { showPhotos = true }
            Button("文件", systemImage: "doc") { showFiles = true }
        } label: {
            Image(systemName: "plus").font(.system(size: 18, weight: .medium)).frame(width: 38, height: 38)
                .background(Color.primary.opacity(0.08), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加附件")
    }

    private var micButton: some View {
        Button {
            Task {
                let api = workspace.api
                if Transcriber.key == nil, !serverTranscribes {
                    do { serverTranscribes = try await api.transcriptionEnabled() } catch {
                        if !error.isCancellation { conversation.alert = error.userMessage }
                        return
                    }
                    guard serverTranscribes else { showVoiceSetup = true; return }
                }
                let target = conversation
                if let why = await voice.start(api: api, deliver: { target.draft = Transcriber.append($0, to: target.draft) }) { conversation.alert = why }
            }
        } label: {
            Image(systemName: "mic").font(.system(size: 18, weight: .medium)).frame(width: 38, height: 38).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("语音输入")
        .accessibilityIdentifier("composer.mic")
    }

    /// 录音、转写和失败时替换底部按钮行，已输入的文字仍然可见。
    private var voiceBar: some View {
        HStack(spacing: 10) {
            Button { voice.cancel() } label: {
                Image(systemName: "xmark").font(.system(size: 16, weight: .medium)).frame(width: 38, height: 38)
                    .background(Color.primary.opacity(0.08), in: .circle).contentShape(.circle)
            }
            .buttonStyle(.plain).accessibilityLabel("取消语音输入")
            switch voice.phase {
            case .recording:
                Circle().fill(.red).frame(width: 10, height: 10).scaleEffect(1 + (reduceMotion ? 0 : voice.level * 0.8))
                    .animation(.linear(duration: 0.1), value: voice.level).accessibilityHidden(true)
                Text("正在录音 \(Duration.seconds(voice.elapsed).formatted(.time(pattern: .minuteSecond)))").monospacedDigit()
            case .starting:
                ProgressView().controlSize(.small)
                Text("正在打开麦克风…")
            case .transcribing:
                ProgressView().controlSize(.small)
                Text("正在转写…")
            case .failed(let why):
                Text(why).foregroundStyle(.red).lineLimit(3)
            case .idle: EmptyView()
            }
            Spacer(minLength: 0)
            if voice.phase == .recording {
                Button { voice.finish() } label: { icon("checkmark", .accentColor) }.accessibilityLabel("完成录音")
            } else if case .failed = voice.phase {
                Button("重试") { voice.transcribe() }.font(.subheadline.bold()).frame(minHeight: 38)
            }
        }
        .font(.subheadline)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var modelButton: some View {
        let slot = workspace.model(for: conversation)
        let effort = conversation.effort
        return Button { showModels = true } label: {
            HStack(spacing: 5) {
                Text(slot.map { String($0.model.split(separator: "/").last ?? "") } ?? "选择模型").truncationMode(.middle)
                if let effort { Text(effort).foregroundStyle(.secondary).layoutPriority(1) }
            }
            .font(.subheadline).lineLimit(1)
            .padding(.horizontal, 14).frame(height: 38)
            .background(Color.primary.opacity(0.08), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel("模型与思考强度")
        .accessibilityValue([slot?.model, effort].compactMap { $0 }.joined(separator: "，"))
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
            .frame(width: 38, height: 38)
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
            .padding(.horizontal, 4).padding(.top, 10)
        }
        .scrollIndicators(.hidden)
    }
}
