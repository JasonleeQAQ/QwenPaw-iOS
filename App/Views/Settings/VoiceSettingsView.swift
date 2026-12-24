import SwiftUI

struct VoiceSettingsView: View {
    @Environment(Workspace.self) private var workspace
    var saved: () -> Void = {}
    @State private var server: String?
    @State private var hasKey = Transcriber.key != nil
    @State private var key = ""
    @State private var model = Preferences.asrModel
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("服务器转写", value: server ?? "…")
            } footer: {
                Text(hasKey ? "已填写下面的 API Key，优先直连硅基流动。"
                    : "由 QwenPaw 服务器转写，手机不需要密钥。没有开启时，请在网页端的“语音转写”里设置。")
            }
            Section {
                if hasKey {
                    LabeledContent("API Key", value: "已保存")
                    Button("清除 API Key", role: .destructive) { Transcriber.clearKey(); hasKey = false }
                } else {
                    SecureField("硅基流动 API Key", text: $key).textContentType(.none).accessibilityIdentifier("voice.key")
                    Button("保存") {
                        if Transcriber.setKey(key.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            key = ""; error = nil; hasKey = true
                            saved()
                        } else { error = "无法写入钥匙串，请重试" }
                    }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: { Text("直连硅基流动（可选）") } footer: {
                if let error { Text(error).foregroundStyle(.red) }
                else { Text("不想经过服务器时，可以填自己的 API Key，只存在本机钥匙串。录音会直接发给硅基流动。") }
            }
            if hasKey { Section("转写模型") {
                Picker("转写模型", selection: $model) {
                    ForEach(Transcriber.models) { m in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.id.split(separator: "/").last ?? "")
                            Text(m.note).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(m.id)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
            } }
        }
        .navigationTitle("语音输入").navigationBarTitleDisplayMode(.inline)
        .task {
            do { server = try await workspace.api.transcriptionEnabled() ? "已开启" : "未开启" } catch {
                if !error.isCancellation { server = "读取失败" }
            }
        }
        .onChange(of: model) { _, m in Preferences.asrModel = m }
    }
}
