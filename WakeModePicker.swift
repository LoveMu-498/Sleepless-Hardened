import AppKit
import SwiftUI

@MainActor
final class WakeModePickerModel: ObservableObject {
    @Published private(set) var active: WakeMode?
    @Published private(set) var pending: WakeModeChange?
    @Published var isPopoverVisible = false
    @Published var isConfirmingQuit = false

    // A pending confirmation owns the visible selection until it finishes closing.
    func sync(active mode: WakeMode?, request: WakeModeChange?) {
        if let request, pending != request { pending = request }
        if pending == nil, active != mode { active = mode }
    }

    func finishConfirmation(_ mode: WakeMode?) {
        pending = nil
        if active != mode { active = mode }
    }

    func selection(preview: WakeMode?) -> WakeMode? { preview ?? active }

    func titleDirection(_ mode: WakeMode) -> Int {
        guard let active else { return 0 }
        return (mode.rawValue - active.rawValue).signum()
    }
}

@MainActor
func makeWakeModePicker(model: WakeModePickerModel, select: @escaping (WakeMode) -> Void,
                        cancel: @escaping () -> Void, confirm: @escaping () -> Void) -> NSView {
    let host = WakePopoverHost(rootView: WakeModePicker(model: model, select: select, cancel: cancel, confirm: confirm))
    host.sizingOptions = []
    return host
}

@MainActor
func makeWakeTitle(model: WakeModePickerModel) -> NSView {
    WakePopoverHost(rootView: WakeTitle(model: model))
}

private struct WakeTitle: View {
    @ObservedObject var model: WakeModePickerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Keep each title in its lane so an interrupted change can reverse in place.
        ZStack(alignment: .leading) {
            ForEach(WakeMode.allCases) { mode in
                let distance = model.titleDirection(mode)
                Text(mode.title)
                    .offset(x: reduceMotion ? 0 : CGFloat(distance) * 64)
                    .opacity(distance == 0 && model.active != nil ? 1 : 0)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .fixedSize()
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.active)
        .accessibilityHidden(true) // The attributed status label reads the entire sentence.
    }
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
    @Published private(set) var summary = ""

    func showSummary(_ value: String) {
        if summary != value { summary = value }
    }
}

extension WakePreferences {
    func menuSummary(unlimitedPending: Bool) -> String {
        var parts: [String] = []
        if unlimitedPending {
            parts.append("本次不限时")
        } else {
            switch timer {
            case .off: break
            case .minutes(let minutes):
                parts.append(minutes.isMultiple(of: 60) ? "\(minutes / 60) 小时" : "\(minutes) 分钟")
            case .until(let date):
                parts.append(date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()))
            }
        }
        if let batteryLimit { parts.append("电量 ≤ \(batteryLimit)%") }
        return parts.joined(separator: "   ")
    }
}

struct FeedbackRowStyle: ButtonStyle {
    var radius: CGFloat = 12
    var fill: Double = 0
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let highlight = enabled && hovered
        configuration.label
            .background(Color.primary.opacity(fill + (pressed ? 0.12 : highlight ? 0.055 : 0)),
                        in: RoundedRectangle(cornerRadius: radius))
            .opacity(enabled ? 1 : 0.46)
            .animation(reduced ? nil : .easeOut(duration: 0.10), value: highlight)
            .animation(reduced || pressed ? nil : .easeOut(duration: 0.12), value: pressed)
            .onHover { hovered = $0 }
    }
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
    var body: some View {
        let warning = model.hasError ? self.warning : nil
        let detail = model.expanded || warning != nil ? "" : model.summary
        Button(action: toggle) {
            WakeMenuRowLabel(title: warning ?? title, symbol: warning == nil ? symbol : "exclamationmark.circle",
                             tint: warning == nil ? .purple : .orange, chevron: "chevron.down",
                             flipped: model.expanded, detail: detail)
        }
        .buttonStyle(FeedbackRowStyle(fill: 0.055))
        .accessibilityLabel(warning ?? title)
        .accessibilityValue(model.expanded ? "已展开" : (detail.isEmpty ? "已收起" : "已收起，\(detail)"))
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
                label.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
            } else {
                label.background(Color.primary.opacity(hovered ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 12))
            }
            #else
            label.background(Color.primary.opacity(hovered ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 12))
            #endif
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("管理计划")
    }
}

let wakeRowInset: CGFloat = 10

private struct WakeMenuRowLabel: View {
    let title: String
    let symbol: String
    let tint: Color
    let chevron: String
    var flipped = false
    var detail = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer()
            if !detail.isEmpty {
                Text(detail).font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
            }
            Image(systemName: chevron)
                .rotationEffect(.degrees(flipped ? 180 : 0))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: flipped)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, wakeRowInset)
        .frame(height: 30)
        .contentShape(Rectangle())
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 12))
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
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            Text(running ? "正在保持不休眠" : "选择不休眠档位")
                .contentTransition(.opacity)
                .font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 8)
            if running {
                Button(action: stop) {
                    Label("结束", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .contentShape(Capsule())
                        .contentShape(.focusEffect, Capsule())
                }
                .buttonStyle(FeedbackRowStyle(radius: 13, fill: 0.055))
                .disabled(model.pending != nil)
                .help("结束保持运行")
                .accessibilityLabel("结束保持运行")
                .transition(.opacity)
            }
        }
        .padding(.leading, wakeRowInset)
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

enum WakePickerSize {
    static let closed: CGFloat = 54
    static let open: CGFloat = 112

    static func progress(_ height: CGFloat) -> CGFloat {
        min(1, max(0, (height - closed) / (open - closed)))
    }
}

private struct WakeConfirmation: View {
    let request: WakeModeChange
    let cancel: () -> Void
    let confirm: () -> Void

    private var action: String {
        if request.to == .clamshell { return "开启合盖档" }
        if let mode = request.to { return "切换到" + mode.label }
        return "结束合盖档"
    }

    private var message: String {
        if request.to == .clamshell { return "合盖后 Mac 仍会运行。\n放进包前，请先结束保持运行。" }
        if let mode = request.to { return "切换到「" + mode.label + "」后，合盖将遵循 macOS 的休眠策略。" }
        return "结束后，合盖和闲置都将遵循 macOS 的休眠策略。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(action + "？", systemImage: "laptopcomputer")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(action + "？")
            Text(message).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button(action, action: confirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
            }
        }
        .padding(12)
    }
}

private struct WakeModePicker: View {
    @ObservedObject var model: WakeModePickerModel
    let select: (WakeMode) -> Void
    let cancel: () -> Void
    let confirm: () -> Void

    @State private var preview: WakeMode?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var highlighted: WakeMode? { model.selection(preview: preview) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let lane = width / CGFloat(WakeMode.allCases.count)
            ZStack(alignment: .topLeading) {
                segments(lane: lane)
                    .frame(height: WakePickerSize.closed)
                    .allowsHitTesting(model.pending == nil)
                    .accessibilityHidden(model.pending != nil)
                    .disabled(model.pending != nil)
                if let request = model.pending {
                    let progress = WakePickerSize.progress(geometry.size.height)
                    let panelWidth = lane - 8 + (width - lane + 8) * progress
                    let panelHeight = 46 + (WakePickerSize.open - 46) * progress
                    WakeConfirmation(request: request, cancel: cancel, confirm: confirm)
                        .frame(width: width, height: WakePickerSize.open)
                        .scaleEffect(panelWidth / max(width, 1))
                        .opacity(max(0, (progress - 0.32) / 0.68))
                        .frame(width: panelWidth, height: panelHeight)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .overlay {
                            Image(systemName: "laptopcomputer")
                                .font(.system(size: 14, weight: .semibold))
                                .opacity(max(0, 1 - progress * 2))
                                .accessibilityHidden(true)
                        }
                        .clipShape(.rect(cornerRadius: 14 + 4 * progress))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14 + 4 * progress)
                                .strokeBorder(Color.purple.opacity(0.45))
                        }
                        .offset(x: (lane * 2 + 4) * (1 - progress), y: 4 * (1 - progress))
                        .opacity(min(1, progress * 5))
                        .allowsHitTesting(progress >= 1)
                        .disabled(progress < 1)
                        .accessibilityHidden(progress < 1)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("不休眠档位")
    }

    private func segments(lane: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            WakeGlassTrack(radius: 18)
            if let highlighted {
                WakeGlassThumb(tint: highlighted == .clamshell ? .orange : .purple, radius: 14)
                    .frame(width: max(0, lane - 8), height: 46)
                    .offset(x: CGFloat(highlighted.rawValue) * lane + 4)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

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
                        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(WakeSegmentStyle(radius: 14))
                    .accessibilityLabel(mode.title)
                    .accessibilityAddTraits(model.active == mode ? .isSelected : [])
                }
            }
        }
        .animation(reduceMotion || preview != nil ? nil : .easeInOut(duration: 0.22), value: highlighted)
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .simultaneousGesture(DragGesture(minimumDistance: 8)
            .onChanged { preview = mode(at: $0.location.x, lane: lane) }
            .onEnded {
                let point = $0.location
                if CGRect(x: 0, y: 0, width: lane * 3, height: WakePickerSize.closed)
                    .insetBy(dx: -12, dy: -12).contains(point) {
                    select(mode(at: point.x, lane: lane))
                }
                preview = nil
            })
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
        case .off: "默认，连续运行最多 16 小时"
        case .minutes(let minutes): minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时"
        case .custom: "指定结束时间"
        }
    }
}

@MainActor
final class WakeTimerPickerModel: ObservableObject {
    @Published var unlimited = false
    @Published var selection: WakeTimerOption = .off
    @Published private(set) var interaction = 0

    func cancelInteraction() { interaction &+= 1 }
}

// The six regular choices are always available. Only a continuous hold past the
// last lane can remove the deadline. A preview never modifies the session.
struct WakeTimerDrag: Equatable {
    static let hold: TimeInterval = 0.9
    static let extraWidth: CGFloat = 32
    private(set) var option: WakeTimerOption?
    static let overtravel: CGFloat = 5
    private(set) var thumbOrigin: CGFloat?
    private(set) var pull: CGFloat = 0
    private(set) var entered: TimeInterval?

    enum Release: Equatable {
        case select(WakeTimerOption), unlimited, cancel
    }

    mutating func move(_ point: CGPoint, width: CGFloat, now: TimeInterval) {
        let track = width - Self.extraWidth
        // Once armed, keep tracking outside the popover, even on a diagonal.
        let threshold = track + 12
        let held = entered != nil && point.x >= threshold
        guard track > 0, point.x >= -12, held || (-12...42).contains(point.y) else {
            self = Self()
            return
        }
        let options = WakeTimerOption.all
        let lane = track / CGFloat(options.count)
        let x = min(threshold, max(0, point.x))
        option = options[min(options.count - 1, Int(x / lane))]
        let lastCenter = track - lane / 2
        let fraction = max(0, (x - lastCenter) / (threshold - lastCenter))
        pull = fraction * (2 - fraction)
        thumbOrigin = min(track - lane, max(0, x - lane / 2)) + pull * Self.overtravel
        if point.x >= threshold {
            if entered == nil { entered = now }
        } else {
            entered = nil
        }
    }

    func release(_ point: CGPoint, width: CGFloat, now: TimeInterval) -> Release {
        var final = self
        final.move(point, width: width, now: now)
        guard let option = final.option else { return .cancel }
        if point.x <= width - Self.extraWidth { return .select(option) }
        guard let start = final.entered, now >= start + Self.hold else { return .cancel }
        return .unlimited
    }
}

@MainActor
func makeWakeTimerPicker(model: WakeTimerPickerModel, select: @escaping (WakeTimerOption) -> Void,
                         confirm: @escaping () -> Void) -> NSView {
    let view = WakePopoverHost(rootView: WakeTimerPicker(model: model, select: select, confirm: confirm))
    view.sizingOptions = []
    return view
}

private struct WakeTimerPicker: View {
    @ObservedObject var model: WakeTimerPickerModel
    let select: (WakeTimerOption) -> Void
    let confirm: () -> Void

    var body: some View {
        WakeTimerTrack(selection: model.selection, unlimited: model.unlimited, select: select, confirm: confirm)
            .id(model.interaction)
            .frame(height: 30)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("定时")
    }
}

private struct WakeTimerTrack: View {
    let selection: WakeTimerOption
    let unlimited: Bool
    let select: (WakeTimerOption) -> Void
    let confirm: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var tracking = false
    @State private var drag = WakeTimerDrag()
    @State private var asking = false
    @State private var completedHold: TimeInterval?

    var body: some View {
        if asking {
            HStack(spacing: 6) {
                Text("本次不限时？").font(.callout)
                Spacer(minLength: 0)
                Button("取消") { asking = false }.keyboardShortcut(.cancelAction)
                Button("确认不限时") {
                    asking = false
                    confirm()
                }
                .buttonStyle(.borderedProminent).tint(.purple)
            }
            .controlSize(.small)
        } else {
            GeometryReader { geometry in
                let width = geometry.size.width
                let options = WakeTimerOption.all
                let track = max(1, width - WakeTimerDrag.extraWidth)
                let lane = track / CGFloat(options.count)
                let index = options.firstIndex(of: selection) ?? 0
                let origin = drag.thumbOrigin ?? CGFloat(index) * lane
                let ready = drag.entered != nil && completedHold == drag.entered
                let infinite = ready || (unlimited && drag.option == nil)
                ZStack(alignment: .leading) {
                    WakeGlassTrack().frame(width: track)
                    WakeGlassThumb(tint: .purple, radius: infinite ? 14 : 12)
                        .frame(width: infinite ? 28 : max(0, lane - 4), height: infinite ? 28 : 26)
                        .offset(x: infinite ? width - 28 : origin + 2)
                        .animation(reduceMotion || drag.thumbOrigin != nil ? nil : .easeOut(duration: 0.14), value: origin)
                        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0), value: infinite)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    HStack(spacing: 0) {
                        ForEach(options, id: \.self) { option in
                            Button {
                                if !tracking { select(option) }
                            } label: {
                                Text(option.label)
                                    .font(.system(size: 11, weight: .semibold))
                                    .fixedSize()
                                    .frame(width: lane, height: 30)
                                    .help(option.accessibilityTitle)
                                    .contentShape(Rectangle())
                                    .contentShape(.focusEffect, Capsule())
                            }
                            .buttonStyle(WakeSegmentStyle(inset: 0))
                            .accessibilityLabel(option.accessibilityTitle)
                            .accessibilityAddTraits(!unlimited && selection == option ? .isSelected : [])
                        }
                        Button {
                            if !tracking && !unlimited {
                                asking = true
                            }
                        } label: {
                            WakeUnlimitedFeedback(pull: drag.pull, entered: drag.entered,
                                                  selected: infinite, completedHold: $completedHold)
                                .contentShape(Circle())
                        }
                        .buttonStyle(WakeSegmentStyle(inset: 0))
                        .frame(width: WakeTimerDrag.extraWidth, alignment: .trailing)
                        .accessibilityLabel("本次不限时")
                        .accessibilityAddTraits(unlimited ? .isSelected : [])
                        .help(unlimited ? "本次不限时，选择其他定时可恢复截止时间" : "向右拖到底并按住，或点按后确认本次不限时")
                    }
                }
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 5, coordinateSpace: .local)
                    .updating($tracking) { _, tracking, _ in tracking = true }
                    .onChanged { value in
                        drag.move(value.location, width: width, now: ProcessInfo.processInfo.systemUptime)
                    }
                    .onEnded { value in
                        let result = drag.release(value.location, width: width, now: ProcessInfo.processInfo.systemUptime)
                        drag = WakeTimerDrag()
                        switch result {
                        case .select(let option): select(option)
                        case .unlimited: if !unlimited { confirm() }
                        case .cancel: break
                        }
                    })
                .onChange(of: tracking) { if !tracking { drag = WakeTimerDrag() } }
            }
        }
    }
}

private struct InfinityStroke: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0.5, y: 0.5))
        path.addCurve(to: CGPoint(x: 0, y: 0.5), control1: CGPoint(x: 0.27, y: -0.31), control2: CGPoint(x: 0, y: -0.01))
        path.addCurve(to: CGPoint(x: 0.5, y: 0.5), control1: CGPoint(x: 0, y: 1.01), control2: CGPoint(x: 0.27, y: 1.31))
        path.addCurve(to: CGPoint(x: 1, y: 0.5), control1: CGPoint(x: 0.73, y: -0.31), control2: CGPoint(x: 1, y: -0.01))
        path.addCurve(to: CGPoint(x: 0.5, y: 0.5), control1: CGPoint(x: 1, y: 1.01), control2: CGPoint(x: 0.73, y: 1.31))
        return path.applying(CGAffineTransform(scaleX: rect.width, y: rect.height))
    }
}

private struct WakeUnlimitedFeedback: View {
    let pull: CGFloat
    let entered: TimeInterval?
    let selected: Bool
    @Binding var completedHold: TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 0.0

    var body: some View {
        let filled = selected
        let drawing = entered != nil
        let pen = StrokeStyle(lineWidth: filled ? 2.1 : 1.55, lineCap: .round)
        ZStack {
            Circle().strokeBorder(pull > 0 ? Color.purple.opacity(0.6) : Color.primary.opacity(0.24),
                                  lineWidth: filled ? 0 : 0.8)
            ZStack {
                InfinityStroke().stroke(Color.primary.opacity(filled ? 1 : (drawing ? 0.18 : 0.62)), style: pen)
                if drawing && !filled {
                    InfinityStroke().trim(from: 0, to: progress).stroke(.purple, style: pen)
                }
            }
            .frame(width: filled ? 19 : 15, height: filled ? 11 : 9)
        }
        .frame(width: 28, height: 28)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0), value: filled)
        .task(id: entered) {
            progress = 0
            completedHold = nil
            guard let entered else { return }
            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime - entered
                progress = min(1, max(0, elapsed / WakeTimerDrag.hold))
                if progress >= 1 {
                    completedHold = entered
                    break
                }
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 90 : 16))
            }
        }
    }
}

struct WakeGlassTrack: View {
    var radius: CGFloat = 15
    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color.primary.opacity(0.055))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.08)) }
    }
}

struct WakeGlassThumb: View {
    let tint: Color
    var radius: CGFloat = 12
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), !reduceTransparency {
            RoundedRectangle(cornerRadius: radius).fill(.clear)
                .glassEffect(.regular.tint(tint.opacity(0.26)), in: .rect(cornerRadius: radius))
        } else {
            solidThumb
        }
        #else
        solidThumb
        #endif
    }

    private var solidThumb: some View {
        RoundedRectangle(cornerRadius: radius).fill(tint.opacity(0.19))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(tint.opacity(0.50)) }
    }
}

private struct WakeSegmentStyle: ButtonStyle {
    var radius: CGFloat = 12
    var inset: CGFloat = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(inset)
            .background(configuration.isPressed ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: radius))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.15), value: configuration.isPressed)
    }
}
