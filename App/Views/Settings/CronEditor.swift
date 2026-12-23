import SwiftUI

struct CronEditor: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    let agent: String
    let job: CronJob
    let saved: () async -> Void
    private let original: CronDraft
    @State private var draft: CronDraft
    @State private var saving = false
    @State private var error: String?

    init(agent: String, job: CronJob, saved: @escaping () async -> Void) {
        self.agent = agent
        self.job = job
        self.saved = saved
        original = CronDraft(job.raw)
        _draft = State(initialValue: original)
    }

    var body: some View {
        Form {
            Section("名称") { TextField("任务名称", text: $draft.name).accessibilityIdentifier("cron.name") }
            Section {
                if draft.content == nil {
                    Text("这个任务的内容包含附件或多条消息，请在网页端修改。").foregroundStyle(.secondary)
                } else {
                    TextField("要智能体做什么", text: .init(get: { draft.content ?? "" }, set: { draft.content = $0 }), axis: .vertical)
                        .lineLimit(3...14)
                        .accessibilityIdentifier("cron.content")
                }
            } header: { Text(job.raw["task_type"]?.string == "text" ? "发送的文字" : "交给智能体的内容") }
            Section {
                Picker("频率", selection: $draft.mode) { ForEach(CronDraft.Mode.allCases) { Text($0.title).tag($0) } }
                switch draft.mode {
                case .minutes:
                    Picker("间隔", selection: $draft.interval) { ForEach(CronDraft.intervals, id: \.self) { Text("\($0) 分钟").tag($0) } }
                case .hourly: EmptyView()
                case .daily: clock
                case .weekly: weekdays; clock
                case .monthly:
                    Picker("日期", selection: $draft.monthDay) { ForEach(1...31, id: \.self) { Text("\($0) 日").tag($0) } }
                    clock
                case .once:
                    DatePicker("时间", selection: $draft.runAt).environment(\.timeZone, CronDraft.gmtZone)
                case .custom:
                    TextField("分 时 日 月 周", text: $draft.cron)
                        .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                NavigationLink { TimeZonePicker(selection: $draft.timezone) } label: { LabeledContent("时区", value: draft.timezone) }
            } header: { Text("执行时间") } footer: {
                if let p = draft.problem { Text(p).foregroundStyle(.red) } else { Text("\(draft.summary)（\(draft.timezone)）") }
            }
        }
        .navigationTitle("编辑任务").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving { ProgressView() } else {
                    Button("保存", action: save).disabled(draft == original || draft.problem != nil)
                }
            }
        }
        .alert("保存失败", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") {} } message: { Text(error ?? "") }
    }

    private var clock: some View {
        DatePicker("时间", selection: $draft.time, displayedComponents: .hourAndMinute).environment(\.timeZone, CronDraft.gmtZone)
    }

    private var weekdays: some View {
        HStack(spacing: 4) {
            ForEach(CronDraft.days, id: \.0) { id, title in
                let on = draft.weekdays.contains(id)
                Button { if on { draft.weekdays.remove(id) } else { draft.weekdays.insert(id) } } label: {
                    Text(title.dropFirst()).frame(maxWidth: .infinity, minHeight: 38)
                        .background(on ? Color.accentColor : Color.primary.opacity(0.08), in: .circle)
                        .foregroundStyle(on ? Color(.systemBackground) : Color.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await workspace.api.updateCron(agent: agent, job: job.id, from: original, to: draft)
                await saved()
                dismiss()
            } catch { self.error = error.userMessage }
        }
    }
}

private struct TimeZonePicker: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String
    @State private var search = ""

    private var zones: [String] {
        let all = [selection, TimeZone.current.identifier, "UTC"] + TimeZone.knownTimeZoneIdentifiers
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted && (search.isEmpty || $0.localizedCaseInsensitiveContains(search.replacingOccurrences(of: " ", with: "_"))) }
    }

    var body: some View {
        List(zones, id: \.self) { z in
            Button { selection = z; dismiss() } label: {
                HStack {
                    Text(z)
                    Spacer()
                    if z == selection { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索时区，如 London")
        .navigationTitle("时区").navigationBarTitleDisplayMode(.inline)
    }
}
