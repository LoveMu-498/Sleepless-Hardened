import AppKit
import KeyboardShortcuts
import Security
import SwiftUI

enum SettingsPage: Hashable {
    case shortcuts, plans, general
}

@MainActor
final class SleeplessSettingsModel: ObservableObject {
    @Published var page: SettingsPage = .shortcuts
    @Published var loginEnabled = false
    @Published var batteryFloor = Double(floorDefault)
    @Published var generalError: String?
    @Published var planLoadError: String?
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
        TabView(selection: $model.page) {
            Tab("快捷键", systemImage: "keyboard", value: .shortcuts) {
                PowerShortcutSettings(model: shortcuts)
            }

            Tab("每周计划", systemImage: "calendar", value: .plans) {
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
                        .padding(20)
                }
            }

            Tab("通用", systemImage: "gearshape", value: .general) {
                general
            }
        }
        .onChange(of: model.page) { _, page in
            if page == .plans { showPlan() }
        }
        .frame(minWidth: 510, minHeight: 360)
    }

    private var floorBinding: Binding<Double> {
        Binding(get: { model.batteryFloor }, set: { setFloor(Int($0.rounded())) })
    }

    private var floorPercentage: String { "\(Int(model.batteryFloor))%" }

    private var general: some View {
        Form {
            Section {
                Toggle("登录时启动", isOn: Binding(get: { model.loginEnabled }, set: setLogin))
                    .toggleStyle(.switch)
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
                    Button("试听", action: testReminder)
                        .accessibilityLabel("试听合盖提醒音")
                }
            }
            if let error = model.generalError {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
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
                        Text(action.title)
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
    }
}

@MainActor
func makeSleeplessSettingsWindow(_ settings: SleeplessSettings) -> NSWindowController {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 550, height: 420),
        styleMask: [.titled, .closable, .resizable],
        backing: .buffered,
        defer: false
    )
    window.title = "Sleepless 设置"
    window.contentViewController = NSHostingController(rootView: settings)
    window.setContentSize(NSSize(width: 550, height: 420))
    window.contentMinSize = NSSize(width: 510, height: 360)
    window.isReleasedWhenClosed = false
    window.center()
    return NSWindowController(window: window)
}
