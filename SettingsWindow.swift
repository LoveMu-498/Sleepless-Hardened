import AppKit
import KeyboardShortcuts
import Security
import SwiftUI

enum SettingsPage: String {
    case overview = "概览", shortcuts = "快捷键", plans = "每周计划", general = "通用"
}

struct SettingsToolStyle: ButtonStyle {
    var selected = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let highlight = enabled && hovered
        configuration.label
            .foregroundStyle(selected ? Color.primary : Color.primary.opacity(highlight ? 1 : 0.84))
            .background {
                Capsule().fill(Color.primary.opacity(pressed ? 0.21 : highlight ? 0.11 : 0))
                if selected {
                    Capsule().fill(Color(nsColor: brandAccent).opacity(highlight ? 0.24 : 0.16))
                        .overlay(Capsule().strokeBorder(Color(nsColor: brandAccent).opacity(0.45)))
                }
            }
            .contentShape(Capsule())
            .contentShape(.focusEffect, Capsule())
            .opacity(enabled ? 1 : 0.38)
            .scaleEffect(pressed && !reduced ? 0.95 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: highlight)
            .animation(reduced ? nil : .easeOut(duration: 0.1), value: pressed)
            .onHover { hovered = $0 }
    }

}

@MainActor
final class SleeplessSettingsModel: ObservableObject {
    @Published var page: SettingsPage = .overview
    @Published var session = SettingsSession()
    @Published var planStatus = ""
    @Published var loginEnabled = false
    @Published var batteryFloor = Double(floorDefault)
    @Published var generalError: String?
    @Published var planLoadError: String?

    func select(_ destination: SettingsPage) {
        guard page != destination else { return }
        page = destination
    }
}

struct SleeplessSettings: View {
    @ObservedObject var model: SleeplessSettingsModel
    let shortcuts: PowerShortcuts
    let plans: WeeklyPlanEditorModel
    let loadPlan: () -> Void
    let showPlan: () -> Void
    let savePlan: (Data) throws -> Void
    let setLogin: (Bool) -> Void
    let setFloor: (Int) -> Void
    let testReminder: () -> Void

    var body: some View {
        Group {
            switch model.page {
            case .overview:
                SettingsOverview(model: model, shortcuts: shortcuts)
            case .shortcuts:
                PowerShortcutSettings(model: shortcuts)
            case .plans:
                if let error = model.planLoadError {
                    ContentUnavailableView {
                        Label("无法读取每周计划", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重新读取", action: loadPlan)
                    }
                } else {
                    WeeklyPlanEditor(model: plans, save: savePlan, cancel: loadPlan)
                }
            case .general:
                general
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 2) {
                    pageButton(.overview)
                    pageButton(.shortcuts)
                    pageButton(.plans)
                    pageButton(.general)
                }
            }
        }
        .tint(Color(nsColor: brandAccent))
        .background {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(colors: [Color(nsColor: brandAccent).opacity(0.08), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .onChange(of: model.page) { _, page in
            if page == .plans { showPlan() }
        }
        .frame(minWidth: 510, minHeight: 360)
    }

    private func pageButton(_ page: SettingsPage) -> some View {
        Button { model.select(page) } label: {
            Text(page.rawValue).frame(minWidth: 44).padding(.horizontal, 11).frame(height: 28)
        }
        .buttonStyle(SettingsToolStyle(selected: page == model.page))
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(page == model.page ? .isSelected : [])
    }

    private var floorBinding: Binding<Double> {
        Binding(get: { model.batteryFloor }, set: { setFloor(Int($0.rounded())) })
    }

    private var floorPercentage: String { "\(Int(model.batteryFloor))%" }

    private var general: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { model.loginEnabled }, set: setLogin)) {
                    Label("登录时启动", systemImage: "power")
                }
                .toggleStyle(.switch)
                .accessibilityLabel("登录时启动")
                InteractionSoundToggle()
            }
            Section("合盖模式") {
                LabeledContent("电量保护下限") {
                    HStack {
                        Slider(value: floorBinding, in: Double(floorMin)...Double(floorMax), step: 1) {
                            Text("电量保护下限")
                        }
                        .labelsHidden()
                        .accessibilityValue(floorPercentage)
                        Text(floorPercentage)
                            .monospacedDigit()
                            .frame(minWidth: 36, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                }
                LabeledContent("合盖提醒音") {
                    Button("试听", systemImage: "speaker.wave.2", action: testReminder)
                        .accessibilityLabel("试听合盖提醒音")
                }
            }
            if let error = model.generalError {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

private struct InteractionSoundToggle: View {
    @ObservedObject private var sounds = InteractionSounds.shared

    var body: some View {
        Toggle(isOn: Binding(get: { sounds.enabled }, set: sounds.setEnabled)) {
            Label("操作音效", systemImage: sounds.enabled ? "speaker.wave.2" : "speaker.slash")
            Text("仅在手动开启、切换档位或结束保持运行时播放。")
        }
        .toggleStyle(.switch)
        .accessibilityLabel("操作音效")
        .accessibilityHint("仅在手动开启、切换档位或结束保持运行时播放。")
    }
}

struct SettingsSession: Equatable {
    var mode: WakeMode?
    var conditions: WakeEndConditions?
    var unknown = false
    var error: String?

    var title: String {
        unknown ? "无法确认系统休眠状态" : mode?.title ?? "未开启保持运行"
    }

    var detail: String {
        if unknown { return "合盖前，请在菜单栏确认 Mac 的休眠状态。" }
        guard mode != nil else { return "可从菜单栏选择亮屏、熄屏或合盖模式。" }
        let time = conditions?.deadline?.formatted(.dateTime.month().day().hour().minute())
        let battery = conditions?.batteryLimit
        switch (time, battery) {
        case let (time?, battery?):
            return "\(time) 结束，电池供电时若电量先降至 \(battery)% 则提前结束。"
        case let (time?, nil): return "\(time) 结束"
        case let (nil, battery?): return "本次不限时。电池供电时，电量降至 \(battery)% 即结束。"
        case (nil, nil): return "本次不限时"
        }
    }
}

private struct SettingsOverview: View {
    @ObservedObject var model: SleeplessSettingsModel
    @ObservedObject var shortcuts: PowerShortcuts
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    private var accent: Color { Color(nsColor: brandAccent) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Sleepless", systemImage: "cup.and.heat.waves.fill")
                            .font(.headline).foregroundStyle(.secondary)
                        Text(model.session.title).font(.title.bold())
                        Text(model.session.detail).foregroundStyle(.secondary)
                        if let error = model.session.error {
                            Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: model.session.unknown ? "exclamationmark.triangle" : model.session.mode?.symbol ?? "moon.zzz.fill")
                        .font(.system(size: 52, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(model.session.unknown ? Color.orange : accent)
                        .frame(width: 84)
                        .accessibilityHidden(true)
                }
                .padding(22)
                .frame(minHeight: 138)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 18)
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                        .overlay(shape.fill(LinearGradient(colors: [accent.opacity(0.04), accent.opacity(scheme == .dark ? 0.32 : 0.17)],
                                                          startPoint: .bottomLeading, endPoint: .topTrailing)))
                        .overlay(shape.strokeBorder(accent.opacity(0.28)))
                }

                VStack(spacing: 0) {
                    row("快捷键", "keyboard", shortcuts.shortcuts.isEmpty ? "未设置" : "已设置 \(shortcuts.shortcuts.count) 项", .shortcuts)
                    Divider().padding(.leading, 48)
                    row("每周计划", "calendar.badge.clock", model.planStatus, .plans)
                    Divider().padding(.leading, 48)
                    row("通用", "gearshape", "合盖保护下限 \(Int(model.batteryFloor))%", .general)
                }
                .background(Color(nsColor: .controlBackgroundColor).opacity(opaque ? 1 : 0.72), in: .rect(cornerRadius: 15))
            }
            .padding(22)
        }
    }

    private func row(_ title: String, _ symbol: String, _ value: String, _ page: SettingsPage) -> some View {
        Button { model.select(page) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(accent).frame(width: 22)
                Text(title).font(.headline)
                Spacer()
                Text(value).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(FeedbackRowStyle())
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

private struct PowerShortcutSettings: View {
    @ObservedObject var model: PowerShortcuts

    private static let hasTeamSignature: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var signingInfo: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &signingInfo) == errSecSuccess,
              let info = signingInfo as? [String: Any] else { return false }
        return info[kSecCodeInfoTeamIdentifier as String] is String
    }()

    var body: some View {
        Form {
            Section {
                ForEach(ImmediatePowerAction.allCases, id: \.self) { action in
                    LabeledContent {
                        KeyboardShortcuts.Recorder(shortcut: Binding(
                            get: { model.shortcuts[action] },
                            set: { model.change($0, for: action) }
                        ))
                        .shortcutValidation { shortcut in
                            if let message = model.conflict(for: shortcut, excluding: action) {
                                return .disallow(reason: message)
                            }
                            return .allow
                        }
                        .accessibilityLabel("设置\(action.title)的快捷键")
                        .disabled(model.isSaving)
                    } label: {
                        Label(action.title, systemImage: action.symbol)
                        if let error = model.errors[action] {
                            Text(error).foregroundStyle(.red)
                        } else if action == .displaySleep {
                            Text("Mac 可能继续运行。")
                        }
                    }
                }
            } footer: {
                Text("Sleepless 在菜单栏运行时可用。松开组合键后执行，按 Esc 取消录制。")
            }

            Section("快捷指令") {
                if Self.hasTeamSignature {
                    Text("在 macOS「快捷指令」中搜索 Sleepless，即可把这些动作加入流程。")
                        .foregroundStyle(.secondary)
                } else {
                    Text("系统「快捷指令」需要带 Apple 团队签名的 Sleepless。")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

@MainActor
func makeSleeplessSettingsWindow(_ settings: SleeplessSettings) -> NSWindowController {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 570, height: 380),
        styleMask: [.titled, .closable, .resizable],
        backing: .buffered,
        defer: false
    )
    window.title = "Sleepless 设置"
    window.titleVisibility = .hidden
    window.contentViewController = NSHostingController(rootView: settings)
    window.setContentSize(NSSize(width: 570, height: 380))
    window.contentMinSize = NSSize(width: 510, height: 360)
    window.isReleasedWhenClosed = false
    window.center()
    return NSWindowController(window: window)
}
