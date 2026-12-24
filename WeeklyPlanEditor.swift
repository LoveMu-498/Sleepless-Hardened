import AppKit
import SwiftUI

struct WeeklyRuleDraft {
    enum Endpoint: String, CaseIterable {
        case start = "开始", end = "结束"
        var other: Self { self == .start ? .end : .start }
    }

    enum Operation: String, CaseIterable {
        case on = "开启", off = "关闭", ignore = "忽略"
    }

    private(set) var ignored: Endpoint?
    func operation(_ edge: Endpoint) -> Operation {
        if ignored == edge { return .ignore }
        return (edge == .start) == startsOn ? .on : .off
    }

    mutating func select(_ action: Operation, at edge: Endpoint) {
        if action == .ignore {
            if ignored == nil { ignored = edge }
        } else {
            if ignored == edge { ignored = nil }
            startsOn = (edge == .start) == (action == .on)
        }
    }

    mutating func restoreInterval(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) {
        guard let ignored else { return }
        let action = operation(ignored.other)
        start = self[ignored.other]
        let current = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        end = PlanDuration.boundedEnd(from: start, to: current)
        startsOn = action == .on
        self.ignored = nil
    }

    subscript(_ edge: Endpoint) -> Int {
        get { edge == .start ? start : end }
        set {
            if edge == .start { start = newValue } else { end = newValue }
        }
    }

    // The limits are symmetric around midnight, so either endpoint can be fixed.
    func constrained(_ proposed: Int, at edge: Endpoint, pointer: CGFloat) -> Int {
        guard ignored == nil else { return proposed }
        let fixed = self[edge.other]
        let distance = pointer - CGFloat(fixed)
        if abs(distance) < CGFloat(PlanDuration.limits.lowerBound) {
            let before = distance == 0 ? self[edge] < fixed : distance < 0
            let offset = before ? PlanDuration.limits.upperBound : PlanDuration.limits.lowerBound
            return (fixed + offset) % PlanDuration.day
        }
        return PlanDuration.boundedEnd(from: fixed, to: proposed)
    }

    // Scrub the extra fill with the unsnapped pointer while the thumb waits.
    // A negative value extends backwards from the fixed end.
    func previewProgress(at edge: Endpoint, pointer: CGFloat) -> CGFloat {
        let fixed = CGFloat(self[edge.other])
        let gap = CGFloat(PlanDuration.limits.lowerBound)
        guard ignored == nil, end > start, fixed >= gap, fixed + gap < CGFloat(PlanDuration.day) else { return 0 }
        let sign: CGFloat = edge == .end ? 1 : -1
        let distance = (pointer - fixed) * sign
        return sign * min(1, max(0, 1 - distance / gap))
    }

    func time(_ edge: Endpoint) -> String {
        String(format: "%02d:%02d", self[edge] / 60, self[edge] % 60)
    }

    var legacy = false
    var mode = PlanMode.clamshell
    var startsOn = true
    var enabled = true
    let originalID: String?
    var name: String
    var days: Set<Int>
    var start: Int
    var end: Int

    init(name: String) {
        originalID = nil
        self.name = name
        days = [1, 2, 3, 4, 5]
        start = 18 * 60
        end = start + PlanDuration.limits.lowerBound
    }

    init(rule: WeeklyRule) {
        legacy = rule.mode == nil && rule.action == nil
        mode = rule.target
        startsOn = rule.startsOn
        enabled = rule.isEnabled
        originalID = rule.id
        name = rule.id
        days = Set(rule.days)
        ignored = rule.at == nil ? nil : .end
        start = Self.minute(rule.at ?? rule.start, fallback: 18 * 60)
        end = Self.minute(rule.end, fallback: (start + PlanDuration.limits.lowerBound) % 1440)
    }

    private static func minute(_ text: String?, fallback: Int) -> Int {
        text.flatMap { try? WeeklyRule.minutes($0) } ?? fallback
    }

    func asRule() -> WeeklyRule {
        let first = ignored?.other ?? .start
        let opening = operation(first) == .on
        let keepLegacy = legacy && mode == .clamshell && !opening
        return WeeklyRule(id: name, days: days.sorted(), at: ignored == nil ? nil : time(first),
                          start: ignored == nil ? time(.start) : nil, end: ignored == nil ? time(.end) : nil,
                          mode: keepLegacy ? nil : mode, action: keepLegacy ? nil : (opening ? .on : .off), enabled: enabled)
    }
}

@MainActor
final class WeeklyPlanEditorModel: NSObject, ObservableObject, NSWindowDelegate {
    @Published var config = ScheduleConfig()
    @Published var json = ""
    @Published var isJSON = false
    @Published var draft: WeeklyRuleDraft?
    @Published var error: String?
    private var detail: NSWindow?
    private var jsonConfig: ScheduleConfig?
    private(set) var original: Data?

    var hasChanges: Bool {
        guard let original else { return false }
        if !isJSON, config != jsonConfig { return true }
        return !json.utf8.elementsEqual(original)
    }

    func load(_ data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ScheduleError("每周计划文件不是 UTF-8 文本")
        }
        original = data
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
            if !config.enabled {
                config.enabled = true
                for i in config.rules.indices { config.rules[i].enabled = false }
            }
            jsonConfig = config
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

    func switchEditor() {
        if isJSON { showForm() } else { showJSON() }
    }

    func saveChanges(_ save: (Data) throws -> Void) {
        guard draft == nil, hasChanges else { return }
        do {
            let data = try dataToSave()
            try save(data)
            try load(data)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func add() {
        let ids = Set(config.rules.map(\.id))
        let index = (1...(ids.count + 1)).first { !ids.contains("计划 \($0)") } ?? ids.count + 1
        present(WeeklyRuleDraft(name: "计划 \(index)"))
        error = nil
    }

    func edit(_ rule: WeeklyRule) {
        present(WeeklyRuleDraft(rule: rule))
        error = nil
    }

    func finishRule() {
        guard let draft else { return }
        guard !draft.days.isEmpty else { error = nil; return }
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = "请填写计划名称。"; return
        }
        let rule = draft.asRule()
        guard rule.id == draft.originalID || !config.rules.contains(where: { $0.id == rule.id }) else {
            error = "已有同名计划，请换一个名称。"; return
        }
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

    func setEnabled(_ value: Bool, id: String? = nil) {
        guard draft == nil else { return }
        var edited = config
        for i in edited.rules.indices where id == nil || edited.rules[i].id == id {
            guard edited.rules[i].isEnabled != value else { continue }
            // A missing enabled field also means true. Restore its original
            // representation when an edit is reversed so comments survive.
            let prior = jsonConfig?.rules.first { $0.id == edited.rules[i].id }
            edited.rules[i].enabled = prior?.isEnabled == value ? prior?.enabled : value
        }
        do {
            try edited.validate()
            config = edited
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func remove(_ id: String) {
        guard draft == nil, config.rules.contains(where: { $0.id == id }) else { return }
        config.rules.removeAll { $0.id == id }
        error = nil
    }

    private func present(_ value: WeeklyRuleDraft) {
        guard detail == nil else { detail?.makeKeyAndOrderFront(nil); return }
        draft = value
        let host = NSHostingController(rootView: RuleDetail(model: self))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable]
        window.title = value.originalID == nil ? "添加计划" : "编辑计划"
        window.isReleasedWhenClosed = false
        window.delegate = self
        detail = window
        window.setContentSize(host.view.fittingSize)
        if let parent = NSApp.keyWindow, let screen = parent.screen {
            let frame = parent.frame
            let right = frame.maxX + 12
            let left = frame.minX - window.frame.width - 12
            let x = right + window.frame.width <= screen.visibleFrame.maxX ? right : left
            window.setFrameTopLeftPoint(NSPoint(x: max(screen.visibleFrame.minX, x), y: frame.maxY))
        } else { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    func closeRule() { detail?.close() }

    func windowWillClose(_ notification: Notification) {
        detail = nil
        draft = nil
        error = nil
    }
}

private extension WeeklyRule {
    var explanation: String {
        let weekdays = days.sorted()
        let when = weekdays.count == 7 ? "每天" : weekdays == [1,2,3,4,5] ? "每周一至周五"
            : weekdays.map { chineseWeekdays[$0 - 1] }.joined(separator: "、")
        if days.isEmpty { return "请选择执行日期。" }
        let verb = startsOn ? "开启" : "关闭"
        if let at { return "\(when) \(at) \(verb)\(target.title)。" }
        let next = (end ?? "") <= (start ?? "") ? "次日 " : ""
        return "\(when) \(start ?? "") \(verb)\(target.title)，\(next)\(end ?? "") \(startsOn ? "关闭" : "尝试重新开启")。"
    }
}

private extension PlanMode {
    var symbol: String {
        switch self {
        case .display: "sun.max"
        case .idle: "moon.stars"
        case .clamshell: "laptopcomputer"
        }
    }
}

private struct PlanBarBackground: View {
    let top: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        if opaque {
            Color(nsColor: .windowBackgroundColor)
        } else {
            Rectangle().fill(.regularMaterial)
                .overlay(Color(nsColor: .windowBackgroundColor).opacity(0.56))
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.75),
                                              .init(color: .clear, location: 1)],
                                     startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top))
                .padding(top ? .bottom : .top, -14)
                .allowsHitTesting(false)
        }
    }
}

private let planAccent = Color(nsColor: brandAccent)
private let planPrimary = Color(red: 0.43, green: 0.24, blue: 0.82)

// Only intercept wheel events. Clicks and keyboard focus stay with the row controls.
private struct PlanSwipeSurface: NSViewRepresentable {
    let move: (CGFloat) -> Void
    let finish: (Bool) -> Void

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.actions = self }

    final class Surface: NSView {
        var actions: PlanSwipeSurface?
        private var horizontal: Bool?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.type == .scrollWheel else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty else {
                if horizontal != true || event.momentumPhase.isEmpty { super.scrollWheel(with: event) }
                return
            }
            if event.phase.contains(.began) { horizontal = nil }
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            if horizontal == nil, dx != 0 || dy != 0 { horizontal = abs(dx) > abs(dy) }
            guard horizontal == true else { return super.scrollWheel(with: event) }
            if dx != 0 { actions?.move(event.isDirectionInvertedFromDevice ? dx : -dx) }
            if !event.phase.isDisjoint(with: [.ended, .cancelled]) {
                actions?.finish(event.phase.contains(.cancelled))
            }
        }
    }
}

private struct PlanSwipe: ViewModifier {
    let id: String
    @Binding var open: String?
    let title: String
    let toggle: () -> Void
    let delete: () -> Void
    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    private let width: CGFloat = 76

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .overlay(alignment: offset > 0 ? .leading : .trailing) {
                if offset != 0 {
                    let leading = offset > 0
                    Button {
                        settle(0)
                        if leading { toggle() } else { delete() }
                    } label: {
                        Text(leading ? title : "删除").fontWeight(.semibold).fixedSize()
                            .foregroundStyle(.white)
                            .frame(width: width).frame(maxHeight: .infinity)
                            .background(leading ? planPrimary : Color(red: 0.78, green: 0.10, blue: 0.14))
                    }
                    .buttonStyle(.plain)
                    .frame(width: abs(offset), alignment: leading ? .trailing : .leading).clipped()
                    .contentShape(Rectangle())
                    .transition(.identity)
                }
            }
            .clipped()
            .overlay {
                if enabled {
                    PlanSwipeSurface { dx in
                        open = id
                        offset = min(width, max(-width, offset + dx))
                    } finish: { cancelled in
                        settle(cancelled || abs(offset) < width / 2 ? 0 : offset.sign == .minus ? -width : width)
                    }
                }
            }
            .onChange(of: open) { if open != id { settle(0) } }
            .onChange(of: enabled) { if !enabled { settle(0) } }
            .accessibilityAction(named: title, toggle)
            .accessibilityAction(named: "删除", delete)
    }

    private func settle(_ target: CGFloat) {
        withAnimation(reduced ? nil : .spring(duration: 0.22, bounce: 0)) { offset = target }
        if target == 0, open == id { open = nil }
    }
}

struct WeeklyPlanEditor: View {
    @ObservedObject var model: WeeklyPlanEditorModel
    let save: (Data) throws -> Void
    let cancel: () -> Void
    @State private var info = false
    @State private var openRow: String?
    @State private var deletion: WeeklyRule?

    var body: some View {
        Group {
            if model.isJSON {
                WeeklyPlanJSONEditor(text: $model.json).padding(.horizontal, 20)
            } else if model.config.rules.isEmpty {
                ContentUnavailableView("暂无每周计划", systemImage: "calendar.badge.clock")
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.config.rules, id: \.id) { rule in
                        let toggle = { model.setEnabled(!rule.isEnabled, id: rule.id) }
                        let action = rule.isEnabled ? "停用" : "启用"
                        HStack(spacing: 12) {
                            Image(systemName: rule.target.symbol)
                                .font(.title3).frame(width: 24).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Button { model.edit(rule) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(rule.id).font(.headline)
                                        .lineLimit(1).truncationMode(.middle).help(rule.id)
                                    Text(rule.explanation).font(.subheadline).foregroundStyle(.primary.opacity(0.78))
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Toggle(rule.id, isOn: Binding(get: { rule.isEnabled }, set: {
                                model.setEnabled($0, id: rule.id)
                            }))
                            .labelsHidden().toggleStyle(.switch)
                            .tint(Color(nsColor: brandAccent))
                            .help(action)
                        }
                        .padding(.vertical, 9)
                        .padding(.horizontal, 20)
                        .modifier(PlanSwipe(id: rule.id, open: $openRow, title: action,
                                            toggle: toggle, delete: { deletion = rule }))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 56 }
                        .contextMenu {
                            Button("编辑") { model.edit(rule) }
                            Button(action, action: toggle)
                            Button("删除", role: .destructive) { deletion = rule }
                        }
                        .disabled(model.draft != nil)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollEdgeEffectStyle(.soft, for: .vertical)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .tint(planAccent)
        .alert("删除「\(deletion?.id ?? "")」？", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { rule in
            Button("删除", role: .destructive) { model.remove(rule.id) }
            Button("取消", role: .cancel) {}
        }
    }

    private func tool(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(SettingsToolStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    private var header: some View {
        HStack {
            Text("每周计划").font(.title3.weight(.semibold))
            Button("计划规则", systemImage: "info.circle") {
                info.toggle()
            }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .popover(isPresented: $info) {
                    Text("时段长度须为 2 至 22 小时，停用的计划也适用。已启用的计划至少间隔 5 分钟。时段不能重叠，单点操作不能落在时段内。跨午夜按开始日计算。\n\n开启时会切换到指定档位，错过不补开。关闭只影响指定档位。手动结束或电量保护可能阻止自动开启。亮屏和熄屏沿用已保存的电量截止值，未设置时采用合盖保护下限。\n\n点按“保存计划”后生效。")
                        .frame(width: 250).padding()
                }
            Spacer()
            Button(action: model.switchEditor) {
                Text(model.isJSON ? "表单" : "JSON").frame(width: 54, height: 30)
            }.buttonStyle(SettingsToolStyle(selected: model.isJSON)).help(model.isJSON ? "使用表单编辑" : "编辑原始配置和注释")
            if !model.isJSON {
                tool("全部启用", "play.fill") { model.setEnabled(true) }
                    .disabled(model.config.enabledCount == model.config.rules.count)
                tool("全部停用", "pause.fill") { model.setEnabled(false) }
                    .disabled(model.config.enabledCount == 0)
                tool("添加计划", "plus", action: model.add)
                    .disabled(model.config.rules.count >= 100)
            }
        }
        .disabled(model.draft != nil)
        .padding(.horizontal, 20).frame(height: 48)
        .background(PlanBarBackground(top: true))
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if model.draft == nil, let error = model.error {
                ScrollView {
                    Text(error).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: 62)
            }
            HStack {
                if model.hasChanges {
                    Label("未保存", systemImage: "pencil.circle")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消", action: cancel).tint(nil)
                Button("保存计划") { model.saveChanges(save) }
                    .buttonStyle(.borderedProminent).tint(planPrimary)
                    .disabled(!model.hasChanges)
            }.disabled(model.draft != nil)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(PlanBarBackground(top: false))
    }

}

private struct RuleDetail: View {
    @ObservedObject var model: WeeklyPlanEditorModel
    @State private var deleting = false
    @State private var editing: WeeklyRuleDraft.Endpoint?

    var body: some View {
        if let value = model.draft {
            VStack(alignment: .leading, spacing: 14) {
                WeeklyRuleForm(draft: Binding(get: { model.draft ?? value }, set: { model.draft = $0; model.error = nil }), editing: $editing)
                    .disabled(deleting)
                Divider()
                let summary = value.asRule().explanation
                Label {
                    ZStack(alignment: .leading) {
                        Text(summary).id(summary).transition(.opacity)
                    }
                    .animation(.easeInOut(duration: 0.22), value: summary)
                } icon: {
                    Image(systemName: "calendar.badge.clock")
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .monospacedDigit()
                if let error = model.error { Text(error).fontWeight(.medium) }
                HStack {
                    Toggle("启用", isOn: Binding(get: { value.enabled }, set: { model.draft?.enabled = $0 }))
                        .toggleStyle(.switch).disabled(deleting)
                    if let id = value.originalID {
                        InlinePlanDelete(name: id, expanded: $deleting) {
                            model.closeRule()
                            model.remove(id)
                        }
                    }
                    Spacer()
                    if !deleting {
                        Button("取消", action: model.closeRule).tint(nil).keyboardShortcut(.cancelAction)
                        Button("完成") { if editing == nil { model.finishRule() } }.keyboardShortcut(editing == nil ? .defaultAction : nil).tint(planPrimary)
                    }
                }
            }.tint(planAccent).frame(width: 448).padding(20).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct InlinePlanDelete: View {
    let name: String
    @Binding var expanded: Bool
    let confirm: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque

    private func change(_ open: Bool) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0)) {
            expanded = open
        }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: expanded ? 12 : -64) {
                    surface(red: !expanded)
                    surface(red: true)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            Button(role: .destructive, action: confirm) { title("确认", red: true) }
                .accessibilityLabel("确认删除「\(name)」")
                .offset(x: expanded ? 76 : 0)
                .opacity(expanded ? 1 : 0)
                .disabled(!expanded)
                .accessibilityHidden(!expanded)
            Button { change(!expanded) } label: {
                title(expanded ? "取消" : "删除", red: !expanded)
            }
            .keyboardShortcut(expanded ? .cancelAction : nil)
            .accessibilityLabel(expanded ? "取消删除" : "删除「\(name)」")
        }
        .buttonStyle(.plain)
        .frame(width: expanded ? 140 : 64, height: 30, alignment: .leading)
    }

    private func title(_ text: String, red: Bool) -> some View {
        Text(text).fontWeight(.semibold)
            .foregroundStyle(red ? Color.white : Color.primary)
            .frame(width: 64, height: 30)
            .contentShape(Capsule())
    }

    @ViewBuilder private func surface(red: Bool) -> some View {
        let tint = Color(red: 0.78, green: 0.10, blue: 0.14)
        if opaque {
            Capsule().fill(red ? tint : Color(nsColor: .controlBackgroundColor))
                .frame(width: 64, height: 30)
        } else {
            Capsule().fill(.clear).frame(width: 64, height: 30)
                .glassEffect(.regular.tint(red ? tint : nil), in: .capsule)
        }
    }
}

private let chineseWeekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

private struct PlanPressGlass: View {
    let pressed: Bool
    let tintOpacity: Double
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Capsule().fill(.clear)
            .glassEffect((pressed ? Glass.clear : .regular.tint(planAccent.opacity(tintOpacity))).interactive(), in: .capsule)
            .overlay { Capsule().strokeBorder(.primary.opacity(pressed ? 0.24 : 0)) }
            .animation(pressed || reduced ? nil : .easeOut(duration: 0.24), value: pressed)
    }
}

private struct PlanSegments<Option: Hashable, Content: View>: View {
    let options: [Option]
    let selected: Option
    let title: (Option) -> String
    let select: (Option) -> Void
    @ViewBuilder let label: (Option) -> Content
    @GestureState private var drag: CGFloat?
    @GestureState private var pressed = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let lane = geo.size.width / CGFloat(options.count)
            let origin = CGFloat(options.firstIndex(of: selected) ?? 0) * lane
            let x = min(max(0, drag ?? origin), geo.size.width - lane)
            let lifted = pressed && !reduceMotion
            let dragCenter: (DragGesture.Value) -> CGFloat = { value in
                let center = origin + lane / 2
                return abs(value.startLocation.x - center) <= lane / 2
                    ? center + value.translation.width : value.location.x
            }
            ZStack(alignment: .leading) {
                WakeGlassTrack()
                Group {
                    if opaque {
                        Capsule().fill(planAccent.opacity(0.28))
                    } else {
                        PlanPressGlass(pressed: pressed, tintOpacity: 0.29)
                    }
                }
                    .frame(width: max(0, lane - 4), height: 28)
                    .scaleEffect(x: lifted ? 1.08 : 1, y: lifted ? 1.16 : 1)
                    .animation(.spring(duration: 0.2, bounce: 0.1), value: lifted)
                    .offset(x: x + 2)
                    .animation(reduceMotion || drag != nil ? nil : .spring(duration: 0.3, bounce: 0), value: x)
                    .allowsHitTesting(false).accessibilityHidden(true)
                HStack(spacing: 0) {
                    ForEach(options, id: \.self) { item in
                        Button {
                            if drag == nil { select(item) }
                        } label: {
                            label(item)
                                .fontWeight(item == selected ? .semibold : .regular)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(title(item)).accessibilityLabel(title(item))
                        .accessibilityAddTraits(item == selected ? .isSelected : [])
                    }
                }
            }
            .contentShape(Capsule())
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($pressed) { _, state, _ in state = true })
            .simultaneousGesture(DragGesture(minimumDistance: 4)
                .updating($drag) { value, state, _ in
                    state = dragCenter(value) - lane / 2
                }
                .onEnded { value in
                    guard lane > 0 else { return }
                    let center = dragCenter(value)
                    let index = min(options.count - 1, max(0, Int(center / lane)))
                    select(options[index])
                })
        }.frame(height: 32)
    }
}

private struct WeeklyRuleForm: View {
    typealias Edge = WeeklyRuleDraft.Endpoint
    @Binding var draft: WeeklyRuleDraft
    @Binding var editing: Edge?
    @State private var hour = ""
    @State private var minute = ""
    @State private var invalid = false
    private enum Part { case hour, minute }
    @State private var flipped = false
    @FocusState private var focused: Part?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                TextField("计划名称", text: $draft.name, axis: .vertical)
                    .textFieldStyle(.plain).font(.title3.weight(.semibold))
                    .lineLimit(1...4)
                PlanSegments(options: PlanMode.allCases, selected: draft.mode,
                             title: { $0.title }, select: { draft.mode = $0 }) { mode in
                    Image(systemName: mode.symbol).font(.system(size: 15))
                }.frame(width: 140)
            }
            HStack(spacing: 6) {
                ForEach(1...7, id: \.self) { day in
                    let selected = draft.days.contains(day)
                    Button {
                        if selected { draft.days.remove(day) } else { draft.days.insert(day) }
                    } label: {
                        Text(chineseWeekdays[day - 1])
                            .fontWeight(selected ? .semibold : .regular)
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(selected ? planAccent.opacity(0.21) : Color.primary.opacity(0.055), in: Capsule())
                            .overlay { Capsule().strokeBorder(planAccent.opacity(selected ? 0.52 : 0)) }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityLabel(chineseWeekdays[day - 1])
                }
            }
            ZStack(alignment: .leading) {
                ForEach(visibleSlots, id: \.self) { slot in
                    let edge = flipped ? slot.other : slot
                    endpoint(edge)
                        .frame(width: 314, height: 70, alignment: .leading)
                        .geometryGroup()
                        .offset(x: single || edge == .start ? 0 : 236)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.34), value: single)
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .offset(x: 236).combined(with: .opacity).animation(.easeOut(duration: 0.32)),
                            removal: .offset(x: edge == .start ? -236 : 236).combined(with: .opacity).animation(.easeOut(duration: 0.24))))
                }
                if single {
                    RestoreIntervalButton {
                        withAnimation(movement) {
                            if draft.ignored == .start { flipped.toggle() }
                            draft.restoreInterval()
                        }
                    }
                    .disabled(invalid)
                    .frame(width: 134, height: 42)
                    .offset(x: 314)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.20)),
                        removal: .opacity.animation(.easeOut(duration: 0.08))))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 70).clipped()
            if invalid {
                Text(PlanTime.minutes(hour, minute) == nil ? "小时请输入 0–23，分钟请输入 0–59。" : PlanDuration.requirement)
                    .foregroundStyle(.red)
            }
            PlanTimeline(draft: $draft, flipped: flipped).disabled(invalid)
        }
    }

    private var single: Bool { draft.ignored != nil }
    private var movement: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.44, bounce: 0)
    }

    private var visibleSlots: [Edge] {
        Edge.allCases.filter { (flipped ? $0.other : $0) != draft.ignored }
    }

    private func endpoint(_ edge: Edge) -> some View {
        let name = single ? "执行时间" : edge == .end && draft.end <= draft.start ? "次日结束" : edge.rawValue + "时间"
        return ZStack(alignment: .leading) {
            HStack(spacing: 8) {
                if single {
                    Image(systemName: "clock").font(.title3).foregroundStyle(.secondary)
                        .accessibilityHidden(true).transition(.identity)
                } else {
                    Text(name).foregroundStyle(.secondary).fixedSize().transition(.identity)
                    Spacer()
                }
                timeLabel(edge)
            }
            .frame(width: single ? 120 : 212, height: 30, alignment: .leading)
            .offset(y: single ? 0 : -19)
            .animation(nil, value: single)
            .geometryGroup()
            PlanSegments(options: single ? [.on, .off] : WeeklyRuleDraft.Operation.allCases,
                         selected: draft.operation(edge),
                         title: { name + "：" + $0.rawValue },
                         select: { operation in
                             if operation == .ignore {
                                 withAnimation(movement) { draft.select(.ignore, at: edge) }
                             } else {
                                 draft.select(operation, at: edge)
                             }
                         }) { item in
                Text(item.rawValue)
            }
            .disabled(invalid)
            .id(single)
            .transition(.identity)
            .frame(width: single ? 144 : 212)
            .geometryGroup()
            .offset(x: single ? 124 : 0, y: single ? 0 : 19)
            .animation(nil, value: single)
        }
        .frame(width: single ? 314 : 212, height: 70, alignment: .leading)
    }

    @ViewBuilder private func timeLabel(_ edge: Edge) -> some View {
        if editing == edge {
            HStack(spacing: 3) {
                TextField("时", text: $hour).focused($focused, equals: .hour)
                    .accessibilityLabel("小时").frame(width: 36)
                Text(":")
                TextField("分", text: $minute).focused($focused, equals: .minute)
                    .accessibilityLabel("分钟").frame(width: 36)
            }
            .font(.title3.monospacedDigit()).multilineTextAlignment(.center)
            .background(TimeFieldBoundary(commit: commit))
            .task { await Task.yield(); focused = .hour }
            .onChange(of: hour) { if PlanTime.minutes(hour, minute) != nil { invalid = false } }
            .onChange(of: minute) { if PlanTime.minutes(hour, minute) != nil { invalid = false } }
            .onSubmit(commit)
            .onChange(of: focused) { _, part in if part == nil { commit() } }
            .onExitCommand { editing = nil; invalid = false }
        } else {
            Text(draft.time(edge)).font((single ? Font.title : .title2).weight(.medium).monospacedDigit())
                .foregroundStyle(draft.ignored == edge ? .tertiary : .primary)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { begin(edge) }
                .help("双击输入时间")
                .focusable()
                .onKeyPress(.return) { begin(edge); return .handled }
                .accessibilityLabel((single ? "执行时间 " : edge.rawValue + "时间 ") + draft.time(edge))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { begin(edge) }
                .disabled(draft.ignored == edge)
        }
    }

    private func begin(_ edge: Edge) {
        guard draft.ignored != edge, editing == nil else { return }
        hour = String(format: "%02d", draft[edge] / 60)
        minute = String(format: "%02d", draft[edge] % 60)
        invalid = false
        editing = edge
    }

    private func commit() {
        guard let edge = editing else { return }
        guard let time = PlanTime.minutes(hour, minute) else {
            invalid = true
            return
        }
        if !single && !PlanDuration.limits.contains(PlanDuration.minutes(from: draft[edge.other], to: time)) {
            invalid = true
            return
        }
        invalid = false
        editing = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
            draft[edge] = time
        }
    }
}

// Plain window backgrounds and buttons do not always take text-field focus on macOS.
private struct TimeFieldBoundary: NSViewRepresentable {
    let commit: () -> Void
    func makeNSView(context: Context) -> Boundary { Boundary() }
    func updateNSView(_ view: Boundary, context: Context) { view.commit = commit }

    final class Boundary: NSView {
        var commit: (() -> Void)?
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(resigned),
                name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                if let self, event.window === self.window,
                   !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.commit?()
                }
                return event
            }
        }
        @objc private func resigned() { commit?() }
    }
}

enum PlanTime {
    static func minutes(_ hour: String, _ minute: String) -> Int? {
        func number(_ input: String, limit: Int) -> Int? {
            let digits = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !digits.isEmpty else { return nil }
            var result = 0
            for char in digits {
                guard let value = char.wholeNumberValue, (0...9).contains(value) else { return nil }
                result = result * 10 + value
                guard result < limit else { return nil }
            }
            return result
        }
        guard let h = number(hour, limit: 24), let m = number(minute, limit: 60) else { return nil }
        return h * 60 + m
    }

    static func snap(_ position: CGFloat, fine: Bool) -> Int {
        let minute = min(1439, max(0, Int(position.rounded())))
        guard !fine else { return minute }
        let hour = (minute + 30) / 60 * 60
        if hour < 1440, abs(hour - minute) <= 7 { return hour }
        let tick = (minute + 2) / 5 * 5
        return tick < 1440 && abs(tick - minute) <= 1 ? tick : minute
    }
}

private struct RestoreIntervalButton: View {
    let restore: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let active = hovered || focused
        Button(action: restore) {
            Label(active ? "点击变成时间段" : "时间段", systemImage: "plus")
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 32)
                .foregroundStyle(scheme == .dark ? Color(red: 0.87, green: 0.81, blue: 1) : Color(red: 0.32, green: 0.14, blue: 0.66))
                .background(planAccent.opacity(active ? 0.22 : 0.13), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focused($focused)
        .onHover { hovered = $0 }
        .animation(reduced ? nil : .easeOut(duration: 0.12), value: active)
        .accessibilityLabel("变成时间段")
    }
}

private struct KnobDissolve: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            guard progress > 0, progress < 1 else { return }
            let t = progress
            for i in 0..<52 {
                let angle = Double(i) * 2.39996
                let radius = sqrt(Double(i) / 52) * 13
                let speed = Double(14 + (i * 17) % 30)
                let distance = radius + speed * (1 - exp(-2.4 * t))
                let x = size.width / 2 + cos(angle) * distance
                let y = size.height / 2 + sin(angle) * distance * 0.68 - 24*t + 32*t*t
                let r = (1.3 + Double(i % 4) * 0.4) * (1 - t)
                let rect = CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r)
                context.fill(Path(ellipseIn: rect), with: .color((i % 5 == 0 ? Color.primary : planAccent).opacity(0.86 * (1-t))))
            }
        }.frame(width: 122, height: 104).allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PlanInterval: Shape {
    var start: CGFloat
    var end: CGFloat
    var progress: CGFloat
    var preview: CGFloat = 0
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(start, end), .init(progress, preview)) }
        set { (start, end, progress, preview) = (newValue.first.first, newValue.first.second, newValue.second.first, newValue.second.second) }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let span = end > start ? end - start : rect.width - start + end
        // At the crossing, a two-hour arc becomes its 22-hour counterpart.
        let extra = max(0, rect.width - 2 * span) * abs(preview)
        let origin = start - (preview < 0 ? extra : 0)
        let x = origin < 0 ? origin + rect.width : origin
        let distance = (span + extra) * progress
        let first = min(distance, rect.width - x)
        for (x, length) in [(x, first), (0, distance - first)] where length > 0 {
            path.addPath(Capsule().path(in: CGRect(x: x, y: 0, width: length, height: rect.height)))
        }
        return path
    }
}

// Observe the interpolated positions so keyboard edits wrap when the thumbs meet.
private struct PlanRail: View, Animatable {
    var start: CGFloat
    var end: CGFloat
    var reveal: CGFloat
    let single: Bool
    let preview: CGFloat?
    @State private var wrap: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { .init(.init(start, end), reveal) }
        set { (start, end, reveal) = (newValue.first.first, newValue.first.second, newValue.second) }
    }

    var body: some View {
        let overnight = end <= start
        let fraction = overnight && preview == nil ? (wrap ?? 1) : 1
        PlanInterval(start: start, end: end, progress: reveal * fraction, preview: preview ?? 0)
            .fill(planAccent.opacity(0.8))
            .onChange(of: overnight, initial: true) { was, now in
                if now && !was && !single && reveal == 1 && !reduced && preview == nil {
                    withAnimation(.easeOut(duration: 0.26)) { wrap = 1 }
                } else {
                    wrap = now ? 1 : 0
                }
            }
    }
}

// Leave room for a 36 pt pressed thumb and a 28 pt resting thumb.
// Keep the same clearance if a narrower layout is used.
struct PlanThumbPositions {
    static let minimumSeparation: CGFloat = 34
    let start: CGFloat
    let end: CGFloat

    init(start: Int, end: Int, width: CGFloat, single: Bool) {
        let a = width * CGFloat(start) / 1440
        let b = width * CGFloat(end) / 1440
        let gap = min(width, Self.minimumSeparation)
        guard !single, abs(a - b) < gap else {
            self.start = a
            self.end = b
            return
        }
        let left = min(width - gap, max(0, (a + b - gap) / 2))
        self.start = start < end ? left : left + gap
        self.end = start < end ? left + gap : left
    }
}

struct PlanTimeDrag {
    let original: Int
    var position: CGFloat
    var translation: CGFloat = 0
    var fine = false

    init(minute: Int) {
        original = minute
        position = CGFloat(minute)
    }

    var minute: Int { PlanTime.snap(position, fine: fine) }

    func isInvalid(in draft: WeeklyRuleDraft, at edge: WeeklyRuleDraft.Endpoint) -> Bool {
        draft.ignored == nil && !PlanDuration.limits.contains(
            PlanDuration.minutes(from: draft[edge.other], to: minute))
    }

    func result(in draft: WeeklyRuleDraft, at edge: WeeklyRuleDraft.Endpoint) -> Int {
        isInvalid(in: draft, at: edge) ? original : minute
    }
}

private struct PlanTimeline: View {
    typealias Edge = WeeklyRuleDraft.Endpoint
    @Binding var draft: WeeklyRuleDraft
    let flipped: Bool
    @GestureState private var pressed: Edge?
    @State private var dragging: Edge?
    @State private var drag = PlanTimeDrag(minute: 0)
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var origin = CGPoint.zero
    @State private var dispersion = 1.0
    @State private var reveal: CGFloat?
    private let fillDuration = 0.46
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var invalidEdge: Edge? {
        guard let dragging, drag.isInvalid(in: draft, at: dragging) else { return nil }
        return dragging
    }

    // Preview the wrapped fill without writing a provisional time to the form.
    private var railDraft: WeeklyRuleDraft {
        var rail = draft
        if let edge = invalidEdge {
            rail[edge] = draft.constrained(drag.minute, at: edge, pointer: drag.position)
        }
        return rail
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - 32)
            let rail = railDraft
            let positions = PlanThumbPositions(start: rail.start, end: rail.end, width: width,
                                               single: draft.ignored != nil)
            let a = invalidEdge == .start ? width * drag.position / 1440 : positions.start
            let b = invalidEdge == .end ? width * drag.position / 1440 : positions.end
            ZStack(alignment: .leading) {
                WakeGlassTrack(radius: 5).frame(width: width + 32, height: 9).offset(x: -16)
                PlanRail(start: positions.start + 16, end: positions.end + 16, reveal: reveal ?? (draft.ignored == nil ? 1 : 0),
                         single: draft.ignored != nil,
                         preview: dragging.map { reduceMotion ? 0 : rail.previewProgress(at: $0, pointer: drag.position) })
                    .frame(width: width + 32, height: 9).offset(x: -16)
                    .animation(nil, value: draft.ignored)
                    .animation(dragging == nil && !reduceMotion ? .easeOut(duration: 0.14) : nil, value: dragging)
                ForEach(Edge.allCases, id: \.self) { slot in
                    let edge = flipped ? slot.other : slot
                    if draft.ignored != edge {
                        knob(edge, width: width)
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .scale(scale: 0.35).combined(with: .opacity)
                                    .animation(.spring(duration: 0.22, bounce: 0.12).delay(fillDuration)),
                                removal: .scale(scale: 0.01).combined(with: .opacity).animation(.easeOut(duration: 0.16))))
                            .opacity(invalidEdge == edge.other ? min(1, max(0, (abs(a - b) - 16) / 18)) : 1)
                            .zIndex(pressed == edge ? 1 : 0)
                            .offset(x: (edge == .start ? a : b) - 16)
                            .animation(nil, value: draft.end <= draft.start)
                    }
                }
            }
            .overlay(alignment: .leading) {
                ForEach(Edge.allCases, id: \.self) { edge in
                    if draft.ignored != edge {
                        timeBubble(edge, center: edge == .start ? a : b, width: width)
                    }
                }
            }
            .overlay(alignment: .leading) {
                KnobDissolve(progress: dispersion)
                    .offset(x: origin.x - 61, y: origin.y)
                    .onChange(of: draft.ignored) { _, ignored in
                        guard let edge = ignored else {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: fillDuration)) { reveal = 1 }
                            return
                        }
                        reveal = 0
                        guard !reduceMotion else { return }
                        var instant = Transaction(animation: nil)
                        instant.disablesAnimations = true
                        withTransaction(instant) {
                            origin = CGPoint(x: edge == .start ? a : b, y: 0)
                            dispersion = 0
                        }
                        withAnimation(.linear(duration: 0.48)) { dispersion = 1 }
                    }
            }
            .frame(width: width, height: 62, alignment: .leading)
            .offset(x: 16)
        }.frame(height: 62).coordinateSpace(name: "planTime")
        .onChange(of: pressed) { if pressed == nil { finishDrag(cancelled: true) } }
        .overlay(alignment: .bottom) {
            HStack(spacing: 0) {
                ForEach(0...4, id: \.self) { index in
                    if index > 0 { Spacer() }
                    Text(String(format: "%02d", index * 6)).frame(width: 32)
                }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .offset(y: 12).accessibilityHidden(true)
        }.padding(.bottom, 12)
    }

    private func timeBubble(_ edge: Edge, center: CGFloat, width: CGFloat) -> some View {
        let visible = pressed == edge
        let minute = invalidEdge == edge ? Int(drag.position.rounded()) : draft[edge]
        return Text(String(format: "%02d:%02d", minute / 60, minute % 60))
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .frame(width: 52, height: 21)
            .background {
                if opaque { Capsule().fill(Color(nsColor: .controlBackgroundColor)) }
                else { Capsule().fill(.clear).glassEffect(.regular, in: .capsule) }
            }
            .scaleEffect(visible || reduceMotion ? 1 : 0.76, anchor: .bottom)
            .offset(y: visible || reduceMotion ? 0 : 5)
            .opacity(visible ? 1 : 0)
            .animation(.easeOut(duration: visible ? 0.18 : 0.15), value: visible)
            .offset(x: min(width - 36, max(-16, center - 26)), y: -28)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func knob(_ edge: Edge, width: CGFloat) -> some View {
        let active = pressed == edge
        let invalid = invalidEdge == edge
        return Group {
            if opaque {
                WakeGlassThumb(tint: planAccent, radius: 14)
            } else {
                PlanPressGlass(pressed: active, tintOpacity: 0.26)
                    .shadow(color: .black.opacity(active ? 0.22 : 0), radius: 3, y: 2)
            }
        }
            .overlay {
                if invalid {
                    Capsule().fill(Color(red: 0.78, green: 0.10, blue: 0.14).opacity(opaque ? 1 : 0.90))
                        .overlay {
                            Image(systemName: "arrow.uturn.backward").font(.caption.bold())
                                .foregroundStyle(.white)
                        }
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: draft.operation(edge) == .on ? "play.fill" : "stop.fill")
                        .font(.caption).opacity(active && !opaque ? 0 : 1).accessibilityHidden(true)
                }
            }
            .frame(width: active && !reduceMotion ? 36 : 28, height: active && !reduceMotion ? 26 : 28)
            .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0), value: active)
            .frame(width: 32, height: 30)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("planTime"))
                .updating($pressed) { _, state, _ in state = edge }
                .onChanged { updateDrag($0, edge: edge, width: width) }
                .onEnded {
                    updateDrag($0, edge: edge, width: width)
                    finishDrag(cancelled: false)
                })
            .accessibilityElement()
            .accessibilityLabel(draft.ignored == nil ? edge.rawValue + "时间" : "执行时间")
            .help("按住 Option 拖动可精细调整，不吸附刻度")
            .accessibilityValue(invalid ? "时段须为 2 至 22 小时，松开将恢复原时间" : draft.time(edge))
            .accessibilityAdjustableAction { direction in
                let next = min(1439, max(0, draft[edge] + (direction == .increment ? 1 : -1)))
                let time = draft.constrained(next, at: edge, pointer: CGFloat(next))
                if next != draft[edge], time == draft[edge], draft.ignored == nil {
                    draft[edge] = (draft[edge.other] + (direction == .increment
                        ? PlanDuration.limits.lowerBound : PlanDuration.limits.upperBound)) % PlanDuration.day
                } else {
                    draft[edge] = time
                }
            }
    }

    private func finishDrag(cancelled: Bool) {
        guard let edge = dragging else { return }
        let restore = cancelled || invalidEdge != nil
        let result = cancelled ? drag.original : drag.result(in: draft, at: edge)
        withAnimation(restore && !reduceMotion ? .spring(duration: 0.34, bounce: 0.13) : nil) {
            if draft[edge] != result { draft[edge] = result }
            dragging = nil
        }
    }

    private func updateDrag(_ value: DragGesture.Value, edge: Edge, width: CGFloat) {
        // A stationary press previews the exact minute, even inside a snap radius.
        guard dragging != nil || abs(value.translation.width) >= 1 else { return }
        let option = NSApp.currentEvent?.modifierFlags.contains(.option) ?? NSEvent.modifierFlags.contains(.option)
        if dragging == nil {
            drag = PlanTimeDrag(minute: draft[edge])
            dragging = edge
        } else if option != drag.fine, invalidEdge == nil {
            drag.position = CGFloat(draft[edge])
        }
        drag.fine = option
        let delta = value.translation.width - drag.translation
        drag.translation = value.translation.width
        drag.position = min(1439, max(0, drag.position + delta * (drag.fine ? 0.5 : 1440 / width)))
        if invalidEdge == nil, draft[edge] != drag.minute { draft[edge] = drag.minute }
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
