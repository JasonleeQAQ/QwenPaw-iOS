import SwiftUI

struct VoiceSettingsView: View {
    var saved: () -> Void = {}
    @State private var hasKey = Transcriber.key != nil
    @State private var key = ""
    @State private var model = Preferences.asrModel
    @State private var error: String?

    var body: some View {
        Form {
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
            } header: { Text("硅基流动") } footer: {
                if let error { Text(error).foregroundStyle(.red) }
                else { Text("在硅基流动控制台创建 API Key 后填到这里，只存在本机钥匙串。录音会直接发给硅基流动转成文字，不经过你的 QwenPaw 服务器。") }
            }
            Section("转写模型") {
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
            }
        }
        .navigationTitle("语音输入").navigationBarTitleDisplayMode(.inline)
        .onChange(of: model) { _, m in Preferences.asrModel = m }
    }
}
