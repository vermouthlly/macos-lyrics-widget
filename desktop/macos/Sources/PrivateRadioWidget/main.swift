import AppKit
import PrivateRadioWidgetCore
import SwiftUI

private final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool {
        true
    }
}

private final class DraggableWidgetWindow: NSWindow {
    private struct ResizeCorner {
        let left: Bool
        let right: Bool
        let top: Bool
        let bottom: Bool
    }

    private let dragMoveThreshold: CGFloat = 4
    private var dragStartMouseLocation: NSPoint?
    private var dragStartWindowFrame: NSRect?
    private var resizeCorner: ResizeCorner?
    private var moveStartMouseLocation: NSPoint?
    private var moveStartWindowOrigin: NSPoint?
    private var isMovingWindow = false

    override var canBecomeKey: Bool {
        WidgetWindowBehavior.acceptsTextInputFocus || super.canBecomeKey
    }

    override var canBecomeMain: Bool {
        WidgetWindowBehavior.acceptsTextInputFocus || super.canBecomeMain
    }

    override func sendEvent(_ event: NSEvent) {
        guard WidgetWindowMetrics.dragEverywhereEnabled else {
            super.sendEvent(event)
            return
        }

        switch event.type {
        case .leftMouseDown:
            if let resizeCorner = resizeCorner(for: event.locationInWindow) {
                dragStartMouseLocation = NSEvent.mouseLocation
                dragStartWindowFrame = frame
                self.resizeCorner = resizeCorner
                clearMoveDragState()
            } else {
                dragStartMouseLocation = nil
                dragStartWindowFrame = nil
                self.resizeCorner = nil
                if shouldAllowWindowMove(for: event) {
                    moveStartMouseLocation = NSEvent.mouseLocation
                    moveStartWindowOrigin = frame.origin
                    isMovingWindow = false
                } else {
                    clearMoveDragState()
                }
                super.sendEvent(event)
            }
        case .leftMouseDragged:
            if let startMouseLocation = dragStartMouseLocation,
               let startWindowFrame = dragStartWindowFrame,
               let resizeCorner {
                let currentMouseLocation = NSEvent.mouseLocation
                let delta = NSPoint(
                    x: currentMouseLocation.x - startMouseLocation.x,
                    y: currentMouseLocation.y - startMouseLocation.y
                )
                setFrame(resizedFrame(from: startWindowFrame, delta: delta, corner: resizeCorner), display: true)
                return
            }
            if let startMouseLocation = moveStartMouseLocation,
               let startWindowOrigin = moveStartWindowOrigin {
                let currentMouseLocation = NSEvent.mouseLocation
                let deltaX = currentMouseLocation.x - startMouseLocation.x
                let deltaY = currentMouseLocation.y - startMouseLocation.y
                if !isMovingWindow && hypot(deltaX, deltaY) >= dragMoveThreshold {
                    isMovingWindow = true
                }
                if isMovingWindow {
                    setFrameOrigin(NSPoint(
                        x: startWindowOrigin.x + deltaX,
                        y: startWindowOrigin.y + deltaY
                    ))
                    return
                }
            }
            super.sendEvent(event)
        case .leftMouseUp:
            let wasMoving = isMovingWindow
            dragStartMouseLocation = nil
            dragStartWindowFrame = nil
            resizeCorner = nil
            clearMoveDragState()
            if wasMoving {
                if let cancelEvent = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: NSPoint(x: -10_000, y: -10_000),
                    modifierFlags: event.modifierFlags,
                    timestamp: event.timestamp,
                    windowNumber: windowNumber,
                    context: nil,
                    eventNumber: event.eventNumber,
                    clickCount: event.clickCount,
                    pressure: 0
                ) {
                    super.sendEvent(cancelEvent)
                }
                return
            }
            super.sendEvent(event)
        default:
            super.sendEvent(event)
        }
    }

    private func clearMoveDragState() {
        moveStartMouseLocation = nil
        moveStartWindowOrigin = nil
        isMovingWindow = false
    }

    private func shouldAllowWindowMove(for event: NSEvent) -> Bool {
        guard let hitView = contentView?.hitTest(event.locationInWindow) else {
            return true
        }
        var cursor: NSView? = hitView
        while let view = cursor {
            if view is NSScroller || view is NSSlider || view is NSTextView {
                return false
            }
            if let textField = view as? NSTextField, textField.isEditable || textField.isSelectable {
                return false
            }
            cursor = view.superview
        }
        return true
    }

    private func resizeCorner(for location: NSPoint) -> ResizeCorner? {
        let inset = CGFloat(WidgetWindowMetrics.resizeCornerSize)
        let left = location.x <= inset
        let right = location.x >= frame.width - inset
        let bottom = location.y <= inset
        guard (left || right), bottom else {
            return nil
        }
        return ResizeCorner(left: left, right: right, top: false, bottom: bottom)
    }

    private func resizedFrame(from startFrame: NSRect, delta: NSPoint, corner: ResizeCorner) -> NSRect {
        var minX = startFrame.minX
        var maxX = startFrame.maxX
        var minY = startFrame.minY
        var maxY = startFrame.maxY

        if corner.left {
            minX += delta.x
        }
        if corner.right {
            maxX += delta.x
        }
        if corner.bottom {
            minY += delta.y
        }
        if corner.top {
            maxY += delta.y
        }

        let minWidth = minSize.width
        let minHeight = minSize.height
        let maxWidth = maxSize.width
        let maxHeight = maxSize.height

        let width = min(max(maxX - minX, minWidth), maxWidth)
        let height = min(max(maxY - minY, minHeight), maxHeight)

        if corner.left {
            minX = maxX - width
        } else {
            maxX = minX + width
        }
        if corner.bottom {
            minY = maxY - height
        } else {
            maxY = minY + height
        }

        return NSRect(x: minX, y: minY, width: width, height: height)
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var window: NSWindow?
    private var headphoneWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var supervisor: ServiceSupervisor?
    private var store: PrivateRadioStore?
    private var headphones: XM4HeadphonesController?
    private var musicNotificationObserver: NSObjectProtocol?
    private var windowMode = WidgetWindowBridge.fullModeName
    private var isApplyingWindowMode = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let config = WidgetConfiguration.resolve()
        config.prepareBundledDataIfNeeded()
        let supervisor = ServiceSupervisor(
            services: WidgetService.defaults(projectRoot: config.projectRoot),
            logDirectory: config.logDirectory
        )
        self.supervisor = supervisor

        let headphones = XM4HeadphonesController()
        headphones.onStateChange = { [weak self] in
            self?.updateStatusItem()
        }
        self.headphones = headphones

        createStatusItem()
        createWindow()
        showWindow()
        startObservingAppleMusicNotifications()
        headphones.start()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            supervisor.ensureServicesRunning()
            Task { @MainActor [weak self] in
                self?.store?.start()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopObservingAppleMusicNotifications()
        persistWindowSizeForCurrentMode()
        headphones?.stop()
        store?.stop()
        supervisor?.terminateLaunchedProcesses()
    }

    private func startObservingAppleMusicNotifications() {
        stopObservingAppleMusicNotifications()
        musicNotificationObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let parsed = SystemMusicPlayerNotification.parse(userInfo: notification.userInfo) else {
                return
            }
            Task { @MainActor [weak self] in
                await self?.store?.handleSystemMusicNotification(parsed)
            }
        }
    }

    private func stopObservingAppleMusicNotifications() {
        if let observer = musicNotificationObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            musicNotificationObserver = nil
        }
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.isVisible = true
        statusItem = item
        updateStatusItem()

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildStatusMenu(menu)
    }

    private func rebuildStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let connectionItem = NSMenuItem(title: headphones?.connectionTitle ?? "蓝牙：未连接", action: nil, keyEquivalent: "")
        connectionItem.isEnabled = false
        menu.addItem(connectionItem)

        let batteryItem = NSMenuItem(title: headphones?.batteryTitle ?? "电量：--", action: nil, keyEquivalent: "")
        batteryItem.isEnabled = false
        menu.addItem(batteryItem)

        menu.addItem(.separator())

        menu.addItem(toggleItem(
            "降噪",
            state: headphones?.noiseCancelling,
            action: #selector(toggleNoiseCancelling)
        ))
        let touchTitle = headphones?.touchSensorChangePending == true ? "触摸板控制（确认中…）" : "触摸板控制"
        let touchItem = toggleItem(
            touchTitle,
            state: headphones?.touchSensorEnabled,
            action: #selector(toggleTouchSensor)
        )
        touchItem.isEnabled = touchItem.isEnabled && headphones?.touchSensorChangePending != true
        menu.addItem(touchItem)

        menu.addItem(actionItem("显示耳机控制详情…", action: #selector(showHeadphoneDetails)))

        menu.addItem(.separator())

        menu.addItem(actionItem(WidgetStatusMenu.toggleTitle, action: #selector(togglePlayerVisibility)))
        menu.addItem(makeLyricsNudgeMenuItem())

        menu.addItem(.separator())

        menu.addItem(actionItem("Quit", action: #selector(quit), keyEquivalent: "q"))
    }

    private func makeLyricsNudgeMenuItem() -> NSMenuItem {
        let label = NSTextField(labelWithString: "歌词")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor

        let backwardButton = NSButton(title: "−1s", target: self, action: #selector(nudgeLyricsBackward))
        backwardButton.bezelStyle = .rounded
        backwardButton.toolTip = "歌词后退 1 秒"
        backwardButton.widthAnchor.constraint(equalToConstant: 52).isActive = true

        let forwardButton = NSButton(title: "+1s", target: self, action: #selector(nudgeLyricsForward))
        forwardButton.bezelStyle = .rounded
        forwardButton.toolTip = "歌词前进 1 秒"
        forwardButton.widthAnchor.constraint(equalToConstant: 52).isActive = true

        let stack = NSStackView(views: [label, backwardButton, forwardButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)
        stack.frame = NSRect(x: 0, y: 0, width: 180, height: 38)

        let item = NSMenuItem()
        item.view = stack
        return item
    }

    private func actionItem(_ title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    private func toggleItem(_ title: String, state: Bool?, action: Selector) -> NSMenuItem {
        let item = actionItem(title, action: action)
        item.state = state == true ? .on : .off
        item.isEnabled = headphones?.isConnected == true && state != nil
        return item
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let symbol = NSImage(
            systemSymbolName: WidgetStatusMenu.systemSymbolName,
            accessibilityDescription: "WH-1000XM4 耳机"
        )
        symbol?.isTemplate = true
        button.image = symbol
        button.title = headphones?.statusBarBatteryTitle ?? " --%"
        button.imagePosition = .imageLeft
        button.toolTip = headphones?.connectionTitle ?? "WH-1000XM4"
    }

    private func createWindow() {
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let size = clampedWindowSize(WidgetWindowSizePreference.loadFullSize(), visibleFrame: visibleFrame)
        let resolvedOrigin = WidgetWindowSizePreference.defaultTopRightOrigin(
            windowWidth: size.width,
            windowHeight: size.height,
            visibleMinX: visibleFrame.origin.x,
            visibleMinY: visibleFrame.origin.y,
            visibleWidth: visibleFrame.size.width,
            visibleHeight: visibleFrame.size.height
        )
        let origin = NSPoint(x: resolvedOrigin.x, y: resolvedOrigin.y)

        let window = DraggableWidgetWindow(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.title = "私人音乐小窗"
        window.level = WidgetWindowBehavior.staysAboveNormalApps ? .floating : .normal
        window.minSize = NSSize(
            width: CGFloat(WidgetWindowMetrics.minWidth),
            height: CGFloat(WidgetWindowMetrics.minHeight)
        )
        window.maxSize = NSSize(
            width: CGFloat(WidgetWindowMetrics.maxWidth),
            height: CGFloat(WidgetWindowMetrics.maxHeight)
        )
        window.setFrame(NSRect(origin: origin, size: size), display: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        var collectionBehavior: NSWindow.CollectionBehavior = []
        if WidgetWindowBehavior.joinsAllSpaces {
            collectionBehavior.insert(.canJoinAllSpaces)
        }
        if WidgetWindowBehavior.supportsFullScreenAuxiliary {
            collectionBehavior.insert(.fullScreenAuxiliary)
        }
        window.collectionBehavior = collectionBehavior
        window.delegate = self

        let client = URLSessionRadioClient()
        let store = PrivateRadioStore(
            localAgent: client,
            core: client
        )
        store.onWindowModeChange = { [weak self] mode in
            self?.applyWindowMode(mode)
        }

        let hostingView = DraggableHostingView(rootView: PrivateRadioWidgetView(store: store))

        if #available(macOS 26.0, *) {
            hostingView.autoresizingMask = [.width, .height]
            let glassView = NSGlassEffectView()
            glassView.style = .regular
            glassView.cornerRadius = CGFloat(WidgetWindowMetrics.cornerRadius)
            glassView.contentView = hostingView
            window.contentView = glassView
        } else {
            hostingView.translatesAutoresizingMaskIntoConstraints = false
            let contentView = NSView()
            contentView.wantsLayer = true
            contentView.layer?.backgroundColor = NSColor.clear.cgColor
            contentView.layer?.cornerRadius = CGFloat(WidgetWindowMetrics.cornerRadius)
            contentView.layer?.masksToBounds = true
            contentView.addSubview(hostingView)

            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                hostingView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                hostingView.topAnchor.constraint(equalTo: contentView.topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])

            window.contentView = contentView
        }
        self.window = window
        self.store = store
    }

    func windowDidResize(_ notification: Notification) {
        persistWindowSizeForCurrentMode()
    }

    private func showWindow() {
        if WidgetWindowBehavior.staysAboveNormalApps {
            window?.level = .floating
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showHeadphoneWindow() {
        guard let headphones else { return }
        if headphoneWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 650),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "WH-1000XM4 控制"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = .clear
            window.isOpaque = false
            window.isReleasedWhenClosed = false
            let hostingView = NSHostingView(rootView: HeadphoneDetailView(controller: headphones))
            hostingView.autoresizingMask = [.width, .height]
            if #available(macOS 26.0, *) {
                let glassView = NSGlassEffectView()
                glassView.style = .regular
                glassView.contentView = hostingView
                window.contentView = glassView
            } else {
                window.contentView = hostingView
            }
            window.center()
            headphoneWindow = window
        }
        headphoneWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func applyWindowMode(_ mode: String) {
        guard mode == WidgetWindowBridge.fullModeName || mode == WidgetWindowBridge.lyricsOnlyModeName else {
            return
        }
        if windowMode == WidgetWindowBridge.fullModeName {
            persistFullWindowSize()
        }
        windowMode = mode

        window?.minSize = NSSize(
            width: CGFloat(WidgetWindowMetrics.minWidth),
            height: CGFloat(mode == WidgetWindowBridge.lyricsOnlyModeName ? WidgetWindowMetrics.lyricsOnlyMinHeight : WidgetWindowMetrics.minHeight)
        )
        window?.maxSize = NSSize(width: CGFloat(WidgetWindowMetrics.maxWidth), height: CGFloat(WidgetWindowMetrics.maxHeight))
        guard let window else {
            return
        }
        let size: NSSize
        if mode == WidgetWindowBridge.lyricsOnlyModeName {
            let remembered = WidgetWindowSizePreference.loadFullSize()
            size = NSSize(width: CGFloat(remembered.width), height: CGFloat(WidgetWindowMetrics.lyricsOnlyHeight))
        } else {
            size = clampedWindowSize(WidgetWindowSizePreference.loadFullSize(), visibleFrame: window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame)
        }
        resizeWindow(to: size)
    }

    private func resizeWindow(to size: NSSize) {
        guard let window else {
            return
        }
        let currentFrame = window.frame
        let newFrame = NSRect(
            x: currentFrame.minX,
            y: currentFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )

        isApplyingWindowMode = true
        window.setFrame(newFrame, display: true, animate: true)
        isApplyingWindowMode = false
    }

    private func clampedWindowSize(_ size: WidgetWindowSize, visibleFrame: NSRect?) -> NSSize {
        let visibleFrame = visibleFrame ?? NSScreen.main?.visibleFrame
        let visibleMaxWidth = visibleFrame.map { Int($0.width.rounded(.down)) } ?? WidgetWindowMetrics.maxWidth
        let visibleMaxHeight = visibleFrame.map { Int($0.height.rounded(.down)) } ?? WidgetWindowMetrics.maxHeight
        let maxWidth = max(WidgetWindowMetrics.minWidth, min(WidgetWindowMetrics.maxWidth, visibleMaxWidth))
        let maxHeight = max(WidgetWindowMetrics.minHeight, min(WidgetWindowMetrics.maxHeight, visibleMaxHeight))
        return NSSize(
            width: CGFloat(min(max(size.width, WidgetWindowMetrics.minWidth), maxWidth)),
            height: CGFloat(min(max(size.height, WidgetWindowMetrics.minHeight), maxHeight))
        )
    }

    private func persistWindowSizeForCurrentMode() {
        guard !isApplyingWindowMode else {
            return
        }
        if windowMode == WidgetWindowBridge.fullModeName {
            persistFullWindowSize()
        } else if let window {
            let remembered = WidgetWindowSizePreference.loadFullSize()
            WidgetWindowSizePreference.saveFullSize(
                width: window.frame.width,
                height: Double(remembered.height)
            )
        }
    }

    private func persistFullWindowSize() {
        guard let window else {
            return
        }
        WidgetWindowSizePreference.saveFullSize(
            width: window.frame.width,
            height: window.frame.height
        )
    }

    @objc private func togglePlayerVisibility() {
        guard let window else {
            showWindow()
            return
        }
        if window.isVisible {
            window.orderOut(nil)
            return
        }
        showWindow()
    }

    @objc private func nudgeLyricsBackward() {
        store?.nudgeLyrics(by: -WidgetLyricsControl.nudgeStepMilliseconds)
    }

    @objc private func nudgeLyricsForward() {
        store?.nudgeLyrics(by: WidgetLyricsControl.nudgeStepMilliseconds)
    }

    @objc private func toggleNoiseCancelling() {
        guard let enabled = headphones?.noiseCancelling else { return }
        headphones?.setNoiseCancelling(!enabled)
    }

    @objc private func toggleTouchSensor() {
        guard let enabled = headphones?.touchSensorEnabled else { return }
        headphones?.setTouchSensor(!enabled)
    }

    @objc private func showHeadphoneDetails() {
        showHeadphoneWindow()
    }

    @objc private func quit() {
        stopObservingAppleMusicNotifications()
        headphones?.stop()
        store?.stop()
        supervisor?.terminateLaunchedProcesses()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
