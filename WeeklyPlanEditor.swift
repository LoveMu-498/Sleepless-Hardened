import AppKit
import SwiftUI

struct WeeklyRuleDraft {
    enum Kind: String, CaseIterable {
        case point = "单点关闭"
        case interval = "通勤时段"
    }

    let originalID: String?
    var name: String
    var days: Set<Int>
    var kind: Kind
    var start: Int
    var end: Int

    init(name: String) {
        originalID = nil
        self.name = name
        days = [1, 2, 3, 4, 5]
        kind = .point
        start = 18 * 60
        end = 19 * 60
    }

    init(rule: WeeklyRule) {
        originalID = rule.id
        name = rule.id
        days = Set(rule.days)
        kind = rule.at == nil ? .interval : .point
        start = Self.minute(rule.at ?? rule.start, fallback: 18 * 60)
        end = Self.minute(rule.end, fallback: (start + 60) % 1440)
    }

    private static func minute(_ text: String?, fallback: Int) -> Int {
        text.flatMap { try? WeeklyRule.minutes($0) } ?? fallback
    }

    func asRule() -> WeeklyRule {
        let startTime = String(format: "%02d:%02d", start / 60, start % 60)
        let endTime = String(format: "%02d:%02d", end / 60, end % 60)
        return WeeklyRule(id: name, days: days.sorted(), at: kind == .point ? startTime : nil,
                          start: kind == .interval ? startTime : nil, end: kind == .interval ? endTime : nil)
    }
}

@MainActor
final class WeeklyPlanEditorModel: ObservableObject {
    @Published var config = ScheduleConfig()
    @Published var json = ""
    @Published var isJSON = false
    @Published var draft: WeeklyRuleDraft?
    @Published var error: String?
    private var jsonConfig: ScheduleConfig?

    func load(_ data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ScheduleError("每周计划文件不是 UTF-8 文本")
        }
        json = text
        jsonConfig = nil
        draft = nil
        showForm()
        if jsonConfig == nil { isJSON = true }
    }

    func showForm() {
        do {
            let decoded = try ScheduleConfig.decode(Data(json.utf8))
            config = decoded
            jsonConfig = decoded
            isJSON = false
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func showJSON() {
        do {
            json = String(decoding: try dataToSave(), as: UTF8.self)
            jsonConfig = config
            isJSON = true
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func dataToSave() throws -> Data {
        if isJSON || config == jsonConfig { return Data(json.utf8) }
        return try config.encoded()
    }

    func add() {
        let ids = Set(config.rules.map(\.id))
        let index = (1...(ids.count + 1)).first { !ids.contains("计划 \($0)") } ?? ids.count + 1
        draft = WeeklyRuleDraft(name: "计划 \(index)")
        error = nil
    }

    func edit(_ rule: WeeklyRule) {
        draft = WeeklyRuleDraft(rule: rule)
        error = nil
    }

    func finishRule() {
        guard let draft else { return }
        let rule = draft.asRule()
        var edited = config
        if let index = edited.rules.firstIndex(where: { $0.id == draft.originalID }) {
            edited.rules[index] = rule
        } else {
            edited.rules.append(rule)
        }
        do {
            try edited.validate()
            config = edited
            closeRule()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func removeRule() {
        if let id = draft?.originalID { config.rules.removeAll { $0.id == id } }
        closeRule()
    }

    func closeRule() {
        draft = nil
        error = nil
    }
}

struct WeeklyPlanEditor: View {
    @ObservedObject var model: WeeklyPlanEditorModel
    let save: (Data) throws -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.draft == nil ? "每周计划" : model.draft?.originalID == nil ? "添加计划" : "编辑计划")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if model.draft == nil {
                    Button(model.isJSON ? "表单" : "JSON") {
                        if model.isJSON { model.showForm() }
                        else { model.showJSON() }
                    }
                    .help(model.isJSON ? "使用表单编辑" : "编辑原始配置和注释")
                }
            }
            if let draft = model.draft {
                ScrollView {
                    WeeklyRuleForm(draft: Binding(get: { model.draft ?? draft }, set: { model.draft = $0 }))
                }
            } else if model.isJSON {
                WeeklyPlanJSONEditor(text: $model.json)
            } else {
                ruleList
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.orange)
                    .lineLimit(3)
            }
            actions
        }
        .controlSize(.small)
    }

    private var ruleList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.config.rules.isEmpty {
                Toggle("启用每周计划", isOn: $model.config.enabled)
                    .toggleStyle(.switch)
            }
            ScrollView {
                if model.config.rules.isEmpty {
                    Text("暂无每周计划").font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    LazyVStack(spacing: 5) {
                        ForEach(model.config.rules, id: \.id) { rule in
                            Button { model.edit(rule) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(rule.id).fontWeight(.medium).lineLimit(1)
                                        Text(ruleSummary(rule)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                                .padding(8)
                                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            Button { model.add() } label: { Label("添加计划", systemImage: "plus") }
                .disabled(model.config.rules.count >= 100)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func ruleSummary(_ rule: WeeklyRule) -> String {
        let days = rule.days.sorted().map { chineseWeekdays[$0 - 1] }.joined(separator: " ")
        let time = rule.at ?? "\(rule.start ?? "")–\(rule.end ?? "")"
        return "\(days)  \(time)"
    }

    private var actions: some View {
        HStack {
            if model.draft?.originalID != nil {
                Button("删除", role: .destructive) { model.removeRule() }
            }
            Spacer()
            if model.draft != nil {
                Button("返回") { model.closeRule() }
                Button("完成") { model.finishRule() }.buttonStyle(.borderedProminent)
            } else {
                Button("取消", action: cancel)
                Button("保存计划") {
                    do { try save(model.dataToSave()) }
                    catch { model.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

private let chineseWeekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

private struct WeeklyRuleForm: View {
    @Binding var draft: WeeklyRuleDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("计划名称", text: $draft.name)
            Picker("执行方式", selection: $draft.kind) {
                ForEach(WeeklyRuleDraft.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 3) {
                ForEach(1...7, id: \.self) { day in
                    Toggle(isOn: Binding(get: { draft.days.contains(day) }, set: { selected in
                        if selected { draft.days.insert(day) }
                        else { draft.days.remove(day) }
                    })) {
                        Text(chineseWeekdays[day - 1].suffix(1)).frame(minWidth: 14)
                    }
                    .toggleStyle(.button)
                    .accessibilityLabel(chineseWeekdays[day - 1])
                }
            }
            timeRow(draft.kind == .point ? "关闭时间" : "开始时间", selection: $draft.start)
            if draft.kind == .interval {
                timeRow("结束时间", selection: $draft.end)
                if draft.end < draft.start {
                    Text("次日结束").font(.caption).foregroundStyle(.secondary)
                }
                Text("开始时关闭，结束后可自动恢复合盖档。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func timeRow(_ title: String, selection: Binding<Int>) -> some View {
        HStack(spacing: 5) {
            Text(title)
            Spacer()
            Picker(title + "小时", selection: Binding(get: { selection.wrappedValue / 60 }, set: {
                selection.wrappedValue = $0 * 60 + selection.wrappedValue % 60
            })) {
                ForEach(0..<24) { Text(String(format: "%02d", $0)).tag($0) }
            }
            .labelsHidden().frame(width: 55)
            Text(":").accessibilityHidden(true)
            Picker(title + "分钟", selection: Binding(get: { selection.wrappedValue % 60 }, set: {
                selection.wrappedValue = selection.wrappedValue / 60 * 60 + $0
            })) {
                ForEach(0..<60) { Text(String(format: "%02d", $0)).tag($0) }
            }
            .labelsHidden().frame(width: 55)
        }
    }
}

private struct WeeklyPlanJSONEditor: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let editor = scroll.documentView as? NSTextView
        editor?.isRichText = false
        editor?.isAutomaticQuoteSubstitutionEnabled = false
        editor?.isAutomaticDashSubstitutionEnabled = false
        editor?.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor?.setAccessibilityLabel("每周计划 JSON")
        editor?.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        if let editor = scroll.documentView as? NSTextView, editor.string != text { editor.string = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            if let editor = notification.object as? NSTextView { text.wrappedValue = editor.string }
        }
    }
}
