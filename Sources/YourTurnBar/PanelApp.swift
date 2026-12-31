import AgentCore
import AgentUI
import AppKit
import DuetAgent
import Observation
import ServiceManagement

/// The app around the panel: icon, window, shortcut, notifications, settings, life cycle.
@MainActor
final class PanelApp: NSObject, NSApplicationDelegate {
    private let options: LaunchOptions
    private let scenarios: [AgentID: FakeScenario]?
    private var isDemo: Bool { scenarios != nil }
    private static let lastDuetChannel = "lastDuetChannel"
    private var duetChannel: DuetChannel
    private let duetDirectory = DuetChannelDirectory()
    private let settings: ShellSettings
    private let store: LocalStore
    private let demoFolder = DemoFolder.make()

    /// One per agent that this run may show. Hiding an agent ends only its real backend.
    private var sessions: [AgentID: AgentSession] = [:]
    private var backends: [AgentID: SwitchableBackend] = [:]
    private let dotOpener: DotOpener
    private var model: PanelModel!
    private var keptOpen = false
    private var flash = FlashWatch()
    /// The panel's own button has already asked about unsent text.
    private var isQuitting = false
    private var isStopping = false
    private var isHotKeyRegistered = false
    private let launched = Date()

    private var icon: StatusIcon!
    private let panel = PanelWindow()
    private let hotKey = HotKey()
    private let rest = ScreenRest()
    private let notifier: Notifier
    private let dictation = OwnDictation()
    private var settingsWindow: SettingsWindow?
    private var iconWatch = IconWatch()
    private var firstStart: FirstStart!
    private var iconTimer: Timer?
    /// Kept apart from the settings: nothing the user chooses.
    private static let startedKey = "hasBeenSeen", iconNoticeKey = "iconNoticeSeen"
    private var isIconNoticeSeen = false
    private var clicksOutside: [Any] = []

    init(_ options: LaunchOptions) {
        self.options = options
        if case .demo(let scenarios) = options.mode { self.scenarios = scenarios } else { scenarios = nil }
        let remembered = scenarios == nil ? UserDefaults.standard.string(forKey: Self.lastDuetChannel) : nil
        duetChannel = remembered.flatMap(DuetChannel.init) ?? DuetChannel("Everything")!
        let saved = scenarios == nil ? AppSettings.load() : AppSettings()
        settings = ShellSettings(saved)
        dotOpener = DotOpener(isOn: saved.warmsUpAutomatically)
        store =
            scenarios == nil
            ? LocalStore(retention: saved.retention)
            : LocalStore(folder: demoFolder)
        notifier = Notifier(scenarios == nil ? .system : .console)
        super.init()
        makeModel()
    }

    // MARK: Life cycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.mainMenu()
        icon = StatusIcon(autosaveName: isDemo ? "YourTurnBarDemo" : "YourTurnBar")
        icon.onOpen = { [weak self] in self?.toggle() }
        icon.onEnd = { [weak self] in self?.close() }
        panel.onEscape = { [weak self] in self?.close() }
        notifier.onClick = { [weak self] agent in self?.open(agent) }
        notifier.onAccess = { [weak self] access in
            self?.settings.report(
                .notifications,
                access == .denied ? "Notifications are turned off for YourTurnBar. Turn them on in System Settings › Notifications." : nil)
            self?.offerNotifications()
        }
        settings.allowNotifications = { [weak self] in self?.notifier.askForPermission() }
        hotKey.onPress = { [weak self] in self?.toggle() }
        rest.onChange = { [weak self] in self?.restChanged() }
        settings.onChange = { [weak self] in self?.settingsChanged(from: $0) }

        registerHotKey()
        if isDemo {
            DemoFolder.removeStale()
        } else {
            // The user may have changed it in System Settings.
            let isOn = SMAppService.mainApp.status == .enabled
            if settings.value.opensAtLogin != isOn { settings.value.opensAtLogin = isOn }
            // Also removes what is too old from agents that are turned off.
            Task { [store, retention = settings.value.retention] in await store.setRetention(retention) }
        }
        Task { await notifier.checkPermission() }
        rest.start()
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != getpid() else { return }
            MainActor.assumeIsolated { self?.flash.activated(app?.bundleIdentifier) }
        }
        // An agent that was installed just now shows up when its app starts.
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookForApps() }
        }
        panel.show(model)
        model.start()
        observe()
        modelChanged()
        // Always: until the sessions hear that the panel is closed, they report every reading.
        applyPace()
        isIconNoticeSeen = !isDemo && UserDefaults.standard.bool(forKey: Self.iconNoticeKey)
        firstStart = FirstStart(
            isFirst: !options.opensPanel && (isDemo || !UserDefaults.standard.bool(forKey: Self.startedKey)), at: Date())
        lookAtIcon()
        watchIcon(every: 1)
        if options.opensPanel {
            Task {
                // The item gets its place in the menu bar a moment after the launch.
                for _ in 0..<10 where icon.frame == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                open()
            }
        }
    }

    // MARK: Our own icon

    private func watchIcon(every seconds: TimeInterval) {
        iconTimer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookAtIcon() }
        }
        timer.tolerance = seconds / 5
        RunLoop.main.add(timer, forMode: .common)
        iconTimer = timer
    }

    private func lookAtIcon() {
        let now = Date(), sight = icon.sight(isResting: rest.isResting)
        iconWatch.see(sight, at: now)
        if sight == .shown { wasSeen() }
        if firstStart.shouldOpen(sight, at: now) {
            iconWatch.confirm()
            if !panel.isVisible { open() }
        }
        if let timer = iconTimer, timer.timeInterval < 5, now.timeIntervalSince(launched) > FirstStart.end { watchIcon(every: 5) }
        updateIconNotice()
    }

    /// From now on the user knows that the app is there.
    private func wasSeen() {
        if !isDemo, !UserDefaults.standard.bool(forKey: Self.startedKey) { UserDefaults.standard.set(true, forKey: Self.startedKey) }
    }

    /// The panel says it until the user has seen it once, the settings for as long as it is so.
    private func updateIconNotice() {
        let notice =
            !iconWatch.isMissing
            ? nil
            : IconNotice.words(
                code: settings.value.hotKeyCode, modifiers: settings.value.hotKeyModifiers, isRegistered: isHotKeyRegistered)
        if settings.iconNotice != notice { settings.iconNotice = notice }
        let shown = isIconNoticeSeen ? nil : notice
        if model.iconNotice != shown { model.iconNotice = shown }
    }

    private func dismissIconNotice() {
        isIconNoticeSeen = true
        if !isDemo { UserDefaults.standard.set(true, forKey: Self.iconNoticeKey) }
        updateIconNotice()
    }

    /// Opening the app again from Finder shows the panel, also when macOS hides our icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        open()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isStopping else { return .terminateLater }
        // The system says why it asks us to quit. Logout and shutdown must not hang on our question.
        let isLogout =
            NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        guard isQuitting || mayLoseUnsentText(isLogout) else {
            open()
            return .terminateCancel
        }
        // Not what was there before the question: it may have gone out meanwhile, and come back.
        let hadText = model.hasUnsentText
        isStopping = true
        dictation.stop()
        Task { await finishQuitting(isLogout, hadText: hadText) }
        return .terminateLater
    }

    private func finishQuitting(_ isLogout: Bool, hadText: Bool) async {
        close()
        let isIdle = await Quitting.settle(Array(sessions.values)) { await isBusy() }
        // A send that was refused meanwhile puts its text back into the draft.
        await model.finishTextWork(limit: 2)
        if !hadText, !mayLoseUnsentText(isLogout) {
            isStopping = false
            isQuitting = false
            NSApp.reply(toApplicationShouldTerminate: false)
            return open()
        }
        Task {
            await model.stop()
            finish()
        }
        // A backend that hangs must not keep the app alive.
        try? await Task.sleep(nanoseconds: isIdle ? 5_000_000_000 : 1_000_000_000)
        finish()

        func finish() {
            if isDemo { try? FileManager.default.removeItem(at: demoFolder) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    private func isBusy() async -> Bool {
        if model.keepsPanelOpen { return true }
        for backend in backends.values where await backend.isBusy { return true }
        return false
    }

    /// For every way to quit except the panel's own button, which asks by itself.
    private func mayLoseUnsentText(_ isLogout: Bool) -> Bool {
        guard model.hasUnsentText else { return true }
        close()
        let alert = NSAlert()
        alert.messageText = "Quit with unsent text?"
        alert.informativeText = model.unsentTextWarning + (isLogout ? " YourTurnBar quits automatically in 20 seconds." : "")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Quit")
        var limit: Timer?
        if isLogout {
            let timer = Timer(timeInterval: 20, repeats: false) { _ in
                MainActor.assumeIsolated { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
            }
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .modalPanel)
            limit = timer
        }
        // Nothing is lost any more, so there is nothing left to ask.
        let watch = Quitting.watch(
            hasText: { [model] in model?.hasUnsentText ?? false }, gone: { NSApp.stopModal(withCode: .alertSecondButtonReturn) })
        RunLoop.main.add(watch, forMode: .common)
        RunLoop.main.add(watch, forMode: .modalPanel)
        let answer = Self.run(alert)
        watch.invalidate()
        limit?.invalidate()
        return answer == .alertSecondButtonReturn
    }

    // MARK: Agents

    /// Agents left out by `--agents` get no session at all. Hidden ones have a session without a backend.
    private func makeModel() {
        if !isDemo { settings.installed = VendorApps.installed() }
        let allowed = options.visibleAgents(hidden: [])
        for agent in allowed {
            guard let identity = AgentIdentity.all.first(where: { $0.id == agent }) else { continue }
            let scenarios = scenarios, dotOpener = dotOpener, duetSlug = duetChannel.slug
            let backend = SwitchableBackend(identity, isShown: !hiddenAgents.contains(agent)) {
                scenarios.map { FakeAgent(identity, scenario: $0[agent] ?? .quiet) }
                    ?? Backends.make(agent, dot: dotOpener, duetChannel: duetSlug)
            }
            backends[agent] = backend
            sessions[agent] = AgentSession(
                backend: backend, store: store,
                archiveID: agent == .duet && !isDemo ? duetChannel.archiveID : nil,
                conversationName: agent == .duet && !isDemo ? duetChannel.name : nil,
                warmsUpAutomatically: settings.value.preparesAutomatically(agent))
        }
        model = PanelModel(
            sessions: allowed.compactMap { sessions[$0] }, host: host(),
            duetChannel: !isDemo && allowed.contains(.duet) ? duetChannel : nil)
        model.dictationLocale = settings.value.dictationLocale
        model.hiddenAgents = hiddenAgents
        model.agentOrder = settings.value.agentOrder.map(AgentID.init(rawValue:))
    }

    private func selectDuetChannel(_ channel: DuetChannel) async -> AgentFailure? {
        guard !isStopping, !hiddenAgents.contains(.duet), let old = sessions[.duet] else { return AgentFailure(.notSupported) }
        guard !(await old.isActing) else { return AgentFailure(.busy) }
        if channel.slug != duetChannel.slug, case .uncertain = old.current.send { return AgentFailure(.busy) }
        if case .failure(let problem) = await duetDirectory.connect(channel) { return problem }
        guard !isStopping, !hiddenAgents.contains(.duet), sessions[.duet] === old,
            !(await old.isActing)
        else { return AgentFailure(.busy) }
        if channel.slug == duetChannel.slug {
            await old.refresh()
            return nil
        }
        let dotOpener = dotOpener
        let backend = SwitchableBackend(.duet, isShown: !hiddenAgents.contains(.duet)) {
            Backends.make(.duet, dot: dotOpener, duetChannel: channel.slug)
        }
        let next = AgentSession(backend: backend, store: store, archiveID: channel.archiveID, conversationName: channel.name)
        backends[.duet] = backend
        sessions[.duet] = next
        await model.replaceDuetSession(with: next, channel: channel)
        duetChannel = channel
        UserDefaults.standard.set(channel.name, forKey: Self.lastDuetChannel)
        applyPace()
        noteUnsentText()
        return nil
    }

    /// Switched off by the user, or without an app on this Mac. The two are kept apart: an agent comes
    /// back by itself once its app is installed, unless the user has switched it off.
    private var hiddenAgents: Set<AgentID> {
        VendorApps.hidden(settings.value, installed: settings.installed)
    }

    private func lookForApps() {
        guard !isDemo else { return }
        let found = VendorApps.installed(), before = hiddenAgents
        if settings.installed != found { settings.installed = found }
        guard hiddenAgents != before else { return }
        showAgents()
        offerNotifications()
    }

    private func showAgents() {
        let hidden = hiddenAgents
        model.hiddenAgents = hidden
        for (agent, backend) in backends {
            Task {
                if hidden.contains(agent), let session = sessions[agent] { await Self.prepareToHide(session, in: model) }
                noteUnsentText()
                // The user may have changed it again meanwhile.
                await backend.setShown(!hiddenAgents.contains(agent))
            }
        }
    }

    /// For the settings. Text changes only while the panel is open, or when an agent is hidden.
    private func noteUnsentText() { settings.unsent = Set(model.agentsWithUnsentText.map(\.id)) }

    /// Lets a running send or press end and store its result. The queue goes back into the draft: it must
    /// not go out by itself when the agent is shown again, maybe days later.
    static func prepareToHide(_ session: AgentSession, in model: PanelModel) async {
        await takeBackQueue(of: session, to: model)
        await session.quiesce(limit: Quitting.longestAction)
        // A queued message that could not be sent is back in the queue.
        await takeBackQueue(of: session, to: model)
    }

    private static func takeBackQueue(of session: AgentSession, to model: PanelModel) async {
        guard let text = await session.cancelQueued() else { return }
        let id = session.identity.id
        model.drafts[id] = [text, model.drafts[id] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func observe() {
        withObservationTracking {
            _ = (model.agents, model.keepsPanelOpen)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.modelChanged()
            }
        }
    }

    private func modelChanged() {
        icon.show(model.iconState, words: IconWords.text(model.iconState, agents: model.agents, unknown: model.unknown))
        notifier.update(model.agents, settings: settings.value, isQuiet: panel.isVisible)
        let isFlashing = model.keepsPanelOpen
        flash.flash(isFlashing)
        if keptOpen, !isFlashing, panel.isVisible {
            // The keyboard goes back to the panel only if the user has not turned to something else.
            if flash.userLeft { close() } else if PanelSight(panel) == .here { panel.makeKey() }
        }
        keptOpen = isFlashing
    }

    private func restChanged() {
        applyPace()
        guard !rest.isResting else { return }
        for session in sessions.values { Task { await session.refresh() } }
    }

    private func applyPace() {
        let pace: PollingPace = rest.isResting ? .resting : panel.isVisible ? .watching : .background
        for session in sessions.values { Task { await session.setPace(pace) } }
    }

    // MARK: Panel

    private func host() -> PanelHost {
        PanelHost(
            closePanel: { [weak self] in self?.close() },
            openSettings: { [weak self] in self?.openSettings() },
            requestAccessibility: { [weak self] in self?.requestAccessibility() },
            openVendorApp: { [weak self] in self?.openVendorApp($0) },
            quit: { [weak self] in
                self?.isQuitting = true
                NSApp.terminate(nil)
            },
            answerNotificationOffer: { [weak self] in self?.answerNotificationOffer($0) },
            dismissIconNotice: { [weak self] in self?.dismissIconNotice() },
            dictation: settings.value.usesOwnDictation && !isDemo ? dictation : nil,
            loadDuetChannels: { [weak self] in await self?.duetDirectory.channels() ?? [] },
            selectDuetChannel: { [weak self] channel in await self?.selectDuetChannel(channel) })
    }

    private func toggle() { PanelSight(panel) == .here ? close() : open() }

    private func open(_ agent: AgentID? = nil) {
        if let agent, model.agents.contains(where: { $0.id == agent }) { model.route = .agent(agent) }
        switch PanelSight(panel) {
        case .closed: break
        case .here:
            flash.returned()
            return panel.makeKey()
        case .elsewhere:
            // Left behind on another Space, for example when an app went full screen. With `makeKey` alone
            // the panel would take the keyboard where nobody sees it.
            flash.returned()
            panel.orderOut(nil)
            return panel.open(below: icon.frame)
        }
        lookForApps()
        flash.panelOpened(front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        panel.open(below: icon.frame)
        icon.panelChanged(isOpen: true)
        wasSeen()
        model.panelDidOpen()
        if rest.isResting { applyPace() }
        // Mouse events outside our windows need no permission.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        clicksOutside = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
                MainActor.assumeIsolated {
                    // A click on our own item is the item's business. Closing here would make it open again.
                    guard let self, self.icon.frame?.contains(NSEvent.mouseLocation) != true else { return }
                    self.flash.clickedOutside()
                    self.close()
                }
            },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if event.window === self.panel { self.flash.returned() }
                    if let window = self.settingsWindow?.window, event.window === window {
                        self.flash.clickedOutside()
                        self.close()
                    }
                }
                return event
            },
        ].compactMap { $0 }
    }

    private func close() {
        guard panel.isVisible, !model.keepsPanelOpen else { return }
        clicksOutside.forEach(NSEvent.removeMonitor)
        clicksOutside = []
        dictation.stop()
        panel.orderOut(nil)
        icon.panelChanged(isOpen: false)
        model.panelDidClose()
        if rest.isResting { applyPace() }
    }

    // MARK: What the panel asks for

    private func openSettings() {
        close()
        lookForApps()
        noteUnsentText()
        if settingsWindow == nil {
            settingsWindow = SettingsWindow(settings) { [weak self] in self?.clearHistory($0) }
        }
        settingsWindow?.show()
    }

    private func requestAccessibility() {
        guard !isDemo else { return note("would ask for the permission to read other apps") }
        // Puts YourTurnBar into the list. The settings page opens as well, because after a rebuild the list
        // may hold an old entry that has to be switched off and on.
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if let page = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(page)
        }
        close()
    }

    /// Explains first. The system's dialog comes only after a click.
    private func offerNotifications() {
        let agents = Notifier.offer(notifier.access, settings.value, shown: model.agents.map(\.identity))
        model.notificationOffer = agents
        settings.offerNotifications(agents)
    }

    private func answerNotificationOffer(_ isWanted: Bool) {
        if isWanted {
            // The system's dialog appears in the corner where the panel is.
            close()
            notifier.askForPermission()
        } else {
            for agent in model.notificationOffer { settings.value.notifies[agent.id.rawValue] = false }
        }
    }

    private func openVendorApp(_ agent: AgentID) {
        guard !isDemo else { return note("would open the app of \(agent.rawValue)") }
        guard let identity = sessions[agent]?.identity else { return }
        close()
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identity.vendorBundleID) else {
            return alert("\(identity.vendorAppName) was not found.")
        }
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { [weak self] _, error in
            guard error != nil else { return }
            Task { @MainActor in self?.alert("\(identity.vendorAppName) couldn’t be opened.") }
        }
    }

    private func alert(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        // The system would name it in the language of the Mac.
        alert.addButton(withTitle: "OK")
        Self.run(alert)
    }

    /// The keyboard goes to the alert even if macOS does not let the app come to the front.
    @discardableResult private static func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.window.styleMask.insert(.nonactivatingPanel)
        NSApp.activate()
        return alert.runModal()
    }

    private func note(_ text: String) { FileHandle.standardError.write(Data("demo: \(text)\n".utf8)) }

    // MARK: Settings

    private func settingsChanged(from old: AppSettings) {
        let new = settings.value
        if !isDemo { new.save() }
        if (new.hotKeyCode, new.hotKeyModifiers) != (old.hotKeyCode, old.hotKeyModifiers) { registerHotKey() }
        if new.retention != old.retention { Task { await store.setRetention(new.retention) } }
        if new.warmsUpAutomatically != old.warmsUpAutomatically {
            Task { await dotOpener.set(new.warmsUpAutomatically) }
        }
        for (agent, session) in sessions where new.preparesAutomatically(agent) != old.preparesAutomatically(agent) {
            Task { await session.setWarmsUpAutomatically(new.preparesAutomatically(agent)) }
        }
        if new.notifies != old.notifies, new.notifies.contains(where: { $0.value && old.notifies[$0.key] != true }) {
            notifier.askForPermission()
        }
        if new.opensAtLogin != old.opensAtLogin { setOpensAtLogin(new.opensAtLogin) }
        if new.usesOwnDictation != old.usesOwnDictation {
            if new.usesOwnDictation, !isDemo {
                Task { settings.report(.dictation, await OwnDictation.askForPermission()) }
            } else {
                dictation.stop()
                settings.report(.dictation, nil)
            }
            model.host = host()
        }
        model.dictationLocale = new.dictationLocale
        if new.hiddenAgents != old.hiddenAgents { showAgents() }
        model.agentOrder = new.agentOrder.map(AgentID.init(rawValue:))
        offerNotifications()
        updateIconNotice()
    }

    private func registerHotKey() {
        isHotKeyRegistered = hotKey.register(code: settings.value.hotKeyCode, modifiers: settings.value.hotKeyModifiers)
        settings.report(
            .hotKey, isHotKeyRegistered ? nil : "This shortcut can’t be used. Another app may be using it. Choose a different one.")
    }

    private func setOpensAtLogin(_ isOn: Bool) {
        guard !isDemo else { return }
        let service = SMAppService.mainApp
        // Also reached when we only take over the system's own state at the start.
        guard (service.status == .enabled) != isOn else { return }
        do {
            if isOn { try service.register() } else { try service.unregister() }
            settings.report(
                .login,
                service.status == .requiresApproval
                    ? "Allow YourTurnBar in System Settings › Login Items to open it at login." : nil)
        } catch {
            settings.report(.login, isOn ? "Open at login couldn’t be turned on." : "Open at login couldn’t be turned off.")
        }
    }

    private func clearHistory(_ agent: AgentID?) {
        Task {
            // Also the files of agents that are hidden now.
            await store.clearHistory(agent)
            for (id, session) in sessions where agent == nil || agent == id { await session.clearHistory() }
        }
    }

    /// Never visible for an accessory app, but without it ⌘C, ⌘V and the like do nothing in a text field.
    private static func mainMenu() -> NSMenu {
        func submenu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
            let menu = NSMenu(title: title)
            for (title, action, key) in items { menu.addItem(withTitle: title, action: action, keyEquivalent: key) }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            return item
        }
        let main = NSMenu()
        main.addItem(submenu("YourTurnBar", []))
        main.addItem(
            submenu(
                "Edit",
                [
                    ("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"),
                    ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                    ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a"),
                ]))
        main.addItem(submenu("Window", [("Close", #selector(NSWindow.performClose(_:)), "w")]))
        return main
    }
}
