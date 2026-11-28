import SwiftUI
import AppKit
import Combine

@main
struct LiveCopilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        LiveCopilotMenuBar(coordinator: appDelegate.coordinator, delegate: appDelegate)
    }
}

/// Observe the settings owner so insertion changes take effect immediately.
private struct LiveCopilotMenuBar: Scene {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var updates: AppUpdateController
    let delegate: AppDelegate
    init(coordinator: AppCoordinator, delegate: AppDelegate) { self.coordinator = coordinator; updates = coordinator.updates; self.delegate = delegate }
    private var isInserted: Binding<Bool> {
        Binding(get: { coordinator.settings.showMenuBarIcon }, set: { inserted in
            guard coordinator.settings.showMenuBarIcon != inserted else { return }
            // MenuBarExtra can write back during scene reconciliation. Avoid
            // publishing the whole settings value inside that update cycle.
            DispatchQueue.main.async {
                if coordinator.settings.showMenuBarIcon != inserted {
                    coordinator.settings.showMenuBarIcon = inserted
                }
            }
        })
    }

    var body: some Scene {
        MenuBarExtra(isInserted: isInserted) {
            MenuContent(coordinator: coordinator, hotkeys: coordinator.hotkeys,
                        openSettings: { delegate.openSettings() },
                        openHistory: delegate.openHistory,
                        toggleOverlay: delegate.toggleOverlay)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: coordinator.isRunning ? "waveform" : "waveform.slash")
                if updates.hasUpdate { Image(systemName: "circle.fill").symbolRenderingMode(.palette).font(.system(size: 6)).foregroundStyle(LC.accent) }
            }.accessibilityLabel(updates.hasUpdate ? ServiceGuide.text("LiveCopilot, update available", "LiveCopilot，有可用更新", coordinator.settings.language) : "LiveCopilot")
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L10n.text("About LiveCopilot", language: coordinator.settings.language)) {
                    NSApp.orderFrontStandardAboutPanel(options: AppInfo.aboutPanelOptions(language: coordinator.settings.language))
                }
            }
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updates: coordinator.updates, language: coordinator.settings.language)
            }
        }
    }
}

/// The menu-bar dropdown.
private struct MenuContent: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var hotkeys: HotkeyStore
    let openSettings: () -> Void
    let openHistory: () -> Void
    let toggleOverlay: () -> Void

    private func t(_ text: String) -> String { L10n.text(text, language: coordinator.settings.language) }
    private func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, coordinator.settings.language) }
    /// One status line: listening state, and Jev Mode readiness when it applies.
    private var stateLine: String {
        var parts = [coordinator.isTransitioning ? (coordinator.isRunning ? b("Stopping…", "正在停止…") : b("Starting…", "正在启动…"))
                     : coordinator.isRunning ? b("● Listening", "● 正在监听") : b("○ Not listening", "○ 未在监听")]
        if coordinator.settings.automaticSuggestions && coordinator.settings.listeningService.isLocal {
            parts.append("Jev Mode " + (coordinator.laya.displayState == .ready ? b("ready", "已就绪") : b("not ready", "未就绪")))
        }
        return parts.joined(separator: " · ")
    }
    var body: some View {
        Text(stateLine)
        Text(t(coordinator.statusMessage))
            .font(.caption)

        Divider()

        Button {
            Task { await coordinator.toggle() }
        } label: {
            Label(t(coordinator.isRunning ? "Stop Listening" : "Start Listening") + (hotkeys.toggleListening.isAssigned ? " (\(hotkeys.toggleListening.display))" : ""), systemImage: coordinator.isRunning ? "stop.circle" : "play.circle")
        }
        .disabled(coordinator.isTransitioning)

        Button {
            coordinator.requestSuggestion(mode: .reply)
        } label: {
            Label("\(t(SuggestionMode.reply.label)) (\(hotkeys.combo(for: .reply).display))", systemImage: "text.bubble")
        }
        .disabled(coordinator.transcript.lines.isEmpty)

        Button {
            coordinator.toggleMic()
        } label: {
            Label(t(coordinator.micEnabled ? "Mute Mic (You)" : "Unmute Mic (You)"), systemImage: coordinator.micEnabled ? "mic.slash" : "mic")
        }

        Button { toggleOverlay() } label: {
            Label(t("Show / Hide Overlay") + " (\(hotkeys.toggleOverlay.display))", systemImage: "macwindow")
        }

        Divider()

        Button { openHistory() } label: { Label(t("History…"), systemImage: "clock.arrow.circlepath") }
        Button { openSettings() } label: { Label(t("Settings…"), systemImage: "gearshape") }
        CheckForUpdatesButton(updates: coordinator.updates, language: coordinator.settings.language)

        Divider()

        Button { NSApp.terminate(nil) } label: { Label(t("Quit LiveCopilot"), systemImage: "power") }
        Text("LiveCopilot " + AppInfo.display)
            .font(.caption2)
    }
}

/// Owns the overlay window, hotkeys, and settings window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    let coordinator = AppCoordinator(mockReasoning: UIFixture.reasoning)
    #else
    let coordinator = AppCoordinator()
    #endif
    private let hotkeys = HotkeyManager()
    private var overlay: OverlayWindow?
    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var terminationSignal: DispatchSourceSignal?
    private var terminationInProgress = false
    private var readyToTerminate = false
    private var settingsObservation: AnyCancellable?
    private var updateActivityObservation: AnyCancellable?
    private var onboardingObservation: AnyCancellable?
    private let mainThreadWatchdog = MainThreadWatchdog()

    func applicationDidFinishLaunching(_ notification: Notification) {
        CaptureDiagnostics.record(.appLaunch)
        if !coordinator.isMock { MainThreadSampler.shared.registerMainThread(); mainThreadWatchdog.start() }
        // Warm the audio services shortly after launch so the first Start is as quick as later ones.
        if !coordinator.isMock {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.coordinator.prewarmCapture() }
        }
        signal(SIGTERM, SIG_IGN)
        terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminationSignal?.setEventHandler { NSApp.terminate(nil) }
        terminationSignal?.resume()
        NSApp.setActivationPolicy(.regular)
        coordinator.updates.blockingReason = { [weak self] in
            guard let self else { return nil }
            let c = self.coordinator
            guard c.isRunning || c.isTransitioning || c.answerIsRunning || c.isIndexing || c.localModels.downloading != nil || c.laya.isBusy || c.appleSpeech.busy else { return nil }
            return ServiceGuide.text("Finish listening, indexing, or preparing models before checking for updates.",
                                     "请先结束监听、资料索引或模型准备，再检查更新。", c.settings.language)
        }
        coordinator.updates.prepareForRelaunch = { [weak self] in
            guard let self else { return }
            await self.coordinator.shutdown()
            _ = await self.coordinator.saveSessionAsync()
            self.readyToTerminate = true
        }
        coordinator.updates.openManagement = { [weak self] in self?.openSettings(initialPage: .about) }
        updateActivityObservation = Publishers.MergeMany([
            coordinator.objectWillChange.eraseToAnyPublisher(),
            coordinator.suggestion.objectWillChange.eraseToAnyPublisher(),
            coordinator.localModels.objectWillChange.eraseToAnyPublisher(),
            coordinator.appleSpeech.objectWillChange.eraseToAnyPublisher(),
            coordinator.laya.objectWillChange.eraseToAnyPublisher()
        ]).sink { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.coordinator.updates.activityDidChange()
                self.mainThreadWatchdog.updateState(.init(
                    isRunning: self.coordinator.isRunning,
                    isTransitioning: self.coordinator.isTransitioning,
                    answerIsRunning: self.coordinator.answerIsRunning,
                    transcriptLineCount: self.coordinator.transcript.lines.count))
            }
        }
        coordinator.updates.start()
        if !coordinator.isMock {
            // Confirm downloaded models shortly after launch so Settings opens already showing them ready.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await self?.coordinator.refreshModelReadiness()
            }
        }
        // With onboarding pending, its model step loads Laya instead.
        if !coordinator.onboarding.state.shouldPresent { coordinator.prepareInstalledLayaIfNeeded() }
        if AppPaths.isOnboardingPreview && ProcessInfo.processInfo.arguments.contains("--onboarding-dark") {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }

        let overlay = OverlayWindow(rootView: OverlayView(coordinator: coordinator, transcriptPreferences: coordinator.settingsDefaults, onContentHeight: { [weak self] height in
            // Hosting can measure synchronously inside OverlayWindow.init, before self.overlay is assigned.
            DispatchQueue.main.async { self?.overlay?.contentHeightChanged(height) }
        }, onMinimumHeight: { [weak self] height in
            DispatchQueue.main.async { self?.overlay?.minimumContentHeightChanged(height) }
        }, growsToFit: { [weak self] height in self?.overlay?.growsToFit(height: height) ?? false }))
        if !coordinator.onboarding.state.shouldPresent || coordinator.isMock {
            coordinator.onboarding.enterOverlay()
            overlay.orderFrontRegardless()
        }
        self.overlay = overlay
        overlay.onCaptureProtectionChanged = { [weak self] status in
            guard self?.coordinator.overlayCaptureProtection != status else { return }
            self?.coordinator.overlayCaptureProtection = status
        }
        if AppPaths.isOnboardingPreview && ProcessInfo.processInfo.arguments.contains("--onboarding-compact") {
            overlay.setContentSize(NSSize(width: 400, height: 280))
        }
        overlay.onManualHeight = { [weak self] in self?.coordinator.settings.overlayAutoHeight = false }
        settingsObservation = coordinator.$settings.sink { [weak self] settings in self?.applyPreferences(settings) }
        coordinator.onOpenSettings = { [weak self] in self?.openSettings() }
        coordinator.onOpenOnboarding = { [weak self] in self?.openOnboarding() }
        coordinator.onShowOverlayTips = { [weak self] in
            guard let self else { return }
            self.closeOnboarding(); self.settingsWindow?.orderOut(nil)
            self.coordinator.onboarding.replayTips()
            self.syncGuidancePresentation()
            self.overlay?.makeKeyAndOrderFront(nil)
        }
        onboardingObservation = coordinator.onboarding.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncGuidancePresentation() }
        }
        syncGuidancePresentation()
        // Opening the app shows the window even when it docks; it tucks away only after the
        // pointer has visited it and left. (Applying preferences above tucked a docked window.)
        if !coordinator.onboarding.state.shouldPresent || coordinator.isMock { overlay.revealUntilVisited() }
        coordinator.onShowOverlay = { [weak self] automatic in self?.overlay?.showForAnswer(automatic: automatic) }

        hotkeys.onError = { [weak self] message in self?.coordinator.statusMessage = message }
        hotkeys.register(
            store: coordinator.hotkeys,
            onSuggest: { [weak self] mode in self?.coordinator.requestSuggestion(mode: mode) },
            onToggleOverlay: { [weak self] in self?.toggleOverlay() },
            onToggleListening: { [weak self] in self?.coordinator.toggleListeningFromShortcut() }
        )
        // Rebind live whenever Settings records a new shortcut.
        coordinator.onHotkeysChanged = { [weak self] in self?.hotkeys.reload() }
        coordinator.onHotkeyRecordingChanged = { [weak self] in self?.hotkeys.setRecording($0) }

        // Credential checks are asynchronous and silent. An empty startup cache is not
        // evidence that the user has never configured a key; Settings stays user-initiated.
        if (!coordinator.isMock && coordinator.onboarding.state.shouldPresent) ||
            AppPaths.isOnboardingPreview {
            openOnboarding()
        }
        #if DEBUG
        if coordinator.isMock {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await UIFixture.apply(to: self.coordinator,
                                      openSettings: { self.openSettings(initialPage: $0) },
                                      openHistory: { self.openHistory() })
            }
        }
        #endif
    }

    private func applyPreferences(_ settings: AppSettings) {
        hotkeys.setEnabledModes(settings.enabledSuggestionModes)
        for window in [overlay, settingsWindow, historyWindow, onboardingWindow].compactMap({ $0 }) {
            if window is OverlayWindow {
                applyAppearance(to: window, background: settings.background)
            } else {
                applyAdaptiveAppearance(to: window, translucent: window === settingsWindow)
            }
            if !(window is OverlayWindow) { window.sharingType = .readOnly }
        }
        let preview = coordinator.isMock && (AppPaths.isOnboardingPreview || ProcessInfo.processInfo.arguments.contains("--ui-preview"))
        overlay?.setCaptureExcluded(settings.excludeOverlayFromCapture && !preview)
        overlay?.configure(autoHeight: settings.overlayAutoHeight, edgeHide: settings.overlayEdgeHide)
        if let menu = NSApp.mainMenu { localizeMenu(menu, language: settings.language) }
        settingsWindow?.title = L10n.text("LiveCopilot Settings", language: settings.language)
        historyWindow?.title = L10n.text("LiveCopilot — History", language: settings.language)
        onboardingWindow?.title = ServiceGuide.text("Welcome to LiveCopilot", "欢迎使用 LiveCopilot", settings.language)
        syncGuidancePresentation()
    }

    /// Settings, History and onboarding follow the system appearance on the design-system canvas.
    /// Translucent windows let the settings sidebar's material show the desktop; the content pane
    /// draws its own opaque canvas.
    private func applyAdaptiveAppearance(to window: NSWindow, translucent: Bool = false) {
        window.appearance = nil
        window.isOpaque = !translucent
        window.backgroundColor = translucent ? .clear : LC.canvasNSColor
    }

    private func applyAppearance(to window: NSWindow, background: AppBackground) {
        window.appearance = background.usesLightAppearance ? NSAppearance(named: .aqua) : nil
        if !(window is OverlayWindow) {
            // The SwiftUI material covers the content area, not AppKit's titlebar.
            // A nearly opaque window backing keeps the titlebar legible while
            // retaining the frosted content's small amount of translucency.
            window.isOpaque = background != .frosted
            window.backgroundColor = background == .frosted
                ? NSColor(calibratedRed: 0.94, green: 0.96, blue: 0.99, alpha: 0.96)
                : .white
        }
    }

    private func localizeMenu(_ menu: NSMenu, language: AppLanguage) {
        for item in menu.items {
            let standard = ["Edit", "View", "Window", "Help", "Undo", "Redo", "Cut", "Copy", "Paste", "Select All", "Close Window", "Minimize", "Zoom", "Bring All to Front", "Hide LiveCopilot", "Hide Others", "Show All", "About LiveCopilot", "Check for Updates…"]
            if let original = standard.first(where: { item.title == $0 || item.title == L10n.chinese[$0] || item.title == L10n.text($0, language: .traditionalChinese) }) {
                item.title = L10n.text(original, language: language)
            }
            if let submenu = item.submenu { localizeMenu(submenu, language: language) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if readyToTerminate { return .terminateNow }
        guard !terminationInProgress else { return .terminateCancel }
        terminationInProgress = true
        let finishTermination: @MainActor () -> Void = { [weak self, weak sender] in
            guard let self, !self.readyToTerminate else { return }
            self.readyToTerminate = true
            sender?.terminate(nil)
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.coordinator.shutdown()
            finishTermination()
        }
        // Hard overall quit watchdog: never let a hung XPC/network/subsystem call ignore Cmd+Q forever.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !self.readyToTerminate else { return }
            DebugLog.log("shutdown watchdog forcing termination after 8s")
            finishTermination()
        }
        // Keep the normal event loop running while asynchronous Live close events
        // arrive. AppKit's terminateLater loop can starve MainActor cleanup tasks.
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        mainThreadWatchdog.stop()
        overlay?.stopWatching()
        hotkeys.unregisterAll()
        coordinator.saveSession()
        coordinator.sessions.flushSync(timeout: 1.5)
        CaptureDiagnostics.record(.cleanExit)
        CaptureDiagnostics.flush(timeout: 0.5)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let onboardingWindow, onboardingWindow.isVisible {
            onboardingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        // A Dock click: the pointer is on the Dock, so stay visible until it reaches the window.
        overlay?.revealUntilVisited()
        overlay?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func toggleOverlay() {
        guard !coordinator.onboarding.isPresentingGuide else { return }
        overlay?.toggleVisibility()
        DebugLog.log("overlay.visibility visible=\(overlay?.isVisible == true)")
    }

    func openSettings(initialPage: SettingsPage = .overview) {
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        #if DEBUG
        let initialServiceRole = UIFixture.serviceRole
        #else
        let initialServiceRole = 0
        #endif
        let hosting = NSHostingController(rootView: SettingsView(coordinator: coordinator, initialPage: initialPage, initialServiceRole: initialServiceRole))
        let window = NSWindow(contentViewController: hosting)
        window.title = L10n.text("LiveCopilot Settings", language: coordinator.settings.language)
        window.sharingType = .readOnly
        applyAdaptiveAppearance(to: window, translucent: true)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 820, height: 640)
        window.setContentSize(NSSize(width: 860, height: 680))
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow = window
    }

    func openOnboarding() {
        if let onboardingWindow {
            onboardingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        coordinator.onboarding.isPresentingGuide = true
        coordinator.onboarding.reopen()
        let view = OnboardingView(coordinator: coordinator, close: { [weak self] in self?.closeOnboarding() },
                                  beginListening: { [weak self] in
            guard let self else { return }
            self.closeOnboarding()
            Task { await self.coordinator.start() }
        }, beginTyping: { [weak self] in self?.closeOnboarding() })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = ServiceGuide.text("Welcome to LiveCopilot", "欢迎使用 LiveCopilot", coordinator.settings.language)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.sharingType = .readOnly
        window.minSize = NSSize(width: 1040, height: 700)
        let visibleSize = (NSScreen.main?.visibleFrame.size ?? NSSize(width: 1120, height: 760))
        window.setContentSize(NSSize(width: min(1040, visibleSize.width), height: min(700, visibleSize.height)))
        // Appearance and compact-layout switches apply only to the isolated preview.
        if AppPaths.isOnboardingPreview {
            if ProcessInfo.processInfo.arguments.contains("--onboarding-dark") { window.appearance = NSAppearance(named: .darkAqua) }
            if ProcessInfo.processInfo.arguments.contains("--onboarding-compact") { window.setContentSize(NSSize(width: 1040, height: 700)) }
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        onboardingWindow = window
        overlay?.orderOut(nil)
        window.center(); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    private func closeOnboarding() { onboardingWindow?.close() }

    private func syncGuidancePresentation() {
        let guide = coordinator.onboarding.isPresentingGuide
        let tips = coordinator.onboarding.visibleTip != nil
        overlay?.setupWindowVisible = guide
        overlay?.guidanceActive = tips
        if guide { overlay?.orderOut(nil) }
        else if tips { overlay?.reveal() }
    }

    func openHistory() {
        if let historyWindow {
            historyWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingController(rootView: HistoryView(coordinator: coordinator))
        let window = NSWindow(contentViewController: hosting)
        window.title = L10n.text("LiveCopilot — History", language: coordinator.settings.language)
        window.sharingType = .readOnly
        applyAdaptiveAppearance(to: window)
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 720, height: 460))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.historyWindow = window
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === onboardingWindow else { return }
        // Closing the window preserves an in-progress guide; explicit Skip and
        // Finish record their own disposition before arriving here.
        window.contentViewController = nil
        onboardingWindow = nil
        coordinator.onboarding.isPresentingGuide = false
        coordinator.onboarding.enterOverlay()
        syncGuidancePresentation()
        overlay?.revealUntilVisited()
        overlay?.makeKeyAndOrderFront(nil)
    }
}
