// App.swift. Sleepless: a standalone menu-bar toggle that keeps the Mac running
// with the lid closed (on battery, no external display) via `pmset disablesleep`.
//
// Mechanism (verified live on this machine; disablesleep is UNDOCUMENTED in
// pmset(1) but real. It sets IORegistry "SleepDisabled" = Yes and disables
// idle + Apple-menu + lid-close clamshell sleep):
//   ON : sudo pmset -a disablesleep 1
//   OFF: sudo pmset -a disablesleep 0
//   READ (no root): pmset -g (validate status and SleepDisabled; missing requires IORegistry read)
// The OFF/ON commands run passwordless via a tightly-scoped /etc/sudoers.d drop-in.
// disablesleep is runtime-only and resets to 0 on reboot, and that reset is a
// deliberate safety feature; the app does NOT auto re-arm.
//
// Left-click the menu-bar icon to open the keep-awake controls.
// Right-click to open its native menu for one-shot power actions.
//
// The coffee-cup metaphor is literal: an EMPTY cup means the Mac sleeps normally, a
// FULL cup means it is being kept awake (caffeinated), and a full cup with a small
// dot means it is awake on battery with the auto-off safety net live.
//
// Weekly rules persist; automatic resume grants are session-only. No daemon is installed.
// Build with build.sh.
import AppKit
import ServiceManagement

// MARK: - Tunables
private let pollInterval: TimeInterval = 30
// Battery-floor config (user-adjustable in Settings; persisted in UserDefaults).
private let floorKey = "batteryFloorPercent"
private let clamshellLimitKey = "clamshellSessionBatteryLimit"
let floorDefault = 15
let floorMin = 5
let floorMax = 50

// MARK: - Menu-bar state glyph (native SF Symbols, MONOCHROME template — state by SHAPE)
// macOS convention: a menu-bar extra is a template image (no colour) so it adapts to light/dark
// bars and inverts on highlight. State is read from the SILHOUETTE, not colour. The old
// empty-vs-filled cups looked near-identical at 16 px, so OFF and ON deliberately use different
// objects that remain legible at the real menu-bar render size:
//   OFF   (sleeps normally)        = moon.zzz                   moon + Zs (asleep)
//   ON    (kept awake, on power)   = cup.and.heat.waves.fill   hot cup with rising steam (awake)
//   ARMED (kept awake, on battery) = cup.and.heat.waves.fill + a small dot (awake, safety net live)
// The moon-vs-cup silhouette change reads instantly even at 16 px; the armed dot is the only
// secondary mark. All template (monochrome) — SF Symbols only, no hand-drawn base paths.
enum SleepGlyph {
    case off
    case temporary
    case display
    case on
    case armed
}

private func makeCupGlyph(_ glyph: SleepGlyph) -> NSImage {
    let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold).applying(.init(scale: .medium))
    let name: String
    let description: String
    switch glyph {
    case .off: (name, description) = ("moon.zzz", "Sleepless 已关闭")
    case .temporary: (name, description) = ("hourglass", "熄屏不休眠")
    case .display: (name, description) = ("sun.max", "亮屏不休眠")
    case .on: (name, description) = ("cup.and.heat.waves.fill", "合盖保持运行")
    case .armed: (name, description) = ("cup.and.heat.waves.fill", "合盖保持运行，正在使用电池")
    }
    let base = NSImage(systemSymbolName: name, accessibilityDescription: description)?
        .withSymbolConfiguration(cfg)
        ?? NSImage(systemSymbolName: glyph == .off ? "moon.fill" : "cup.and.saucer.fill",
                   accessibilityDescription: description)
        ?? NSImage()

    guard glyph == .armed else {
        base.isTemplate = true
        return base
    }
    // ARMED: full steaming cup + a small filled dot top-right (the "auto-off safety net is live"
    // mark). Drawn in template black so it tints + inverts with the menu bar exactly like the cup.
    let size = base.size
    guard size.width > 0, size.height > 0 else { base.isTemplate = true; return base }
    let composed = NSImage(size: size, flipped: false) { rect in
        base.draw(in: rect)
        let d = max(rect.height * 0.26, 4)
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.maxX - d, y: rect.maxY - d, width: d, height: d)).fill()
        return true
    }
    composed.isTemplate = true
    return composed
}

private let brandAccent = NSColor(srgbRed: 139/255.0, green: 92/255.0, blue: 246/255.0, alpha: 1)

private final class GlassTintView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func makeBackingLayer() -> CALayer { CAGradientLayer() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        guard let gradient = layer as? CAGradientLayer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ink = NSColor(srgbRed: 0.09, green: 0.065, blue: 0.15, alpha: 1)
        gradient.colors = dark
            ? [brandAccent.withAlphaComponent(0.16).cgColor, ink.withAlphaComponent(0.56).cgColor]
            : [brandAccent.withAlphaComponent(0.075).cgColor, NSColor.white.withAlphaComponent(0.14).cgColor]
        gradient.startPoint = CGPoint(x: 0.05, y: 1)
        gradient.endPoint = CGPoint(x: 0.75, y: 0.05)
    }
}

private final class CardView: NSView {
    var active = false { didSet { if active != oldValue { needsDisplay = true } } }
    var caution = false { didSet { if caution != oldValue { needsDisplay = true } } }
    var radius: CGFloat = 14
    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if active {
            let accent = caution ? NSColor.systemOrange : brandAccent
            layer?.backgroundColor = accent.withAlphaComponent(dark ? 0.18 : 0.10).cgColor
            layer?.borderColor = accent.withAlphaComponent(dark ? 0.60 : 0.42).cgColor
            layer?.borderWidth = 1
        } else {
            layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.06)
                                           : NSColor.black.withAlphaComponent(0.045)).cgColor
            layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.08)
                                       : NSColor.black.withAlphaComponent(0.06)).cgColor
            layer?.borderWidth = 1
        }
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
    }
}

@MainActor
private final class PopoverDisclosure: NSView {
    let content: NSView
    private var height: NSLayoutConstraint!
    var expanded = false

    init(_ content: NSView) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        content.isHidden = true
        height = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            height,
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    var displayedHeight: CGFloat { height.constant }
    func measureTarget() -> CGFloat {
        guard expanded else { return 0 }
        content.isHidden = false
        return ceil(content.fittingSize.height)
    }

    func setHeight(_ value: CGFloat) {
        height.constant = value
        content.isHidden = value == 0 && !expanded
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private lazy var powerMenu = makePowerMenu()
    private var powerActionTask: Task<Void, Error>?
    private let powerShortcuts = PowerShortcuts()
    private let settings = SleeplessSettingsModel()
    private lazy var settingsWindow = makeSettingsWindow()
    private var observedDisplaySleep = false
    private var timer: Timer?
    private let onGlyph = makeCupGlyph(.on)
    private let offGlyph = makeCupGlyph(.off)
    private let armedGlyph = makeCupGlyph(.armed)
    private let temporaryGlyph = makeCupGlyph(.temporary)
    private let displayGlyph = makeCupGlyph(.display)
    private let temporary = TemporaryWake()
    private var temporaryError: String?
    private let popover = NSPopover()
    private var mainCard: CardView!
    private var endForm: WakeSettingsView!
    private var conditionsDisclosure: PopoverDisclosure!
    private var plansDisclosure: PopoverDisclosure!
    private var disclosureTargets: [CGFloat] = []
    private var disclosureAnimation: Timer?
    private var popoverAnimationBeforeDisclosure: Bool?
    private let modePicker = WakeModePickerModel()
    private var modeSound: NSSound?
    private var conditionsButton: NSView!
    private let conditionsModel = WakeDisclosureModel()
    private var confirmationMessage: NSTextField!
    private var confirmationButton: NSButton!
    private var confirmationCard: CardView!
    private var sessionStatus: NSTextField!
    private var inlineError: NSTextField!
    private var inlineErrorMessage: String?
    private var safetyCard: CardView!
    private var safetyMessage: NSTextField!
    private var safetyCancel: NSButton!
    private var safetyResolve: NSButton!
    private let plansModel = WakeDisclosureModel()
    private let weeklyEditor = WeeklyPlanEditorModel()
    private var editorOriginal: Data?
    private var lastRenderedConditions: WakeEndConditions?
    private var wakePreferences = WakePreferences.defaults
    private var renderedPreferences: WakePreferences?
    private var activeTimerChoice: (choice: WakeTimerChoice, deadline: Date?)?
    private let wakePreferencesKey = "wakeEndPreferences"
    private var clamshellBatteryLimit: Int?
    private var pendingModeChange: WakeModeChange?
    private enum SafetyPrompt { case restore, exitSession, exit }
    private var safetyPrompt: SafetyPrompt?
    private var exitConfirmed = false
    private var countdownLabel: NSTextField!
    private var skipPlanButton: NSButton!
    private var clickMonitor: Any?
    private var batteryFloorPercent = floorDefault
    private var sleepState: SleepDisabledState = .normal
    private var isOn: Bool { sleepState != .normal }
    private var userForcedOn = false   // user deliberately turned it on; honor over the Low Power Mode auto-off (the hard battery floor still wins)

    private var engine = ScheduleEngine()
    private var lidWarning: LidWarningMonitor?
    private var scheduleTicker: Timer?
    private var lastConfigData: Data?
    private var configError: String?
    private var nextOffAttempt = Date.distantPast
    private var offFailureNotified = false
    private let cliSession = CLISession(id: UUID().uuidString, pid: ProcessInfo.processInfo.processIdentifier)
    private var lastSavedDeadline: Date?

    private let popoverWidth: CGFloat = 350
    private let popoverInset: CGFloat = 14
    private let cardInset: CGFloat = 12

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        batteryFloorPercent = min(max((UserDefaults.standard.object(forKey: floorKey) as? Int) ?? floorDefault, floorMin), floorMax)
        if let data = UserDefaults.standard.data(forKey: wakePreferencesKey),
           let saved = try? JSONDecoder().decode(WakePreferences.self, from: data) {
            wakePreferences = saved
        }
        let savedLimit = UserDefaults.standard.integer(forKey: clamshellLimitKey)
        if (1...99).contains(savedLimit) { clamshellBatteryLimit = savedLimit }
        // Icon-only extras should occupy a stable square slot. This prevents width changes when
        // swapping the visually distinct moon and cup SF Symbols and avoids needless menu-bar
        // reflow on every state change.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = offGlyph
            button.imageScaling = .scaleProportionallyDown
            button.action = #selector(statusClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityHelp("右键打开电源操作")
        }
        popover.behavior = .applicationDefined   // app-managed dismissal (no transient close/reopen flicker)
        popover.delegate = self

        lidWarning = LidWarningMonitor()
        initializeSchedules()
        powerShortcuts.start { [weak self] action, key in
            _ = self?.beginPowerAction(action, trigger: .hotKey(key))
        }
        refresh()   // reflect TRUE system state on launch (never a stale assumption)
        if isOn {
            showSafetyPrompt(.restore)
            openPopover()
        }
        timer = Timer.scheduledTimer(timeInterval: pollInterval, target: self,
                                     selector: #selector(poll), userInfo: nil, repeats: true)
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        scheduleTicker = Timer(timeInterval: 1, target: self, selector: #selector(scheduleTick), userInfo: nil, repeats: true)
        RunLoop.main.add(scheduleTicker!, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(scheduleWake), name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displaysSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        scheduleTick()
    }

    // MARK: - Menu bar content
    private func preparePopoverContent() {
        guard popover.contentViewController == nil else { return }
        popover.contentViewController = makeContentController()
        updateCountdownLabel()
        updateWakeControls()
    }

    private func makeContentController() -> NSViewController {
        let root = NSVisualEffectView()
        root.material = .popover
        root.blendingMode = .behindWindow
        root.state = .followsWindowActiveState
        let glassTint = GlassTintView()
        glassTint.wantsLayer = true
        glassTint.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(glassTint)
        NSLayoutConstraint.activate([
            glassTint.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            glassTint.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            glassTint.topAnchor.constraint(equalTo: root.topAnchor),
            glassTint.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        let mark = NSImageView(image: onGlyph)
        mark.contentTintColor = brandAccent
        mark.setAccessibilityElement(false)
        let title = makeLabel("Sleepless", font: .systemFont(ofSize: 15, weight: .semibold), color: .labelColor)
        let quitControl = makeWakeQuitControl(model: modePicker) { [weak self] in self?.quit() }
        let settingsButton = NSButton(
            image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置") ?? NSImage(),
            target: self, action: #selector(openSettingsFromMenu)
        )
        settingsButton.bezelStyle = .accessoryBarAction
        settingsButton.toolTip = "Sleepless 设置"
        settingsButton.setAccessibilityLabel("设置")
        let header = horizontalStack([mark, title, NSView(), settingsButton, quitControl], spacing: 7)

        safetyMessage = wrappedLabel("")
        safetyCancel = actionButton("取消", #selector(dismissSafetyPrompt))
        safetyResolve = actionButton("恢复休眠", #selector(resolveSafetyPrompt))
        let safetyActions = horizontalStack([NSView(), safetyCancel, safetyResolve])
        safetyCard = makeCard([safetyMessage, safetyActions], filling: [safetyMessage, safetyActions])
        safetyCard.active = true
        safetyCard.isHidden = true

        let statusHeader = makeWakeStatus(model: modePicker) { [weak self] in self?.endWakeSession() }
        statusHeader.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let selector = makeWakeModePicker(model: modePicker) { [weak self] mode in
            self?.requestModeChange(to: mode)
        }
        selector.heightAnchor.constraint(equalToConstant: 54).isActive = true

        confirmationMessage = wrappedLabel("", color: .labelColor)
        confirmationButton = actionButton("确认", #selector(confirmModeChange))
        let cancel = actionButton("取消", #selector(cancelModeChange))
        let confirmActions = horizontalStack([NSView(), cancel, confirmationButton])
        confirmationCard = makeCard([confirmationMessage, confirmActions], filling: [confirmationMessage, confirmActions])
        confirmationCard.active = true
        confirmationCard.caution = true
        confirmationCard.radius = 12
        confirmationCard.isHidden = true

        sessionStatus = wrappedLabel("")
        sessionStatus.maximumNumberOfLines = 0
        sessionStatus.isHidden = true
        conditionsButton = makeWakeDisclosureButton(model: conditionsModel, title: "结束条件", symbol: "clock") {
            [weak self] in self?.toggleEndConditions()
        }
        conditionsButton.heightAnchor.constraint(equalToConstant: 30).isActive = true
        endForm = WakeSettingsView()
        endForm.onSizeChange = { [weak self] in self?.updateDisclosureHeights() }
        endForm.onEdit = { [weak self] edit in try self?.commitWakeEdit(edit) }
        endForm.onError = { [weak self] error in self?.showInlineError(error) }
        conditionsDisclosure = PopoverDisclosure(endForm)
        let modeContent: [NSView] = [statusHeader, selector, confirmationCard, sessionStatus, conditionsButton, conditionsDisclosure]
        mainCard = makeCard(modeContent, filling: modeContent, spacing: 7)
        mainCard.radius = 24

        let plansButton = makeWakeDisclosureButton(model: plansModel, title: "每周计划", symbol: "calendar",
                                                    warning: "检查每周计划") { [weak self] in self?.togglePlans() }
        plansButton.heightAnchor.constraint(equalToConstant: 30).isActive = true
        countdownLabel = wrappedLabel("")
        skipPlanButton = actionButton("跳过计划", #selector(skipSchedule))
        let managePlanButton = makeManagePlansButton { [weak self] in self?.openSettings(page: .plans) }
        managePlanButton.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let plansCard = makeCard([countdownLabel, managePlanButton, skipPlanButton],
                             filling: [countdownLabel, managePlanButton])
        plansDisclosure = PopoverDisclosure(plansCard)
        let plansSection = NSStackView(views: [plansButton, plansDisclosure])
        plansSection.orientation = .vertical
        plansSection.alignment = .leading
        plansSection.spacing = 4
        NSLayoutConstraint.activate([plansButton, plansDisclosure].map {
            $0.widthAnchor.constraint(equalTo: plansSection.widthAnchor)
        })

        inlineError = wrappedLabel(inlineErrorMessage ?? "", color: .labelColor)
        inlineError.maximumNumberOfLines = 0
        inlineError.lineBreakMode = .byWordWrapping
        inlineError.isHidden = inlineErrorMessage == nil

        let content = NSStackView(views: [header, safetyCard, mainCard, plansSection, inlineError])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: popoverWidth),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: popoverInset),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -popoverInset),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: popoverInset),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -popoverInset),
            mark.widthAnchor.constraint(equalToConstant: 17),
            mark.heightAnchor.constraint(equalToConstant: 17),
            header.heightAnchor.constraint(equalToConstant: 30),
            quitControl.widthAnchor.constraint(equalToConstant: 30),
            quitControl.heightAnchor.constraint(equalToConstant: 30),
        ] + [header, safetyCard, mainCard, plansSection, inlineError].map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })

        let controller = NSViewController()
        controller.view = root
        return controller
    }

    private func actionButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        return button
    }

    private func wrappedLabel(_ text: String, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let label = makeLabel(text, font: .systemFont(ofSize: 12), color: color)
        label.usesSingleLineMode = false
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.preferredMaxLayoutWidth = popoverWidth - 2 * (popoverInset + cardInset)
        return label
    }

    private func resizePopover() {
        guard let view = popover.contentViewController?.view else { return }
        let size = view.fittingSize
        if size != popover.contentSize { popover.contentSize = size }
    }

    private func updateDisclosureHeights(animated: Bool = true) {
        guard let conditionsDisclosure, let plansDisclosure else { return }
        let drawers = [conditionsDisclosure, plansDisclosure]
        let targets = drawers.map { $0.measureTarget() }
        let starts = drawers.map(\.displayedHeight)
        if animated, disclosureAnimation != nil, disclosureTargets == targets { return }
        disclosureAnimation?.invalidate()
        disclosureAnimation = nil
        disclosureTargets = targets

        guard animated, popover.isShown, starts != targets,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finishDisclosureAnimation(drawers, at: targets)
            return
        }

        // Both clipped sections and the anchored popover follow the same progress.
        if popoverAnimationBeforeDisclosure == nil { popoverAnimationBeforeDisclosure = popover.animates }
        popover.animates = false
        let started = ProcessInfo.processInfo.systemUptime
        let duration = 0.23
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let progress = min(1, (ProcessInfo.processInfo.systemUptime - started) / duration)
                if progress >= 1 {
                    self.finishDisclosureAnimation(drawers, at: targets)
                } else {
                    let eased = progress * progress * (3 - 2 * progress)
                    for (index, view) in drawers.enumerated() {
                        view.setHeight(starts[index] + (targets[index] - starts[index]) * eased)
                    }
                    self.resizePopover()
                }
            }
        }
        disclosureAnimation = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func finishDisclosureAnimation(_ drawers: [PopoverDisclosure], at heights: [CGFloat]) {
        disclosureAnimation?.invalidate()
        disclosureAnimation = nil
        for (view, height) in zip(drawers, heights) { view.setHeight(height) }
        resizePopover()
        if let saved = popoverAnimationBeforeDisclosure {
            popover.animates = saved
            popoverAnimationBeforeDisclosure = nil
        }
    }

    private func showInlineError(_ error: Error?) {
        inlineErrorMessage = error?.localizedDescription
        guard let inlineError else { return }
        inlineError.stringValue = inlineErrorMessage ?? ""
        inlineError.isHidden = inlineErrorMessage == nil
        resizePopover()
    }

    private func horizontalStack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = spacing
        return row
    }

    private func makeCard(_ views: [NSView], filling fullWidthViews: [NSView], spacing: CGFloat = 7) -> CardView {
        let card = CardView()
        card.wantsLayer = true
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: cardInset),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -cardInset),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: cardInset),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -cardInset),
        ] + fullWidthViews.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        return card
    }

    private func makeLabel(_ s: String, font: NSFont, color: NSColor) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = font
        t.textColor = color
        t.isEditable = false
        t.isBordered = false
        t.drawsBackground = false
        return t
    }

    // MARK: - Menu-bar clicks and power actions
    @objc private func statusClicked(_ button: NSStatusBarButton) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) {
            showPowerMenu(from: button)
            return
        }
        guard powerActionTask == nil else { return }
        if popover.isShown { closePopover() } else { openPopover() }
    }

    private func makePowerMenu() -> NSMenu {
        let menu = NSMenu(title: "电源操作")
        menu.autoenablesItems = false
        for action in ImmediatePowerAction.allCases {
            let item = NSMenuItem(title: action.title, action: #selector(selectPowerAction(_:)), keyEquivalent: "")
            item.tag = action.rawValue
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    private func showPowerMenu(from button: NSStatusBarButton) {
        if popover.isShown { closePopover() }
        for item in powerMenu.items {
            guard item.action == #selector(selectPowerAction(_:)),
                  let action = ImmediatePowerAction(rawValue: item.tag) else { continue }
            item.isEnabled = powerActionTask == nil
            var details: [String] = action == .displaySleep ? ["Mac 可能继续运行"] : []
            if let shortcut = powerShortcuts.activeShortcut(for: action) {
                details.append(shortcut.description)
            }
            item.subtitle = details.isEmpty ? nil : details.joined(separator: "    ")
        }
        let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        powerMenu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: bottom), in: button)
    }

    private enum PowerActionTrigger {
        case menu
        case hotKey(CGKeyCode)
        case shortcut
    }

    @objc private func selectPowerAction(_ item: NSMenuItem) {
        guard let action = ImmediatePowerAction(rawValue: item.tag) else { return }
        _ = beginPowerAction(action, trigger: .menu)
    }

    func runPowerIntent(_ action: ImmediatePowerAction) async throws {
        guard statusItem != nil else { throw ScheduleError("请先打开 Sleepless，再运行此动作。") }
        guard let task = beginPowerAction(action, trigger: .shortcut) else {
            throw ScheduleError("正在执行电源操作，请稍后再试。")
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func beginPowerAction(_ action: ImmediatePowerAction, trigger: PowerActionTrigger) -> Task<Void, Error>? {
        guard powerActionTask == nil else { return nil }
        let task = Task {
            defer { powerActionTask = nil }
            switch trigger {
            case .menu:
                break
            case .hotKey(let key):
                guard try await PowerKeyRelease.wait(for: key), !powerShortcuts.isSaving else { return }
            case .shortcut:
                guard try await PowerKeyRelease.wait(for: nil) else {
                    throw ScheduleError("请松开键盘后重试。")
                }
            }
            try await performPowerAction(action)
        }
        powerActionTask = task
        return task
    }

    private func performPowerAction(_ action: ImmediatePowerAction) async throws {
        observedDisplaySleep = false
        var sentDisplayRequest = false
        showInlineError(nil)
        do {
            try Task.checkCancellation()
            if action == .displaySleep {
                try prepareForDisplaySleep()
            } else {
                try prepareForSystemSleep()
            }
            if action != .sleep {
                try await SystemPowerRequests.requestDisplaySleep()
                sentDisplayRequest = true
                try Task.checkCancellation()
            }
            if action == .displayThenSleep {
                // Give the display request a head start when the workspace notification arrives late.
                let clock = ContinuousClock()
                let limit = clock.now.advanced(by: .seconds(1))
                while !observedDisplaySleep, clock.now < limit {
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            if action != .displaySleep {
                try Task.checkCancellation()
                guard readSleepState() == .normal else { throw ScheduleError("系统仍禁止休眠") }
                try SystemPowerRequests.requestSystemSleep()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            NSLog("Sleepless: power action %@ failed: %@", action.title, error.localizedDescription)
            showInlineError(ScheduleError("\(action.title)失败。\(error.localizedDescription)"))
            if !sentDisplayRequest, !observedDisplaySleep, !popover.isShown { openPopover() }
            throw error
        }
    }

    private func prepareForDisplaySleep() throws {
        applyUI(readSleepState())
        let now = Date()
        checkTemporary(now: now)
        guard activeMode == .display, let conditions = temporary.conditions else { return }
        try temporary.apply(conditions, mode: .idle, now: now)
        temporaryError = nil
        applyUI(.normal)
    }

    private func prepareForSystemSleep() throws {
        engine.suppressResume()
        try stopTemporary()
        if readSleepState() != .normal { try stopClamshell() }
        cancelKeepAwakeTimer()
        applyUI(.normal)
    }

    @objc private func displaysSlept() { observedDisplaySleep = true }

    @objc private func systemWillSleep() {
        powerShortcuts.resetPresses()
        powerActionTask?.cancel()
    }

    private func openPopover() {
        guard let button = statusItem.button else { return }
        refresh()                              // sync switch/caption to TRUE state before showing
        preparePopoverContent()
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        modePicker.isPopoverVisible = popover.isShown
        popover.contentViewController?.view.window?.makeKey()
        scheduleTick()
        updateCountdownLabel()
        // Close when the user clicks anywhere outside the app (status bar, another app, desktop).
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closePopover()
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        finishPopoverDismissal()
    }

    func popoverDidClose(_ notification: Notification) {
        finishPopoverDismissal()
    }

    private func finishPopoverDismissal() {
        if modePicker.isPopoverVisible { modePicker.isPopoverVisible = false }
        updateDisclosureHeights(animated: false)
        if pendingModeChange != nil { cancelModeChange() }
        if safetyPrompt == .exitSession || safetyPrompt == .exit { dismissSafetyPrompt() }
        if let monitor = clickMonitor { NSEvent.removeMonitor(monitor); clickMonitor = nil }
    }

    private var activeMode: WakeMode? { isOn ? .clamshell : temporary.mode }

    private func requestModeChange(to mode: WakeMode?) {
        guard powerActionTask == nil else { return }
        refresh()
        let request = WakeModeChange(from: activeMode, to: mode)
        guard request != pendingModeChange else { return }
        showInlineError(nil)
        if request.from == request.to {
            cancelModeChange()
        } else if request.needsConfirmation {
            pendingModeChange = request
            playModeSound(.clamshell)
            updateWakeControls()
        } else {
            pendingModeChange = nil
            runModeChange(request)
        }
    }

    @objc private func cancelModeChange() {
        pendingModeChange = nil
        showInlineError(nil)
        updateWakeControls()
    }

    @objc private func confirmModeChange() {
        guard let request = pendingModeChange else { return }
        refresh()
        guard request == pendingModeChange, request.from == activeMode else { return }
        runModeChange(request)
    }

    private func runModeChange(_ request: WakeModeChange) {
        do {
            let prior = liveWakeConditions
            // An unrestricted clamshell session can still start a temporary session with saved limits.
            let switchingToTemporary = request.to == .display || request.to == .idle
            let useSaved = prior == nil || (switchingToTemporary && prior?.deadline == nil && prior?.batteryLimit == nil)
            let conditions = try request.to == nil ? nil : (useSaved ? wakePreferences.conditions(now: Date()) : prior)
            let timer = useSaved ? wakePreferences.timer : preferredTimer(for: prior?.deadline)
            switch (request.to, conditions) {
            case (.clamshell, let conditions?):
                try validateClamshellConditions(conditions)
                try requestOn(manual: true, replacingTemporary: request.from != nil)
                do { try stopTemporary() }
                catch {
                    try? stopClamshell()
                    throw error
                }
                setClamshellConditions(conditions)
                activeTimerChoice = (timer, conditions.deadline)
            case (let mode?, let conditions?):
                if request.from == .clamshell {
                    try temporary.start(conditions, mode: mode)
                    do { try stopClamshell() }
                    catch {
                        try? stopTemporary()
                        throw error
                    }
                } else if temporary.mode != nil {
                    try temporary.apply(conditions, mode: mode)
                } else {
                    try startTemporary(conditions, mode: mode)
                }
                temporaryError = nil
                activeTimerChoice = (timer, conditions.deadline)
                applyUI(sleepState)
                playModeSound(mode)
            default:
                if request.from == .clamshell { try stopClamshell() }
                try stopTemporary()
            }
            cancelModeChange()
        } catch {
            if activeMode == nil {
                if wakePreferences.timer == .off, wakePreferences.batteryLimit == nil {
                    conditionsDisclosure.expanded = true
                } else if case .until(let deadline) = wakePreferences.timer, deadline <= Date() {
                    conditionsDisclosure.expanded = true
                }
            }
            updateWakeControls()
            showInlineError(error)
        }
    }

    private func playModeSound(_ mode: WakeMode) {
        modeSound?.stop()
        modeSound = NSSound(contentsOfFile: "/System/Library/Sounds/\(mode.systemSound).aiff", byReference: true)
        modeSound?.volume = mode.soundVolume
        modeSound?.play()
    }

    private func toggleEndConditions() {
        conditionsDisclosure.expanded.toggle()
        if !conditionsDisclosure.expanded { endForm.moveFocusBeforeHiding(to: conditionsButton) }
        updateWakeControls()
    }

    private var liveWakeConditions: WakeEndConditions? {
        isOn ? WakeEndConditions(deadline: engine.deadline, batteryLimit: clamshellBatteryLimit) : temporary.conditions
    }

    private func preferredTimer(for deadline: Date?) -> WakeTimerChoice {
        if let choice = activeTimerChoice, choice.deadline == deadline { return choice.choice }
        return deadline.map(WakeTimerChoice.until) ?? .off
    }

    private func commitWakeEdit(_ edit: WakeConditionEdit) throws {
        let now = Date()
        var saved = wakePreferences
        edit.apply(to: &saved)
        if case .timer(let timer) = edit { _ = try timer.deadline(from: now) }

        if let mode = activeMode, let current = liveWakeConditions {
            let conditions = try edit.merged(with: current, now: now)
            try conditions.validate(now: now, requireEndCondition: mode != .clamshell)
            let timer = if case .timer(let selected) = edit { selected } else { preferredTimer(for: current.deadline) }
            if conditions != current {
                if mode == .clamshell {
                    setClamshellConditions(conditions)
                    checkClamshellBatteryLimit(now: now)
                } else if let reason = conditions.endReason(now: now, power: conditions.batteryLimit == nil ? nil : BatteryPower.read()) {
                    try stopTemporary()
                    notify("保持运行已结束：\(reason)。")
                } else {
                    try temporary.apply(conditions, mode: mode)
                    temporaryError = nil
                }
            }
            if activeMode != nil { activeTimerChoice = (timer, conditions.deadline) }
        }

        wakePreferences = saved
        UserDefaults.standard.set(try JSONEncoder().encode(saved), forKey: wakePreferencesKey)
        showInlineError(nil)
        updateWakeControls()
    }

    @objc private func endWakeSession() { requestModeChange(to: nil) }

    private func validateClamshellConditions(_ conditions: WakeEndConditions) throws {
        let now = Date()
        try conditions.validate(now: now, requireEndCondition: false)
        if let reason = conditions.endReason(now: now, power: conditions.batteryLimit == nil ? nil : BatteryPower.read()) {
            throw ScheduleError(reason)
        }
    }

    private func setClamshellConditions(_ conditions: WakeEndConditions) {
        engine.deadline = conditions.deadline
        setClamshellBatteryLimit(conditions.batteryLimit)
        persistDeadline()
        updateCountdownLabel()
    }

    private func setClamshellBatteryLimit(_ percent: Int?) {
        guard clamshellBatteryLimit != percent else { return }
        clamshellBatteryLimit = percent
        if let percent { UserDefaults.standard.set(percent, forKey: clamshellLimitKey) }
        else { UserDefaults.standard.removeObject(forKey: clamshellLimitKey) }
    }

    private func stopClamshell() throws {
        engine.suppressResume()
        let result = restoreNormalSleep()
        let state = readSleepState()
        if state == .normal { cancelKeepAwakeTimer() }
        applyUI(state)
        guard result == .ok, state == .normal else { throw ScheduleError("无法恢复正常休眠，请检查受限授权后重试") }
    }

    // Direct fallback for restoring normal sleep after the persistent grant was removed.
    // The authenticated path has one fixed OFF command and takes no external input.
    private func restoreSleepViaAuth() -> ToggleResult {
        let command = "/usr/bin/pmset -a disablesleep 0"
        let osa = "do shell script \"\(command)\" with administrator privileges"
        let output: PowerCommand.Output
        do { output = try PowerCommand.run("/usr/bin/osascript", ["-e", osa], timeout: 60) }
        catch { return .failed("授权未完成：\(error.localizedDescription)") }
        if output.status == 0 { return .ok }
        let message = output.stderr.isEmpty ? output.stdout : output.stderr
        if message.contains("-128") || message.localizedCaseInsensitiveContains("cancel") {
            return .failed("authorization cancelled")
        }
        return .failed(message.isEmpty ? "osascript exit \(output.status)" : message)
    }

    // A brief, subtle pulse on the menu-bar glyph whenever the state (and thus the cup
    // shape) changes, so the change is noticeable. Opacity-only: no layer geometry is
    // mutated, so it can't shift the status item on any macOS version.
    private func pulseStatusItem() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let b = statusItem.button else { return }
        b.wantsLayer = true
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.3
        pulse.toValue = 1.0
        pulse.duration = 0.34
        pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
        b.layer?.add(pulse, forKey: "statePulse")
    }

    @objc private func poll() { refresh() }

    // MARK: - One-shot settings (weekly plans are independent)
    private func cancelKeepAwakeTimer() {
        engine.deadline = nil
        persistDeadline()
    }

    private func updateCountdownLabel() {
        guard let countdownLabel else { return }
        let text: String
        let help: String
        let hasWeeklyRules = !engine.config.rules.isEmpty
        let canSkip = (hasWeeklyRules && engine.config.enabled) || engine.deadline != nil
        let changedActions = skipPlanButton.isHidden == canSkip
        if changedActions { skipPlanButton.isHidden = !canSkip }
        if let configError {
            text = "每周计划配置有误\n\(configError)"
            help = "仍使用上次有效计划。\n\(configError)"
        } else if engine.deadline == nil, !engine.pendingOff, !hasWeeklyRules {
            text = "暂无每周计划"
            help = text
        } else if engine.deadline == nil, !engine.pendingOff, !engine.config.enabled {
            text = "每周计划已停用"
            help = text
        } else {
            text = engine.summary()
            help = text
        }
        if countdownLabel.stringValue != text || countdownLabel.toolTip != help {
            countdownLabel.stringValue = text
            countdownLabel.toolTip = help
            countdownLabel.setAccessibilityHelp(configError)
            countdownLabel.textColor = configError == nil ? .secondaryLabelColor : .labelColor
            if plansDisclosure?.expanded == true { updateDisclosureHeights() }
        } else if changedActions, plansDisclosure?.expanded == true {
            updateDisclosureHeights()
        }
        let hasError = configError != nil
        if plansModel.hasError != hasError { plansModel.hasError = hasError }
    }

    // MARK: - Launch at login (Feature 2) — OFF by default; never re-enables sleep prevention
    private func setLoginEnabled(_ enabled: Bool) {
        settings.generalError = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Sleepless: login item update failed: %@", error.localizedDescription)
            settings.generalError = "无法更新“登录时启动”。\(error.localizedDescription)"
        }
        settings.loginEnabled = loginItemEnabled()
    }

    private func loginItemEnabled() -> Bool { SMAppService.mainApp.status == .enabled }

    // MARK: - Core state sync
    @objc private func refresh() {
        applyUI(readSleepState())
        if isOn { enforceSafetyNets() }
    }

    private func applyUI(_ state: SleepDisabledState) {
        sleepState = state
        let on = isOn
        let temporaryMode = temporary.mode
        // ARMED = kept awake while actively discharging on battery, so the
        // auto-off safety net is live. Distinct menu-bar glyph (cup + dot).
        var armed = false
        if on, let (onBattery, discharging, _) = batteryStatus() {
            armed = onBattery && discharging
        }
        if let button = statusItem.button {
            let newImage: NSImage
            if on { newImage = armed ? armedGlyph : onGlyph }
            else if temporaryMode == .display { newImage = displayGlyph }
            else { newImage = temporaryMode == .idle ? temporaryGlyph : offGlyph }
            if button.image !== newImage {   // state (cup shape) changed -> swap + pulse
                button.image = newImage
                pulseStatusItem()
            }
            let label = state == .unknown ? "系统休眠状态未知"
                : (on ? (armed ? "合盖保持运行，正在使用电池" : "合盖保持运行")
                      : (temporaryMode?.title ?? "Sleepless 已关闭"))
            button.setAccessibilityLabel(label)
            button.toolTip = label
        }
        if !on {
            setClamshellBatteryLimit(nil)
            if safetyPrompt == .restore { dismissSafetyPrompt() }
        }
        updateCountdownLabel()
        updateWakeControls()
    }

    private func setBatteryFloor(_ value: Int) {
        let value = min(max(value, floorMin), floorMax)
        guard value != batteryFloorPercent else { return }
        batteryFloorPercent = value
        UserDefaults.standard.set(value, forKey: floorKey)
        settings.batteryFloor = Double(value)
    }

    private var temporaryDescription: String? {
        guard let conditions = temporary.conditions else { return nil }
        return endLimitDescriptions(conditions).joined(separator: " 或 ")
    }

    private func updateWakeControls() {
        let actual = liveWakeConditions
        if actual == nil { activeTimerChoice = nil }
        guard let endForm else { return }
        let desired = actual.map {
            WakePreferences(timer: preferredTimer(for: $0.deadline), batteryLimit: $0.batteryLimit)
        } ?? wakePreferences
        if renderedPreferences != desired {
            endForm.show(desired)
            renderedPreferences = desired
        }
        lastRenderedConditions = actual

        let mode = activeMode
        if let request = pendingModeChange, request.from != mode { pendingModeChange = nil }
        if modePicker.active != mode { modePicker.active = mode }
        if modePicker.pending != pendingModeChange { modePicker.pending = pendingModeChange }
        let pending = pendingModeChange != nil
        confirmationCard.isHidden = !pending
        if let request = pendingModeChange {
            if request.to == .clamshell {
                confirmationMessage.stringValue = "合盖后 Mac 仍会运行。放进包前，请先结束保持运行。"
                confirmationButton.title = "开启合盖档"
            } else if let to = request.to {
                confirmationMessage.stringValue = "切换到「\(to.label)」后，合盖将遵循 macOS 的休眠策略。"
                confirmationButton.title = "切换到\(to.label)"
            } else {
                confirmationMessage.stringValue = "结束后，合盖和闲置都将遵循 macOS 的休眠策略。"
                confirmationButton.title = "结束合盖档"
            }
        }
        if conditionsModel.expanded != conditionsDisclosure.expanded {
            conditionsModel.expanded = conditionsDisclosure.expanded
        }
        mainCard.active = mode != nil
        updateSessionStatus(mode: mode, conditions: actual)
        if safetyPrompt == .exitSession {
            let message = quitConfirmationMessage
            if safetyMessage.stringValue != message { safetyMessage.stringValue = message }
        }
        updateDisclosureHeights()
        resizePopover()
    }

    private func updateSessionStatus(mode: WakeMode?, conditions: WakeEndConditions?) {
        var text = mode?.title ?? ""
        var emphasis: [String] = []
        if let mode {
            emphasis.append(mode.title)
            let deadline = conditions?.deadline
            if let deadline {
                let time = deadline.formatted(.dateTime.month().day().hour().minute())
                text += "，至 \(time)"
                emphasis.append(time)
            }
            if let battery = conditions?.batteryLimit {
                let cutoff = "\(battery)%"
                text += deadline == nil
                    ? "\n电池供电时，电量降至 \(cutoff) 即结束"
                    : "\n电池供电时，电量先降至 \(cutoff) 则结束"
                emphasis.append(cutoff)
            }
        }
        if sleepState == .unknown {
            text = "无法确认系统休眠状态"
            emphasis.removeAll()
        }
        if let error = temporaryError {
            text = text.isEmpty ? error : "\(text)\n\(error)"
        }
        if sessionStatus.stringValue != text {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            let status = NSMutableAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ])
            for keyword in emphasis {
                let range = (text as NSString).range(of: keyword)
                status.addAttributes([
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.labelColor,
                ], range: range)
            }
            sessionStatus.attributedStringValue = status
            sessionStatus.toolTip = text.isEmpty ? nil : text
        }
        sessionStatus.isHidden = text.isEmpty
    }

    private func endLimitDescriptions(_ conditions: WakeEndConditions) -> [String] {
        var limits: [String] = []
        if let deadline = conditions.deadline {
            limits.append("至 \(deadline.formatted(.dateTime.month().day().hour().minute()))")
        }
        if let limit = conditions.batteryLimit { limits.append("电量降至 \(limit)%") }
        return limits
    }

    private func startTemporary(_ conditions: WakeEndConditions, mode: WakeMode = .idle) throws {
        guard powerActionTask == nil else { throw ScheduleError("正在执行电源操作，请稍后再试") }
        guard readSleepState() == .normal else { throw ScheduleError("系统仍禁止休眠，请先关闭合盖保持运行") }
        try temporary.start(conditions, mode: mode)
        if !engine.active(now: Date()).isEmpty { engine.suppressResume() }
        temporaryError = nil
        applyUI(.normal)
    }

    private func stopTemporary() throws {
        guard temporary.conditions != nil else { return }
        try temporary.stop()
        temporaryError = nil
        applyUI(sleepState)
    }

    private func checkTemporary(now: Date) {
        do {
            if let reason = try temporary.expireIfNeeded(now: now) {
                temporaryError = nil
                applyUI(sleepState)
                notify("临时保持运行已结束：\(reason)。")
            }
        } catch {
            if temporaryError == nil {
                temporaryError = "结束临时保持运行失败，正在重试。"
                NSLog("Sleepless: temporary assertion release failed: %@", error.localizedDescription)
                updateWakeControls()
            }
        }
    }

    // The command result does not replace an independent state read. A timeout or
    // unreadable result is not an authorization refusal and must not prompt or retry ON.
    private enum ToggleResult: Equatable { case ok, needsAuthorization, unconfirmed, failed(String) }

    @discardableResult
    private func setDisableSleep(_ on: Bool) -> ToggleResult {
        // sudo -n: never prompt (GUI app has no TTY). The exact argument vector matches the
        // NOPASSWD sudoers grant, so this runs without a password.
        do {
            let output = try PowerCommand.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"])
            if output.status == 0 { return .ok }
            NSLog("Sleepless: sudo -n pmset failed (exit %d), stdout=%@ stderr=%@", output.status, output.stdout, output.stderr)
            return .needsAuthorization
        } catch is PowerCommand.Failure {
            return .unconfirmed
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func restoreNormalSleep() -> ToggleResult {
        let result = setDisableSleep(false)
        return result == .needsAuthorization ? restoreSleepViaAuth() : result
    }

    // MARK: - Battery + Low-Power-Mode safety nets (silent; no extra UI) — Feature 3
    private func enforceSafetyNets() {
        guard let (onBattery, discharging, percent) = batteryStatus() else {
            turnOffForSafety("无法读取电池状态，已为安全起见关闭合盖保持运行。")
            return
        }
        guard onBattery, discharging else { return }
        // Hard battery floor ALWAYS wins, even over a deliberate turn-on: never drain to empty.
        if percent <= batteryFloorPercent {
            turnOffForSafety("电量较低（\(percent)%），已关闭合盖保持运行。")
            return
        }
        // Low Power Mode auto-off, UNLESS the user deliberately chose to keep awake this session.
        if ProcessInfo.processInfo.isLowPowerModeEnabled && !userForcedOn {
            turnOffForSafety("低电量模式已开启，Sleepless 已关闭合盖保持运行。")
        }
    }

    private func turnOffForSafety(_ successMessage: String) {
        let result = setDisableSleep(false)
        userForcedOn = false
        engine.suppressResume()
        applyUI(readSleepState())
        if result == .ok, !isOn {
            notify(successMessage)
        } else {
            engine.pendingOff = true
            notify("安全关闭失败，请手动关闭 Sleepless。")
        }
    }

    // MARK: - Readers (no root needed)
    private func readSleepState() -> SleepDisabledState {
        do {
            return try SleepDisabledState.read(PowerCommand.run("/usr/bin/pmset", ["-g"]),
                                               registryFlag: SleepDisabledState.registryFlag())
        } catch {
            NSLog("Sleepless: pmset status read failed: %@", error.localizedDescription)
            return .unknown
        }
    }

    private func batteryStatus() -> (onBattery: Bool, discharging: Bool, percent: Int)? {
        guard let output = try? PowerCommand.run("/usr/bin/pmset", ["-g", "batt"]),
              output.status == 0, output.stderr.isEmpty else { return nil }
        let out = output.stdout
        guard out.contains("Battery Power") || out.contains("AC Power") else { return nil }
        let onBattery = out.contains("Battery Power")
        let discharging = out.range(of: "discharging", options: .caseInsensitive) != nil
        var percent: Int?
        for tok in out.split(whereSeparator: { " \t\n;".contains($0) }) {
            if tok.hasSuffix("%"), let v = Int(tok.dropLast()) { percent = v; break }
        }
        guard let percent else { return nil }
        return (onBattery, discharging, percent)
    }

    // MARK: - Notification (mirrors Nexus' osascript approach)
    private func notify(_ message: String) {
        let script = "display notification \"\(message)\" with title \"Sleepless\" sound name \"Tink\""
        _ = try? PowerCommand.run("/usr/bin/osascript", ["-e", script])
    }

    // A failed restoration keeps the app running until the user decides in the menu bar.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if exitConfirmed || readSleepState() == .normal { return .terminateNow }
        let result = restoreNormalSleep()
        applyUI(readSleepState())
        if result == .ok, !isOn { return .terminateNow }
        showSafetyPrompt(.exit)
        if !popover.isShown { openPopover() }
        return .terminateCancel
    }

    private var quitConfirmationMessage: String {
        if let mode = activeMode {
            return "退出会结束「\(mode.title)」。Mac 将按系统设置休眠。"
        }
        return "保持运行已结束。仍要退出 Sleepless 吗？"
    }

    private func showSafetyPrompt(_ prompt: SafetyPrompt) {
        preparePopoverContent()
        safetyPrompt = prompt
        modePicker.isConfirmingQuit = prompt != .restore
        switch prompt {
        case .restore:
            safetyMessage.stringValue = "系统仍禁止休眠，合盖后 Mac 可能继续运行。"
            safetyCancel.title = "继续运行"
            safetyResolve.title = "恢复休眠"
        case .exitSession:
            safetyMessage.stringValue = quitConfirmationMessage
            safetyCancel.title = "取消退出"
            safetyResolve.title = "确认退出"
        case .exit:
            safetyMessage.stringValue = "无法恢复正常休眠。退出后 Mac 可能仍禁止休眠。"
            safetyCancel.title = "取消退出"
            safetyResolve.title = "仍然退出"
        }
        safetyCard.isHidden = false
        resizePopover()
        if prompt == .exitSession { safetyCancel.window?.makeFirstResponder(safetyCancel) }
    }

    @objc private func dismissSafetyPrompt() {
        safetyPrompt = nil
        modePicker.isConfirmingQuit = false
        safetyCard.isHidden = true
        resizePopover()
    }

    @objc private func resolveSafetyPrompt() {
        switch safetyPrompt {
        case .restore:
            do {
                try stopClamshell()
                showInlineError(nil)
                dismissSafetyPrompt()
            } catch { showInlineError(error) }
        case .exit:
            exitConfirmed = true
            NSApp.terminate(nil)
        case .exitSession:
            dismissSafetyPrompt()
            NSApp.terminate(nil)
        case nil: break
        }
    }

    private func quit() {
        refresh()
        if let mode = activeMode {
            cancelModeChange()
            if mode == .clamshell { playModeSound(.clamshell) }
            showSafetyPrompt(.exitSession)
        } else {
            NSApp.terminate(nil)
        }
    }
}

// MARK: - Scheduling and local CLI integration
extension AppDelegate {
    private func initializeSchedules() {
        do {
            try SchedulePaths.prepare()
            try JSONEncoder().encode(cliSession).write(to: SchedulePaths.session, options: .atomic)
            if let data = try? Data(contentsOf: SchedulePaths.deadline),
               let date = try? JSONDecoder().decode(Date?.self, from: data) {
                engine.deadline = date
                lastSavedDeadline = date
            }
            reloadSchedule()
        } catch { configError = error.localizedDescription }
    }

    private func reloadSchedule() {
        do {
            let data = try Data(contentsOf: SchedulePaths.config)
            guard data != lastConfigData else { configError = nil; return }
            let config = try ScheduleConfig.decode(data)
            engine.replaceConfig(config, now: Date())
            lastConfigData = data
            configError = nil
        } catch { configError = error.localizedDescription }
    }

    private func persistDeadline() {
        guard engine.deadline != lastSavedDeadline else { return }
        do {
            try JSONEncoder().encode(engine.deadline).write(to: SchedulePaths.deadline, options: .atomic)
            lastSavedDeadline = engine.deadline
        } catch {
            configError = "无法保存本次截止时间"
            NSLog("Sleepless: deadline persistence failed: %@", error.localizedDescription)
        }
    }

    @objc private func scheduleWake() {
        // Wake may coincide with the end of a commute. Do not re-enable into a closed bag.
        engine.didWake()
        scheduleTick()
    }

    @objc private func scheduleTick() {
        reloadSchedule()
        let now = Date()
        let decision = engine.evaluate(now: now, temporaryWakeActive: temporary.conditions != nil)
        checkTemporary(now: now)
        checkClamshellBatteryLimit(now: now)
        if decision.mustOff, now >= nextOffAttempt {
            let actualOn = readSleepState() != .normal
            let result: ToggleResult = actualOn ? setDisableSleep(false) : .ok
            let state = readSleepState()
            applyUI(state)
            if result == .ok, state == .normal {
                engine.acknowledgeOff()
                offFailureNotified = false
                nextOffAttempt = now.addingTimeInterval(5)
                if actualOn { notify("\(decision.reason)，已关闭合盖保持运行。") }
            } else {
                engine.pendingOff = true
                engine.suppressResume()
                if !offFailureNotified {
                    offFailureNotified = true
                    notify("计划关闭失败，将继续重试；请检查受限授权。")
                }
                nextOffAttempt = now.addingTimeInterval(30)
            }
        } else if decision.resume, powerActionTask == nil {
            do {
                try requestOn()
                notify("通勤时段结束，已开启合盖保持运行。")
            } catch {
                notify("通勤已结束，未自动开启：\(error.localizedDescription)")
            }
        }
        persistDeadline()
        processCLIRequests()
        updateCountdownLabel()
        if isOn, lastRenderedConditions?.deadline != engine.deadline { updateWakeControls() }
    }

    private func checkClamshellBatteryLimit(now: Date) {
        guard isOn, !engine.pendingOff, let limit = clamshellBatteryLimit else { return }
        let condition = WakeEndConditions(deadline: nil, batteryLimit: limit)
        if let reason = condition.endReason(now: now, power: BatteryPower.read()) {
            turnOffForSafety("合盖保持运行已结束：\(reason)。")
        }
    }

    // Shared by CLI and automatic interval ends. No interactive privilege escalation.
    private func requestOn(manual: Bool = false, replacingTemporary: Bool = false) throws {
        guard powerActionTask == nil else { throw ScheduleError("正在执行电源操作，请稍后再试") }
        guard replacingTemporary || temporary.conditions == nil else { throw ScheduleError("请先结束临时保持运行") }
        guard manual || configError == nil else { throw ScheduleError("请先修复配置错误") }
        guard engine.active(now: Date()).isEmpty else { throw ScheduleError("仍处于通勤关闭时段") }
        guard !engine.pendingOff, !(engine.deadline.map { $0 <= Date() } ?? false) else {
            throw ScheduleError("到期关闭尚未完成")
        }
        guard let battery = batteryStatus(),
              battery.percent > batteryFloorPercent || (manual && (!battery.onBattery || !battery.discharging)) else {
            throw ScheduleError("电量过低或无法读取电池状态")
        }
        guard manual || !ProcessInfo.processInfo.isLowPowerModeEnabled else { throw ScheduleError("低电量模式已开启") }
        let result = setDisableSleep(true)
        if result == .unconfirmed {
            retryUnconfirmedEnableRecovery()
            applyUI(readSleepState())
            throw ScheduleError("开启结果未确认，已安排恢复正常休眠")
        }
        guard result == .ok else { throw ScheduleError("开启失败，请检查 pmset 受限授权") }
        userForcedOn = manual
        refresh()
        if sleepState == .unknown {
            retryUnconfirmedEnableRecovery()
            throw ScheduleError("开启结果未确认，已安排恢复正常休眠")
        }
        guard sleepState == .disabled else { throw ScheduleError("系统未保持开启，可能触发了电池保护") }
    }

    private func retryUnconfirmedEnableRecovery() {
        userForcedOn = false
        engine.suppressResume()
        engine.pendingOff = true
        nextOffAttempt = .distantPast
    }

    private func setDeadline(_ date: Date) throws {
        guard date > Date() else { throw ScheduleError("该时间已过去，请明确选择未来日期") }
        try requestOn()
        engine.deadline = date
        updateWakeControls()
        persistDeadline()
        updateCountdownLabel()
    }

    private func processCLIRequests() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: SchedulePaths.inbox, includingPropertiesForKeys: nil) else { return }
        for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(20) {
            let id = file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id) != nil else { continue }
            var reply: CLIReply
            do {
                let data = try Data(contentsOf: file)
                guard data.count <= 400_000 else { throw ScheduleError("请求过大") }
                let request = try JSONDecoder().decode(CLIRequest.self, from: data)
                guard request.id == id, request.session == cliSession.id, request.expires > Date(),
                      request.expires.timeIntervalSinceNow <= 10 else { throw ScheduleError("请求过期或不属于本次会话") }
                reply = CLIReply(ok: true, message: try handleCLI(request))
            } catch { reply = CLIReply(ok: false, message: error.localizedDescription) }
            let response = SchedulePaths.inbox.appendingPathComponent(id + ".reply")
            try? JSONEncoder().encode(reply).write(to: response, options: .atomic)
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func handleCLI(_ request: CLIRequest) throws -> String {
        switch request.command {
        case "lid-status": return lidWarning?.status ?? "合盖监测不可用"
        case "test-warning":
            guard lidWarning?.play() == true else { throw ScheduleError("声音播放请求失败") }
            return "已请求播放合盖警告音（试听，不代表检测到危险）。"
        case "status":
            refresh()
            return "SleepDisabled=\(sleepState.reportValue)\n临时保持运行：\(temporaryDescription ?? "关闭")\n档位：\(activeMode?.title ?? "关闭")\n\(engine.summary())\n每周计划：\(engine.config.enabled ? "启用" : "停用")，\(engine.config.rules.count) 条\n配置：\(SchedulePaths.config.path)" + (configError.map { "\n配置错误：\($0)" } ?? "")
        case "temporary":
            guard let conditions = request.temporary else { throw ScheduleError("缺少临时会话条件") }
            try startTemporary(conditions)
            return temporaryDescription ?? "临时保持运行已开启"
        case "stop-temporary":
            try stopTemporary()
            return "临时保持运行已关闭"
        case "schedule-list": return String(data: try engine.config.encoded(), encoding: .utf8)!
        case "schedule-import":
            guard let config = request.config else { throw ScheduleError("缺少配置") }
            let data = try request.value.map { Data($0.utf8) } ?? config.encoded()
            guard try ScheduleConfig.decode(data) == config else { throw ScheduleError("配置内容不一致") }
            try data.write(to: SchedulePaths.config, options: .atomic)
            reloadSchedule()
            return "已保存并载入 \(config.rules.count) 条规则；\(engine.summary())"
        case "on": try requestOn()
        case "off":
            try stopTemporary()
            engine.suppressResume()
            cancelKeepAwakeTimer()
            if readSleepState() == .normal {
                engine.acknowledgeOff()
                applyUI(.normal)
                return "SleepDisabled=0；保持运行已关闭"
            }
            engine.pendingOff = true
            let result = setDisableSleep(false)
            let state = readSleepState()
            applyUI(state)
            guard result == .ok, state == .normal else {
                nextOffAttempt = .distantPast
                throw ScheduleError("关闭失败，已保留重试任务")
            }
            engine.acknowledgeOff()
        case "for":
            guard let value = request.value, let minutes = Int(value), (1...1440).contains(minutes) else { throw ScheduleError("分钟数必须为 1–1440") }
            try setDeadline(Date().addingTimeInterval(TimeInterval(minutes * 60)))
        case "until":
            guard let value = request.value else { throw ScheduleError("缺少日期时间") }
            try setDeadline(SleeplessCLI.localDate(value))
        case "cancel": cancelKeepAwakeTimer(); updateWakeControls()
        case "skip-next":
            let result = try engine.skipNext(now: Date())
            persistDeadline()
            return result
        default: throw ScheduleError("不支持的命令")
        }
        refresh()
        return "SleepDisabled=\(sleepState.reportValue)；\(engine.summary())"
    }

    @objc private func togglePlans() {
        plansDisclosure.expanded.toggle()
        plansModel.expanded = plansDisclosure.expanded
        updateCountdownLabel()
        updateDisclosureHeights()
    }

    private func testLidWarning() {
        settings.generalError = lidWarning?.play() == true ? nil : "无法播放合盖警告音。"
    }

    @objc private func skipSchedule() {
        do {
            _ = try engine.skipNext(now: Date())
            persistDeadline()
            updateCountdownLabel()
            updateWakeControls()
            showInlineError(nil)
        } catch { showInlineError(error) }
    }

    @objc private func openSettingsFromMenu() { openSettings(page: nil) }

    private func openSettings(page: SettingsPage?) {
        if popover.isShown { closePopover() }
        if let page { settings.page = page }
        if settings.page == .plans { showWeeklyPlan() }
        settings.loginEnabled = loginItemEnabled()
        settings.batteryFloor = Double(batteryFloorPercent)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow.showWindow(nil)
        settingsWindow.window?.makeKeyAndOrderFront(nil)
    }

    private func makeSettingsWindow() -> NSWindowController {
        let view = SleeplessSettings(
            model: settings,
            shortcuts: powerShortcuts,
            plans: weeklyEditor,
            loadPlan: { [weak self] in self?.loadWeeklyPlan() },
            showPlan: { [weak self] in self?.showWeeklyPlan() },
            savePlan: { [weak self] data in try self?.saveWeeklyPlan(data) },
            setLogin: { [weak self] enabled in self?.setLoginEnabled(enabled) },
            setFloor: { [weak self] value in self?.setBatteryFloor(value) },
            testReminder: { [weak self] in self?.testLidWarning() }
        )
        return makeSleeplessSettingsWindow(view)
    }

    private func showWeeklyPlan() {
        if editorOriginal == nil || (weeklyEditor.draft == nil && (try? weeklyEditor.dataToSave()) == editorOriginal) {
            loadWeeklyPlan()
        }
    }

    private func loadWeeklyPlan() {
        do {
            let data = try Data(contentsOf: SchedulePaths.config)
            try weeklyEditor.load(data)
            editorOriginal = data
            settings.planLoadError = nil
        } catch {
            editorOriginal = nil
            settings.planLoadError = error.localizedDescription
        }
    }

    private func saveWeeklyPlan(_ data: Data) throws {
        _ = try ScheduleConfig.decode(data)
        guard let editorOriginal, try Data(contentsOf: SchedulePaths.config) == editorOriginal else {
            throw ScheduleError("每周计划已在其他地方修改。点按“取消”可重新读取。")
        }
        if data != editorOriginal {
            try data.write(to: SchedulePaths.config, options: .atomic)
        }
        reloadSchedule()
        updateCountdownLabel()
        loadWeeklyPlan()
    }

    func applicationWillTerminate(_ notification: Notification) {
        powerShortcuts.stop()
        powerActionTask?.cancel()
        try? temporary.stop()
        lidWarning?.stop()
        cancelKeepAwakeTimer()
        // Remove only this process's own session marker.
        if let data = try? Data(contentsOf: SchedulePaths.session),
           let session = try? JSONDecoder().decode(CLISession.self, from: data), session.id == cliSession.id {
            try? FileManager.default.removeItem(at: SchedulePaths.session)
        }
    }
}

@MainActor
private final class ReleaseCommitSlider: NSSlider {
    private(set) var trackingMouse = false
    var onTrackingFinished: ((Int?) -> Void)?

    override func mouseDown(with event: NSEvent) {
        trackingMouse = true
        super.mouseDown(with: event)
        trackingMouse = false
        let value = window?.isVisible == true ? Int(doubleValue.rounded()) : nil
        onTrackingFinished?(value)
    }
}

@MainActor
private final class WakeDeadlinePicker: NSView {
    private let dayButton = NSButton()
    private let calendarPicker = NSDatePicker()
    private let hour = NSPopUpButton()
    private let minute = NSPopUpButton()
    var onChange: ((Date) -> Void)?
    var onSizeChange: (() -> Void)?
    var onError: ((Error) -> Void)?

    init() {
        super.init(frame: .zero)
        dayButton.bezelStyle = .rounded
        dayButton.controlSize = .small
        dayButton.target = self
        dayButton.action = #selector(toggleCalendar)
        dayButton.imagePosition = .imageTrailing
        calendarPicker.datePickerStyle = .clockAndCalendar
        calendarPicker.datePickerElements = [.yearMonthDay]
        calendarPicker.target = self
        calendarPicker.action = #selector(chooseTime)
        calendarPicker.setAccessibilityLabel("结束日期日历")
        calendarPicker.isHidden = true

        for (menu, count, name) in [(hour, 24, "结束小时"), (minute, 60, "结束分钟")] {
            menu.controlSize = .small
            menu.addItems(withTitles: (0..<count).map { String(format: "%02d", $0) })
            menu.target = self
            menu.action = #selector(chooseTime)
            menu.setAccessibilityLabel(name)
        }
        let row = NSStackView(views: [dayButton, NSView(), hour, NSTextField(labelWithString: ":"), minute])
        row.alignment = .centerY
        row.spacing = 4
        let stack = NSStackView(views: [row, calendarPicker])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        seedFutureTime()
    }

    required init?(coder: NSCoder) { nil }

    func seedFutureTime() { show(Date().addingTimeInterval(3600)) }

    func show(_ date: Date) {
        let calendar = Calendar.autoupdatingCurrent
        let time = calendar.dateComponents([.hour, .minute], from: date)
        calendarPicker.dateValue = date
        hour.selectItem(at: time.hour ?? 0)
        minute.selectItem(at: time.minute ?? 0)
        updateDayButton()
    }

    func hideCalendar() {
        calendarPicker.isHidden = true
        updateDayButton()
    }

    private func updateDayButton() {
        let value = calendarPicker.dateValue
        let currentYear = Calendar.autoupdatingCurrent.isDate(value, equalTo: Date(), toGranularity: .year)
        let format = Date.FormatStyle.dateTime.month().day().weekday(.abbreviated)
        let date = value.formatted(currentYear ? format : format.year())
        dayButton.title = date
        dayButton.image = NSImage(systemSymbolName: calendarPicker.isHidden ? "chevron.down" : "chevron.up",
                                  accessibilityDescription: nil)
        dayButton.setAccessibilityLabel(calendarPicker.isHidden ? "展开结束日期日历，\(date)" : "收起结束日期日历，\(date)")
    }

    @objc private func toggleCalendar() {
        calendarPicker.isHidden.toggle()
        updateDayButton()
        onSizeChange?()
    }

    @objc private func chooseTime() {
        updateDayButton()
        let clock = Calendar.autoupdatingCurrent
        let day = calendarPicker.dateValue
        guard let date = clock.date(bySettingHour: hour.indexOfSelectedItem, minute: minute.indexOfSelectedItem,
                                    second: 0, of: day, matchingPolicy: .strict, repeatedTimePolicy: .first),
              clock.isDate(date, inSameDayAs: day) else {
            onError?(ScheduleError("该日期没有这个时刻，请换一个时间。"))
            return
        }
        onChange?(date)
    }
}

@MainActor
private final class WakeSettingsView: NSView, NSTextFieldDelegate {
    private let timerModel = WakeTimerPickerModel()
    private let batterySlider = ReleaseCommitSlider()
    private let stack = NSStackView()
    private var deadlinePicker: WakeDeadlinePicker?
    private let battery = NSTextField()
    private var shownTimer: WakeTimerChoice?
    private var committedBattery = WakePreferences.defaults.batteryLimit ?? 0
    var onSizeChange: (() -> Void)?
    var onEdit: ((WakeConditionEdit) throws -> Void)?
    var onError: ((Error) -> Void)?

    init() {
        super.init(frame: .zero)
        let timer = makeWakeTimerPicker(model: timerModel) { [weak self] option in self?.selectTimer(option) }
        timer.heightAnchor.constraint(equalToConstant: 30).isActive = true
        batterySlider.minValue = 0
        batterySlider.maxValue = 99
        batterySlider.controlSize = .regular
        batterySlider.isContinuous = true
        batterySlider.trackFillColor = brandAccent
        batterySlider.target = self
        batterySlider.action = #selector(batterySliderChanged(_:))
        batterySlider.cell?.setAccessibilityLabel("剩余电量截止")
        batterySlider.cell?.setAccessibilityHelp("使用电池时达到所设电量即结束，0 表示不限。")
        batterySlider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        batterySlider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        batterySlider.onTrackingFinished = { [weak self] value in
            guard let self else { return }
            if let value { self.commitBattery(value) }
            else { self.resetBatteryControls() }
        }
        battery.placeholderString = "不限"
        battery.alignment = .center
        battery.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        battery.delegate = self
        battery.setAccessibilityLabel("精确输入剩余电量")
        battery.toolTip = "输入 0–99，按回车确认。0 表示不限。"
        let batteryLabel = NSTextField(labelWithString: "剩余电量")
        batteryLabel.setContentHuggingPriority(.required, for: .horizontal)
        batteryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let batteryRow = NSStackView(views: [batteryLabel, batterySlider, battery])
        batteryRow.orientation = .horizontal
        batteryRow.alignment = .centerY
        batteryRow.distribution = .fill
        let timerLabel = NSTextField(labelWithString: "定时")
        timerLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timerLabel.setContentHuggingPriority(.required, for: .horizontal)
        let timerRow = NSView()
        for view in [timerLabel, timer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            timerRow.addSubview(view)
        }
        stack.addArrangedSubview(timerRow)
        stack.addArrangedSubview(batteryRow)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            timerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            timerLabel.leadingAnchor.constraint(equalTo: timerRow.leadingAnchor),
            timerLabel.centerYAnchor.constraint(equalTo: timerRow.centerYAnchor),
            timer.leadingAnchor.constraint(equalTo: timerLabel.trailingAnchor, constant: 8),
            timer.trailingAnchor.constraint(equalTo: timerRow.trailingAnchor),
            timer.topAnchor.constraint(equalTo: timerRow.topAnchor),
            timer.bottomAnchor.constraint(equalTo: timerRow.bottomAnchor),
            batteryRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            batteryRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
            battery.widthAnchor.constraint(equalToConstant: 57),
        ])
        show(.defaults)
    }

    required init?(coder: NSCoder) { nil }

    private func selectTimer(_ option: WakeTimerOption) {
        let selection: WakeTimerChoice
        switch option {
        case .off: selection = .off
        case .minutes(let minutes): selection = .minutes(minutes)
        case .custom:
            guard timerModel.selection != .custom else { return }
            timerModel.selection = .custom
            if case .until(let date) = shownTimer, date > Date() { showDeadline(date) }
            else { showDeadline(Date().addingTimeInterval(3600)) }
            onSizeChange?()
            return
        }
        if commit(.timer(selection)) {
            showTimer(selection)
        } else if let shownTimer {
            showTimer(shownTimer)
        }
        onSizeChange?()
    }

    func show(_ settings: WakePreferences) {
        if shownTimer != settings.timer { showTimer(settings.timer) }
        committedBattery = settings.batteryLimit ?? 0
        if !batterySlider.trackingMouse { batterySlider.integerValue = committedBattery }
        if !batterySlider.trackingMouse, battery.currentEditor() == nil { showBatteryReadout() }
    }

    private func showTimer(_ selection: WakeTimerChoice) {
        shownTimer = selection
        switch selection {
        case .off:
            timerModel.selection = .off
        case .minutes(let minutes):
            timerModel.selection = .minutes(minutes)
        case .until(let date):
            timerModel.selection = .custom
            showDeadline(date)
        }
        if timerModel.selection != .custom {
            deadlinePicker?.isHidden = true
            deadlinePicker?.hideCalendar()
        }
    }

    private func showDeadline(_ date: Date) {
        if deadlinePicker == nil {
            let picker = WakeDeadlinePicker()
            picker.onChange = { [weak self] date in self?.commit(.timer(.until(date))) }
            picker.onSizeChange = { [weak self] in self?.onSizeChange?() }
            picker.onError = { [weak self] error in self?.onError?(error) }
            stack.insertArrangedSubview(picker, at: 1)
            picker.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            deadlinePicker = picker
        }
        deadlinePicker?.show(date)
        deadlinePicker?.isHidden = false
    }

    func moveFocusBeforeHiding(to button: NSView) {
        guard let window else { return }
        let responder = window.firstResponder as? NSView
        guard battery.currentEditor() != nil || responder?.isDescendant(of: self) == true else { return }
        if !window.makeFirstResponder(button) { window.makeFirstResponder(nil) }
    }

    private func parseBattery(_ input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return 0 }
        let digits = text.hasSuffix("%") ? String(text.dropLast()) : text
        guard let value = Int(digits), (0...99).contains(value) else { return nil }
        return value
    }

    private func showBatteryReadout() {
        battery.stringValue = committedBattery == 0 ? "" : "\(committedBattery)%"
    }

    private func resetBatteryControls() {
        batterySlider.integerValue = committedBattery
        showBatteryReadout()
    }

    @objc private func batterySliderChanged(_ slider: NSSlider) {
        let value = Int(slider.doubleValue.rounded())
        if batterySlider.trackingMouse {
            if battery.currentEditor() != nil { window?.makeFirstResponder(nil) }
            battery.stringValue = "\(value)%"
        } else { commitBattery(value) }
    }

    private func commitBattery(_ value: Int) {
        defer { resetBatteryControls() }
        guard value != committedBattery else { return }
        do {
            try onEdit?(.battery(value == 0 ? nil : value))
            committedBattery = value
        } catch {
            onError?(error)
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) { showBatteryReadout() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === battery,
              commandSelector == #selector(NSResponder.insertNewline(_:)) ||
              commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) else { return false }
        guard let value = parseBattery(textView.string) else {
            onError?(ScheduleError("请输入 0–99 的电量百分比，0 表示不限。"))
            return true
        }
        commitBattery(value)
        window?.makeFirstResponder(nil)
        return true
    }

    @discardableResult
    private func commit(_ edit: WakeConditionEdit) -> Bool {
        do {
            try onEdit?(edit)
            return true
        } catch {
            onError?(error)
            return false
        }
    }
}

@main
enum SleeplessApp {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--cli" {
            exit(SleeplessCLI.run(Array(CommandLine.arguments.dropFirst(2))))
        }
        if let bundleIdentifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) { return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        objc_setAssociatedObject(app, &delegateKey, delegate, .OBJC_ASSOCIATION_RETAIN)
        app.run()
    }
}

nonisolated(unsafe) private var delegateKey = 0
