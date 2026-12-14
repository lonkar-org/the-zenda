import AppKit
import QuartzCore

/// Runs the cloth and draws it on every refresh of the display it is on.
final class FlagView: NSView {
    private let scene: FlagScene
    private let cloth = Cloth()
    private let wave: () -> Wave
    private let metal = CAMetalLayer()
    private var link: CADisplayLink?
    private var last = 0.0
    private var time = 0.0
    private(set) var framesDrawn = 0
    private(set) var simulationSeconds = 0.0

    /// Set when Reduce Motion is on: the flag is drawn once, mid-wave, and left still.
    var isStill = false {
        didSet {
            link?.isPaused = isStill
            last = 0
            draw()
        }
    }

    init(scene: FlagScene, wave: @escaping () -> Wave) {
        self.scene = scene
        self.wave = wave
        super.init(frame: .zero)
        metal.device = scene.device
        metal.pixelFormat = FlagScene.pixelFormat
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = true
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Flag of India")
        // Start in full flight instead of unfurling from a flat sheet.
        let now = wave()
        for _ in 0..<150 { cloth.advance(by: 1.0 / 50, speed: now.speed, height: now.height) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { metal }
    override var mouseDownCanMoveWindow: Bool { true }

    // The view's own link follows it between displays and refresh rates, and the
    // system stops it while the view is hidden. Deciding that here from the window's
    // occlusion state is what left a reopened window with a frozen flag.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = isStill
        self.link = link
        resizeDrawable()
    }

    /// The link keeps its view alive, so closing the window has to end it.
    func stop() {
        link?.invalidate()
        link = nil
    }

    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); resizeDrawable() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resizeDrawable() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); if isStill { draw() } }

    private func resizeDrawable() {
        guard let window, bounds.width > 0, bounds.height > 0 else { return }
        metal.contentsScale = window.backingScaleFactor
        metal.drawableSize = convertToBacking(bounds).size
        if isStill { draw() }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = last == 0 ? link.duration : now - last
        last = now
        time += dt
        let wave = wave()
        let start = CACurrentMediaTime()
        cloth.advance(by: dt, speed: wave.speed, height: wave.height)
        simulationSeconds += CACurrentMediaTime() - start
        draw()
    }

    private func draw() {
        guard window != nil, metal.drawableSize.width > 0, let drawable = metal.nextDrawable() else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        scene.draw(cloth, to: drawable.texture, time: time, dark: dark) { $0.present(drawable) }
        framesDrawn += 1
    }
}

/// A 3:2 window, the flag's own proportions, that stays 3:2 at any size.
/// It is made when opened and thrown away when closed, so a closed window costs nothing.
final class FlagWindow: NSWindow, NSWindowDelegate {
    let flag: FlagView
    private let closed: () -> Void

    init?(wave: @escaping () -> Wave, closed: @escaping () -> Void) {
        guard let scene = FlagScene() else { return nil }
        flag = FlagView(scene: scene, wave: wave)
        self.closed = closed
        super.init(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "Flag of India"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        // Opens where the user is, over a full-screen app too, not on some other Space.
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentAspectRatio = NSSize(width: 3, height: 2)
        contentMinSize = NSSize(width: 300, height: 200)
        contentView = flag
        delegate = self
        center()
        setFrameAutosaveName("Flag")
    }

    /// Shows the window on the display the pointer is on, the one whose flag was clicked.
    func present() {
        if let here = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }), here != screen {
            let room = here.visibleFrame
            let width = min(frame.width, room.width, room.height * 1.5)
            setFrame(NSRect(x: room.midX - width / 2, y: room.midY - width / 3, width: width, height: width / 1.5), display: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        flag.stop()
        closed()
    }

    // A menu bar app has no main menu, so Command-W and Escape need handling here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}
