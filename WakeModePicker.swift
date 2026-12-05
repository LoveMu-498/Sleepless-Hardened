import AppKit
import SwiftUI

@MainActor
final class WakeModePickerModel: ObservableObject {
    @Published var active: WakeMode?
    @Published var pending: WakeModeChange?
    @Published var isPopoverVisible = false
    @Published var isConfirmingQuit = false
}

@MainActor
func makeWakeModePicker(model: WakeModePickerModel, select: @escaping (WakeMode) -> Void) -> NSView {
    WakePopoverHost(rootView: WakeModePicker(model: model, select: select))
}

@MainActor
func makeWakeStatus(model: WakeModePickerModel, stop: @escaping () -> Void) -> NSView {
    WakePopoverHost(rootView: WakeStatusHeader(model: model, stop: stop))
}

@MainActor
func makeWakeQuitControl(model: WakeModePickerModel, quit: @escaping () -> Void) -> NSView {
    WakePopoverHost(rootView: WakeQuitControl(model: model, quit: quit))
}

@MainActor
final class WakeDisclosureModel: ObservableObject {
    @Published var expanded = false
    @Published var hasError = false
}

@MainActor
func makeWakeDisclosureButton(model: WakeDisclosureModel, title: String, symbol: String,
                              warning: String? = nil, toggle: @escaping () -> Void) -> NSView {
    WakePopoverHost(rootView: WakeDisclosureButton(model: model, title: title, symbol: symbol,
                                                    warning: warning, toggle: toggle))
}

private struct WakeDisclosureButton: View {
    @ObservedObject var model: WakeDisclosureModel
    let title: String
    let symbol: String
    let warning: String?
    let toggle: () -> Void
    @State private var hovered = false

    var body: some View {
        let warning = model.hasError ? self.warning : nil
        Button(action: toggle) {
            WakeMenuRowLabel(title: warning ?? title, symbol: warning == nil ? symbol : "exclamationmark.circle",
                             tint: warning == nil ? .purple : .orange, chevron: "chevron.down",
                             flipped: model.expanded)
                .background(Color.primary.opacity(hovered ? 0.10 : 0.055), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(warning ?? title)
        .accessibilityValue(model.expanded ? "已展开" : "已收起")
    }
}

@MainActor
func makeManagePlansButton(open: @escaping () -> Void) -> NSView {
    WakePopoverHost(rootView: WakeManagePlansButton(open: open))
}

private struct WakeManagePlansButton: View {
    let open: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            let label = WakeMenuRowLabel(title: "管理计划", symbol: "calendar.badge.clock", tint: .purple,
                                         chevron: "chevron.forward")
            #if compiler(>=6.2)
            if #available(macOS 26, *), !reduceTransparency {
                label.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 10))
            } else {
                label.background(Color.primary.opacity(hovered ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 10))
            }
            #else
            label.background(Color.primary.opacity(hovered ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 10))
            #endif
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("管理计划")
    }
}

private struct WakeMenuRowLabel: View {
    let title: String
    let symbol: String
    let tint: Color
    let chevron: String
    var flipped = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer()
            Image(systemName: chevron)
                .rotationEffect(.degrees(flipped ? 180 : 0))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: flipped)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .contentShape(Rectangle())
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 10))
    }
}

final class WakePopoverHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct WakeStatusHeader: View {
    @ObservedObject var model: WakeModePickerModel
    let stop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let running = model.active != nil
        HStack(spacing: 7) {
            if running {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                    .overlay {
                        if model.isPopoverVisible && !reduceMotion { WakeActivityPulse() }
                    }
                    .frame(width: 14, height: 14)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            Text(running ? "正在保持运行" : "选择不休眠档位")
                .font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 8)
            if running {
                Button(action: stop) {
                    Label("结束", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                        .contentShape(.focusEffect, Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.pending != nil)
                .help("结束保持运行")
                .accessibilityLabel("结束保持运行")
                .transition(.opacity)
            }
        }
        .frame(height: 30)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: running)
    }
}

private struct WakeActivityPulse: View {
    @State private var expanding = false

    var body: some View {
        Circle().strokeBorder(Color.green, lineWidth: 0.8)
            .scaleEffect(expanding ? 2.05 : 0.9)
            .opacity(expanding ? 0 : 0.64)
            .onAppear {
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) {
                    expanding = true
                }
            }
    }
}

private struct WakeQuitControl: View {
    @ObservedObject var model: WakeModePickerModel
    let quit: () -> Void

    var body: some View {
        WakeQuitButton(confirming: model.isConfirmingQuit, action: quit)
            .disabled(model.isConfirmingQuit)
    }
}

private struct WakeQuitButton: View {
    let confirming: Bool
    let action: () -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: "power")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 30, height: 30)
                .contentShape(.focusEffect, Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(WakeQuitStyle(hovered: hovered, focused: focused, confirming: confirming))
        .focused($focused)
        .onHover { hovered = $0 }
        .help(confirming ? "请在卡片内确认退出" : "退出 Sleepless")
        .accessibilityLabel("退出 Sleepless")
    }
}

private enum WakeQuitState {
    case ready, hover, pressed, focused, disabled, confirming

    init(confirming: Bool, enabled: Bool, pressed: Bool, focused: Bool, hovered: Bool) {
        if confirming { self = .confirming }
        else if !enabled { self = .disabled }
        else if pressed { self = .pressed }
        else if focused { self = .focused }
        else if hovered { self = .hover }
        else { self = .ready }
    }

    var fillOpacity: Double {
        switch self {
        case .ready: 0.14
        case .hover: 0.25
        case .pressed: 0.35
        case .focused: 0.20
        case .disabled: 0.07
        case .confirming: 0.19
        }
    }
}

private struct WakeQuitStyle: ButtonStyle {
    let hovered: Bool
    let focused: Bool
    let confirming: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let state = WakeQuitState(confirming: confirming, enabled: enabled, pressed: configuration.isPressed,
                                  focused: focused, hovered: hovered)
        let tint = colorScheme == .dark ? Color.red : Color(red: 0.71, green: 0.09, blue: 0.14)
        configuration.label
            .foregroundStyle(tint.opacity(state == .disabled ? 0.48 : 1))
            .background(tint.opacity(state.fillOpacity), in: Circle())
            .overlay {
                Circle().strokeBorder(tint.opacity(state == .disabled ? 0.14 : 0.5), style: StrokeStyle(
                    lineWidth: state == .focused ? 2 : 1,
                    dash: state == .confirming ? [2, 2] : []
                ))
            }
            .scaleEffect(state == .pressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: state)
    }
}

private struct WakeModePicker: View {
    @ObservedObject var model: WakeModePickerModel
    let select: (WakeMode) -> Void

    @State private var preview: WakeMode?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var highlighted: WakeMode { preview ?? model.pending?.to ?? model.active ?? .idle }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let lane = width / CGFloat(WakeMode.allCases.count)
            ZStack(alignment: .leading) {
                WakeGlassTrack()
                WakeGlassThumb(tint: highlighted == .clamshell ? .orange : .purple)
                    .frame(width: max(0, lane - 8), height: 46)
                    .offset(x: CGFloat(highlighted.rawValue) * lane + 4)
                    .opacity(preview != nil || model.active != nil || model.pending != nil ? 1 : 0.56)
                    .animation(reduceMotion || preview != nil ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.15),
                               value: highlighted)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                HStack(spacing: 0) {
                    ForEach(WakeMode.allCases) { mode in
                        Button {
                            if preview == nil { select(mode) }
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: mode.symbol)
                                    .font(.system(size: 14, weight: .semibold))
                                    .accessibilityHidden(true)
                                Text(mode.label)
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .contentShape(.focusEffect, Capsule())
                        }
                        .buttonStyle(WakeSegmentStyle())
                        .accessibilityLabel(mode.title)
                        .accessibilityAddTraits(model.active == mode ? .isSelected : [])
                    }
                }
            }
            .contentShape(Capsule())
            .simultaneousGesture(DragGesture(minimumDistance: 8)
                .onChanged { preview = mode(at: $0.location.x, lane: lane) }
                .onEnded {
                    let point = $0.location
                    if CGRect(origin: .zero, size: geometry.size).insetBy(dx: -12, dy: -12).contains(point) {
                        select(mode(at: point.x, lane: lane))
                    }
                    preview = nil
                })
        }
        .frame(height: 54)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("不休眠档位")
    }

    private func mode(at x: CGFloat, lane: CGFloat) -> WakeMode {
        guard lane > 0 else { return .idle }
        let index = min(max(Int(x / lane), 0), WakeMode.allCases.count - 1)
        return WakeMode.allCases[index]
    }
}

enum WakeTimerOption: Hashable {
    case off, minutes(Int), custom

    static let all: [Self] = [.off] + WakeTimerChoice.presets.map(Self.minutes) + [.custom]

    var label: String {
        switch self {
        case .off: "Off"
        case .minutes(let minutes): minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
        case .custom: "指定…"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .off: "不设定时"
        case .minutes(let minutes): minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时"
        case .custom: "指定结束时间"
        }
    }
}

@MainActor
final class WakeTimerPickerModel: ObservableObject {
    @Published var selection: WakeTimerOption = .off
}

@MainActor
func makeWakeTimerPicker(model: WakeTimerPickerModel, select: @escaping (WakeTimerOption) -> Void) -> NSView {
    let view = WakePopoverHost(rootView: WakeTimerPicker(model: model, select: select))
    view.sizingOptions = []
    return view
}

private struct WakeTimerPicker: View {
    @ObservedObject var model: WakeTimerPickerModel
    let select: (WakeTimerOption) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var preview: WakeTimerOption?

    var body: some View {
        let options = WakeTimerOption.all
        let highlighted = preview ?? model.selection
        GeometryReader { geometry in
            let lane = geometry.size.width / CGFloat(options.count)
            let index = options.firstIndex(of: highlighted) ?? 0
            ZStack(alignment: .leading) {
                WakeGlassTrack()
                WakeGlassThumb(tint: .purple)
                    .frame(width: max(0, lane - 4), height: 24)
                    .offset(x: CGFloat(index) * lane + 2)
                    .animation(reduceMotion || preview != nil ? nil : .easeOut(duration: 0.16), value: highlighted)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                HStack(spacing: 0) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            if preview == nil { select(option) }
                        } label: {
                            Text(option.label)
                                .font(.system(size: 11, weight: .semibold))
                                .fixedSize()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .contentShape(.focusEffect, Capsule())
                        }
                        .buttonStyle(WakeSegmentStyle())
                        .accessibilityLabel(option.accessibilityTitle)
                        .accessibilityAddTraits(model.selection == option ? .isSelected : [])
                    }
                }
            }
            .contentShape(Capsule())
            .simultaneousGesture(DragGesture(minimumDistance: 8)
                .updating($preview) { drag, preview, _ in
                    preview = option(at: drag.location.x, lane: lane)
                }
                .onEnded { drag in
                    let track = CGRect(origin: .zero, size: geometry.size).insetBy(dx: -12, dy: -12)
                    if track.contains(drag.location) { select(option(at: drag.location.x, lane: lane)) }
                })
        }
        .frame(height: 30)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("定时")
    }

    private func option(at x: CGFloat, lane: CGFloat) -> WakeTimerOption {
        guard lane > 0 else { return model.selection }
        let options = WakeTimerOption.all
        let index = min(max(Int(x / lane), 0), options.count - 1)
        return options[index]
    }
}

private struct WakeGlassTrack: View {
    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.055))
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
    }
}

private struct WakeGlassThumb: View {
    let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), !reduceTransparency {
            Capsule().fill(.clear).glassEffect(.regular.tint(tint.opacity(0.26)), in: .capsule)
        } else {
            solidThumb
        }
        #else
        solidThumb
        #endif
    }

    private var solidThumb: some View {
        Capsule().fill(tint.opacity(0.19)).overlay { Capsule().strokeBorder(tint.opacity(0.50)) }
    }
}

private struct WakeSegmentStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(4)
            .background(configuration.isPressed ? Color.primary.opacity(0.06) : Color.clear, in: Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.15), value: configuration.isPressed)
    }
}
