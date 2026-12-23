import SwiftUI

struct ApprovalCard: View {
    @Environment(Workspace.self) private var workspace
    let approval: PendingApproval
    var remaining = 0
    @State private var busy = false
    @State private var showParams = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label(approval.toolName, systemImage: "hand.raised.fill").font(.headline).lineLimit(2)
                Spacer(minLength: 8)
                countdown
            }
            if !approval.severity.isEmpty {
                Text("风险：\(severity.0)").font(.caption.bold()).foregroundStyle(severity.1)
            }
            if !approval.summary.isEmpty { Text(approval.summary).font(.subheadline).lineLimit(4) }
            if !approval.params.isEmpty {
                Button { showParams.toggle() } label: {
                    Text(showParams ? "收起参数" : "查看参数").font(.caption).frame(minHeight: 28)
                }
                if showParams {
                    ScrollView {
                        Text(approval.params).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
            .disabled(busy)
            if remaining > 0 { Text("还有 \(remaining) 项等待审批").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.orange.opacity(0.5)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("工具审批")
    }

    @ViewBuilder private var buttons: some View {
        Button("拒绝", role: .destructive) { act(false, .once) }.buttonStyle(.bordered)
        Button("仅本次批准") { act(true, .once) }.buttonStyle(.borderedProminent)
        Menu("更多") {
            Section("会留下长期规则") {
                Button("始终允许此目标" + (approval.exactTarget.map { "：\($0.prefix(60))" } ?? "")) { act(true, .exact) }
                if let similar = approval.similarTarget {
                    Button("始终允许同类：\(similar.prefix(60))") { act(true, .similar) }
                }
            }
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var countdown: some View {
        if let end = approval.expiresAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, Int(end.timeIntervalSince(context.date).rounded(.up)))
                Text(left == 0 ? "已过期" : String(format: "%d:%02d", left / 60, left % 60))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(left < 30 ? .red : .secondary)
                    .accessibilityLabel("剩余 \(left) 秒")
            }
        }
    }

    private var severity: (String, Color) {
        switch approval.severity.uppercased() {
        case "CRITICAL": ("严重", .red)
        case "HIGH": ("高", .red)
        case "MEDIUM": ("中", .orange)
        case "LOW": ("低", .secondary)
        case "INFO", "SAFE": ("提示", .secondary)
        default: (approval.severity, .secondary)
        }
    }

    private func act(_ approve: Bool, _ scope: ApprovalScope) {
        busy = true
        Task { await workspace.resolve(approval, approve: approve, scope: scope); busy = false }
    }
}
