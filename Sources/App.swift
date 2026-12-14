import AppKit
import ServiceManagement

/// Holds the flag inside the status button. Changing this layer's contents is far
/// cheaper than setting the button's image, which redraws the whole status item.
private final class FlagLayerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks belong to the button
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Movement: Int { case speed, height }

    private let settings = Settings()
    private let sampler = LoadSampler()
    private let renderer = FlagRenderer()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let flagView = FlagLayerView()
    private var menu = NSMenu()
    private var pendingClick: Timer?
    private var flagWindow: FlagWindow?
    private let cpuItem = NSMenuItem(title: "CPU", action: nil, keyEquivalent: "")
    private let gpuItem = NSMenuItem(title: "GPU", action: nil, keyEquivalent: "")
    private let memoryItem = NSMenuItem(title: "Memory", action: nil, keyEquivalent: "")
    private let motionItem = NSMenuItem(title: "Still Because Reduce Motion Is On", action: nil, keyEquivalent: "")
    private let percentagesItem = NSMenuItem(title: "Show Percentages in Menu Bar", action: #selector(togglePercentages), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private var choiceItems: [NSMenuItem] = []

    private var load = Load()
    private var wave = Wave(speed: 0, height: 0)
    private var shown: (phase: Int, height: Int)?
    private var lastFrame = ProcessInfo.processInfo.systemUptime
    private var frameTimer: Timer?
    private var sampleTimer: Timer?
    private var asleep = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        load = sampler.sample()
        wave = Wave(speed: settings.speed.intensity(for: load), height: settings.height.intensity(for: load))
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        menu = buildMenu()
        setUpButton()
        fixWidth()
        refreshText()

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.sample() }
        timer.tolerance = 0.2
        // .common, so the flag and the figures keep moving while the menu is open.
        RunLoop.main.add(timer, forMode: .common)
        sampleTimer = timer

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(screensSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screensWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(restartAnimation),
                              name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        restartAnimation()
    }

    // MARK: Button

    private func setUpButton() {
        guard let button = statusItem.button else { return }
        // An empty image of the flag's size reserves its place beside the percentages.
        button.image = NSImage(size: renderer.canvas, flipped: false) { _ in true }
        flagView.wantsLayer = true
        flagView.layerContentsRedrawPolicy = .never
        flagView.layer?.contentsGravity = .resizeAspect
        button.addSubview(flagView)
        // macOS keeps the place the user Command-drags the flag to under this name.
        // There is no API to choose a place, or to hold the first one.
        statusItem.autosaveName = "Flag"
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func placeFlag() {
        guard let button = statusItem.button, let cell = button.cell as? NSButtonCell else { return }
        button.layoutSubtreeIfNeeded()
        let place = cell.imageRect(forBounds: button.bounds)
        let size = renderer.canvas
        flagView.frame = NSRect(x: place.midX - size.width / 2, y: button.bounds.midY - size.height / 2,
                                width: size.width, height: size.height)
    }

    /// Double-click opens the window, a single click the menu. The menu has to wait
    /// for a possible second click; a right or Control click opens it at once.
    @objc private func clicked() {
        let event = NSApp.currentEvent
        if pendingClick != nil {
            pendingClick?.invalidate()
            pendingClick = nil
            openWindow()
        } else if event?.type == .leftMouseUp, event?.modifierFlags.contains(.control) == false {
            pendingClick = Timer.scheduledTimer(withTimeInterval: min(NSEvent.doubleClickInterval, 0.3), repeats: false) { [weak self] _ in
                self?.pendingClick = nil
                self?.openMenu()
            }
        } else {
            openMenu()
        }
    }

    private func openMenu() {
        // With a menu set, AppKit places and highlights it; without one, clicks reach `clicked`.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openWindow() {
        if flagWindow == nil {
            flagWindow = FlagWindow(wave: { [weak self] in self?.wave ?? Wave(speed: 0, height: 0) }, closed: { [weak self] in
                // Later, because AppKit is still using the window while it closes.
                DispatchQueue.main.async {
                    self?.flagWindow = nil
                    malloc_zone_pressure_relief(nil, 0)
                }
            })
            flagWindow?.flag.isStill = reducesMotion
        }
        guard let flagWindow else {
            let alert = NSAlert()
            alert.messageText = "The flag window needs Metal, and it is not available on this Mac."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        flagWindow.present()
    }

    /// `--check-window`: opens, closes and reopens the real window, and says whether the flag moved each time.
    func checkWindow() {
        var failed = !percentagesStayPut()
        func open(_ name: String, then next: @escaping () -> Void) {
            openWindow()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
                let frames = flagWindow?.flag.framesDrawn ?? 0
                let cost = (flagWindow?.flag.simulationSeconds ?? 0) / Double(max(frames, 1)) * 1000
                print(String(format: "%@ %@: %d frames in 3 s, cloth %.1f ms a frame", frames > 60 ? "ok  " : "FAIL", name, frames, cost))
                if frames <= 60 { failed = true }
                flagWindow?.performClose(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                    if flagWindow != nil { print("FAIL the closed window is still held"); failed = true }
                    next()
                }
            }
        }
        open("first open") { open("reopened") { exit(failed ? 1 : 0) } }
    }

    /// Runs figures from 0 to 100% through the real button: the flag may not move, nor the text be cut off.
    private func percentagesStayPut() -> Bool {
        guard let button = statusItem.button, let cell = button.cell else { return false }
        let (load, shown) = (self.load, settings.showsPercentages)
        defer {
            self.load = load
            settings.showsPercentages = shown
            fixWidth()
            refreshText()
        }
        settings.showsPercentages = true
        fixWidth()
        var places: Set<CGFloat> = [], widths: Set<CGFloat> = [], fits = true
        for percent in 0...100 {
            self.load = Load(cpu: Double(percent) / 100, memory: Double(100 - percent) / 100)
            refreshText()
            button.window?.layoutIfNeeded()
            places.insert(button.convert(flagView.frame, to: nil).minX)
            widths.insert(statusItem.length)
            fits = fits && cell.cellSize.width <= statusItem.length
        }
        let still = places.count == 1 && widths.count == 1 && fits
        print("\(still ? "ok  " : "FAIL") percentages: flag at \(places.sorted()), item \(widths.sorted()) wide, text fits: \(fits)")
        return still
    }

    // MARK: Animation

    private func advanceWave() {
        let now = ProcessInfo.processInfo.systemUptime
        wave.advance(by: min(now - lastFrame, 0.5),
                     speed: settings.speed.intensity(for: load), height: settings.height.intensity(for: load))
        lastFrame = now
    }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func sample() {
        guard !asleep else { return }
        load = sampler.sample()
        refreshText()
    }

    @objc private func restartAnimation() {
        frameTimer?.invalidate()
        frameTimer = nil
        motionItem.isHidden = !reducesMotion
        flagWindow?.flag.isStill = reducesMotion
        lastFrame = ProcessInfo.processInfo.systemUptime
        showFrame()
        if !asleep && !reducesMotion { scheduleFrame() }
    }

    private func scheduleFrame() {
        let timer = Timer(timeInterval: wave.frameInterval, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.advanceWave()
            self.showFrame()
            self.scheduleFrame()
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    private func showFrame() {
        let phase = Int(wave.phase * Double(FlagRenderer.phases)) % FlagRenderer.phases
        let height = Int((wave.height * Double(FlagRenderer.heights)).rounded())
        if let shown, shown == (phase, height) { return }
        shown = (phase, height)
        flagView.layer?.contents = renderer.frame(phase: phase, height: height)
    }

    @objc private func screensSlept() { asleep = true; restartAnimation() }
    @objc private func screensWoke() { asleep = false; restartAnimation() }

    // MARK: Menu

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        for item in [cpuItem, gpuItem, memoryItem, motionItem] {
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let windowItem = NSMenuItem(title: "Open Flag Window", action: #selector(openWindow), keyEquivalent: "")
        windowItem.target = self
        menu.addItem(windowItem)
        menu.addItem(.separator())
        menu.addItem(movementItem("Wave Speed", .speed))
        menu.addItem(movementItem("Ripples", .height))
        menu.addItem(.separator())
        for item in [percentagesItem, loginItem] {
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Zenda", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        refreshChoices()
        return menu
    }

    private func movementItem(_ title: String, _ movement: Movement) -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        submenu.addItem(.sectionHeader(title: "Follows"))
        for source in Source.allCases { addChoice(source.title, source.rawValue, movement, to: submenu) }
        submenu.addItem(.separator())
        submenu.addItem(.sectionHeader(title: "Responds"))
        for response in Response.allCases { addChoice(response.title, response.rawValue, movement, to: submenu) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private func addChoice(_ title: String, _ value: String, _ movement: Movement, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.tag = movement.rawValue
        item.representedObject = value
        menu.addItem(item)
        choiceItems.append(item)
    }

    private func drive(_ movement: Movement) -> Drive { movement == .speed ? settings.speed : settings.height }

    @objc private func choose(_ item: NSMenuItem) {
        guard let movement = Movement(rawValue: item.tag), let value = item.representedObject as? String else { return }
        var drive = drive(movement)
        if let source = Source(rawValue: value) { drive.source = source }
        if let response = Response(rawValue: value) { drive.response = response }
        if movement == .speed { settings.speed = drive } else { settings.height = drive }
        refreshChoices()
    }

    private func refreshChoices() {
        for item in choiceItems {
            guard let movement = Movement(rawValue: item.tag), let value = item.representedObject as? String else { continue }
            let drive = drive(movement)
            item.state = value == drive.source.rawValue || value == drive.response.rawValue ? .on : .off
            // Direct or inverse means nothing when the movement follows nothing.
            if Response(rawValue: value) != nil { item.isEnabled = drive.source != .steady }
        }
        percentagesItem.state = settings.showsPercentages ? .on : .off
    }

    private func refreshText() {
        func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
        cpuItem.title = "CPU: \(percent(load.cpu))"
        gpuItem.isHidden = load.gpu == nil
        gpuItem.title = "GPU: \(percent(load.gpu ?? 0))"
        memoryItem.title = "Memory: \(percent(load.memory))"
        let title = settings.showsPercentages ? " \(Self.padded(load.cpu)) · \(Self.padded(load.memory))" : ""
        if statusItem.button?.title != title { statusItem.button?.title = title }
        statusItem.button?.setAccessibilityLabel("Flag of India, CPU \(percent(load.cpu)), memory \(percent(load.memory))")
    }

    /// Always as wide as "00%". 100 gives up its sign to fit.
    static func padded(_ value: Double) -> String {
        let percent = Int((value * 100).rounded())
        return percent > 99 ? "100" : String(format: "%02d%%", percent)
    }

    /// Sets the item's width once, for the widest figures, so changing numbers cannot move the flag.
    private func fixWidth() {
        guard let button = statusItem.button, let cell = button.cell else { return }
        if settings.showsPercentages {
            button.alignment = .left
            button.title = " 00% · 00%"
            statusItem.length = cell.cellSize.width.rounded(.up)
        } else {
            button.alignment = .center
            button.title = ""
            statusItem.length = NSStatusItem.variableLength
        }
        placeFlag()
    }

    @objc private func togglePercentages() {
        settings.showsPercentages.toggle()
        refreshChoices()
        fixWidth()
        refreshText()
    }

    // The user can change this in System Settings too, so it is read on every opening.
    func menuWillOpen(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            NSAlert(error: error).runModal()
        }
    }
}
