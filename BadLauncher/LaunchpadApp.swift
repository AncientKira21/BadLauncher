import SwiftUI
import AppKit
import SwiftData
import Combine
import QuartzCore
import CoreImage
import Darwin
import Carbon
import Carbon.HIToolbox
import UniformTypeIdentifiers

final class MenuBarAlphaController {
    static let shared = MenuBarAlphaController()

    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias SetMenuBarInsetAndAlphaFn = @convention(c) (Int32, Double, Double, Float) -> Int32

    private let mainConnection: MainConnectionFn?
    private let setMenuBarInsetAndAlpha: SetMenuBarInsetAndAlphaFn?
    private var currentAlpha: Float = 1.0
    private var animationTimer: DispatchSourceTimer?

    private init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) {
            mainConnection = dlsym(handle, "CGSMainConnectionID").map { unsafeBitCast($0, to: MainConnectionFn.self) }
            setMenuBarInsetAndAlpha = dlsym(handle, "CGSSetMenuBarInsetAndAlpha").map { unsafeBitCast($0, to: SetMenuBarInsetAndAlphaFn.self) }
        } else {
            mainConnection = nil
            setMenuBarInsetAndAlpha = nil
        }
    }

    func setAlpha(_ alpha: Float) {
        stopAnimation()
        applyAlpha(alpha)
    }

    func animateAlpha(to target: Float, duration: TimeInterval) {
        stopAnimation()
        let clampedTarget = min(1.0, max(0.0, target))
        let startAlpha = currentAlpha
        guard duration > 0.01, abs(clampedTarget - startAlpha) > 0.005 else {
            applyAlpha(clampedTarget)
            return
        }

        let startTime = CACurrentMediaTime()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let elapsed = CACurrentMediaTime() - startTime
            let t = min(1.0, max(0.0, elapsed / duration))
            let eased = Float(1.0 - pow(1.0 - t, 3.0))
            let value = startAlpha + (clampedTarget - startAlpha) * eased
            self.applyAlpha(value)
            if t >= 1.0 {
                self.stopAnimation()
            }
        }
        animationTimer = timer
        timer.resume()
    }

    private func stopAnimation() {
        animationTimer?.cancel()
        animationTimer = nil
    }

    private func applyAlpha(_ alpha: Float) {
        let clamped = min(1.0, max(0.0, alpha))
        currentAlpha = clamped
        guard let mainConnection, let setMenuBarInsetAndAlpha else { return }
        _ = setMenuBarInsetAndAlpha(mainConnection(), 0.0, 1.0, clamped)
    }
}

final class WallpaperBlurCache {
    static let shared = WallpaperBlurCache()

    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])
    private var cachedSourceID: ObjectIdentifier?
    private var cachedQuantizedIntensity: Int = -1
    private var cachedBlurredImage: CGImage?
    private let lock = NSLock()

    func blurredImage(for source: CGImage, intensity: Double = 0.78) -> CGImage {
        let sourceID = ObjectIdentifier(source)
        let clampedIntensity = max(0.0, min(1.0, intensity))
        let quantized = Int((clampedIntensity * 100.0).rounded())
        lock.lock()
        if cachedSourceID == sourceID, cachedQuantizedIntensity == quantized, let cached = cachedBlurredImage {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let srcW = CGFloat(source.width)
        let srcH = CGFloat(source.height)
        let maxDim: CGFloat = 1280
        let scale = min(1.0, maxDim / max(srcW, srcH))
        let outW = max(1, (srcW * scale).rounded())
        let outH = max(1, (srcH * scale).rounded())
        let outRect = CGRect(x: 0, y: 0, width: outW, height: outH)

        var ciImage = CIImage(cgImage: source)
        if scale < 1.0 {
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        // Match Launchpad.app's frosted wallpaper blur (~23pt sigma at default 0.78 intensity)
        let blurSigma = CGFloat(clampedIntensity) * 22.5 * (outW / 1280.0)
        let blurred: CIImage
        if blurSigma > 0.25 {
            blurred = ciImage
                .clampedToExtent()
                .applyingGaussianBlur(sigma: Double(blurSigma))
                .cropped(to: outRect)
        } else {
            blurred = ciImage.cropped(to: outRect)
        }

        let scrim = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.24)).cropped(to: outRect)
        let composited = scrim.composited(over: blurred).cropped(to: outRect)

        let result = ciContext.createCGImage(composited, from: outRect) ?? source
        lock.lock()
        cachedSourceID = sourceID
        cachedQuantizedIntensity = quantized
        cachedBlurredImage = result
        lock.unlock()
        return result
    }
}

extension Notification.Name {
    static let launchpadWindowShown = Notification.Name("LaunchpadWindowShown")
    static let launchpadWindowClosing = Notification.Name("LaunchpadWindowClosing")
    static let launchpadWindowHidden = Notification.Name("LaunchpadWindowHidden")
    static let launchpadWindowInteractiveProgress = Notification.Name("LaunchpadWindowInteractiveProgress")
    static let launchpadWallpaperImageDidChange = Notification.Name("LaunchpadWallpaperImageDidChange")
}

class BorderlessWindow: NSWindow {
    var shouldAllowTopBarDrag: (() -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown,
           shouldAllowTopBarDrag?() == true {
            let loc = event.locationInWindow
            let topBarHeight: CGFloat = 56
            let resizeMargin: CGFloat = 6
            let trailingButtonsWidth: CGFloat = 92
            let inTopBar = loc.y >= frame.height - topBarHeight
                && loc.y <= frame.height - resizeMargin
                && loc.x >= resizeMargin
                && loc.x <= frame.width - trailingButtonsWidth

            if inTopBar {
                let isSelectingTextInActiveField: Bool = {
                    guard let textView = firstResponder as? NSTextView,
                          !textView.string.isEmpty else { return false }
                    return loc.y < frame.height - 14
                }()

                if !isSelectingTextInActiveField {
                    let startPoint = NSEvent.mouseLocation
                    var didStartWindowDrag = false
                    var bufferedUpEvent: NSEvent?

                    while let next = nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                        if next.type == .leftMouseUp {
                            bufferedUpEvent = next
                            break
                        }
                        let current = NSEvent.mouseLocation
                        if hypot(current.x - startPoint.x, current.y - startPoint.y) >= 4 {
                            didStartWindowDrag = true
                            performDrag(with: event)
                            break
                        }
                    }

                    if didStartWindowDrag {
                        return
                    }

                    super.sendEvent(event)
                    if let up = bufferedUpEvent {
                        super.sendEvent(up)
                    }
                    return
                }
            }
        }
        super.sendEvent(event)
    }
}

@main
struct LaunchpadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene { Settings {} }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSGestureRecognizerDelegate {
    static var shared: AppDelegate?

    // let authStore = FileAuthStore()
    private var window: NSWindow?
    // Settings sheets can become key; background geometry belongs to this window.
    var launchpadWindow: NSWindow? { window }
    private let minimumContentSize = NSSize(width: 800, height: 600)
    private var lastShowAt: Date?
    private var cancellables = Set<AnyCancellable>()
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyEventHandler: EventHandlerRef?
    // private var aiHotKeyRef: EventHotKeyRef?
    private let launchpadHotKeySignature = fourCharCode("LNXK")
    // private let aiOverlayHotKeySignature = fourCharCode("AIOV")
    
    let appStore: AppStore
    var modelContainer: ModelContainer?
    private var cliIPCServer: LaunchNextCLIIPCServer?
    private var didConfigureModelContext = false
    private var isTerminating = false
    private var windowIsVisible = false
    private var isAnimatingWindow = false
    private var pendingShow = false
    private var pendingHide = false
    private var isHeadlessCLIRuntime = false
    private var isHeadlessTUIRuntime = false
    private var isPerformingExternalSystemDrag = false
    private var activeModalDialogCount = 0
    private var cliEndpointSocketPath: String?
    private var cliEndpointMonitorTimer: DispatchSourceTimer?
    private var hotCornerMonitor: HotCornerMonitor?
    // Experimental low-level gesture monitor.
    // Remove this property if gesture support is dropped together with
    // bindGesturePreference()/updateGestureMonitor()/handleGestureTrigger().
    private var gestureMonitor: GestureMonitor?
    // Wake recovery work items for the experimental gesture monitor.
    // If gesture support is removed later, delete this together with
    // bindGestureWakeRecovery()/scheduleGestureWakeRecovery().
    private var gestureWakeRecoveryWorkItems: [DispatchWorkItem] = []

    override init() {
        AppStore.migrateLegacyPreferencesIfNeeded()
        appStore = AppStore()
        super.init()
    }
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        if runHeadlessModeIfRequested() { return }
        guard !isTerminating else { return }

        Self.shared = self
        // let copilotProvider = CopilotProvider(authStore: authStore)
        // LLMProviderRegistry.shared.register(provider: copilotProvider)

        appStore.syncGlobalHotKeyRegistration()
        // appStore.syncAIOverlayHotKeyRegistration()

        SoundManager.shared.bind(appStore: appStore)
        VoiceManager.shared.bind(appStore: appStore)

        let launchedAtLogin = wasLaunchedAsLoginItem()
        let shouldSilentlyLaunch = launchedAtLogin && appStore.isStartOnLogin

        setupWindow(showImmediately: !shouldSilentlyLaunch)
        appStore.performInitialScanIfNeeded()
        appStore.startAutoRescan()

        bindAppearancePreference()
        bindControllerPreference()
        bindControllerMenuToggle()
        bindSystemUIVisibility()
        bindCLICodePreference()
        bindHotCornerPreference()
        // Experimental gesture wiring entry point.
        // Remove this call if the gesture feature is removed later.
        bindGesturePreference()
        // Experimental wake recovery for low-level gesture input.
        // Remove this call if gesture support is removed later.
        bindGestureWakeRecovery()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyAppearancePreference(self.appStore.effectiveAppearancePreference)
            self.updateSystemUIVisibility()
        }

        if appStore.isFullscreenMode { updateWindowMode(isFullscreen: true) }
    }

    private func runHeadlessModeIfRequested() -> Bool {
        let parsed = LaunchNextCLIArguments.parse()
        guard parsed.mode != .gui else { return false }

        let needsEndpoint = requiresCLIEndpoint(parsed)
        if needsEndpoint && !appStore.developmentEnableCLICode {
            fputs("Command line interface is disabled.\n", stderr)
            fputs("Make sure \"Command line interface\" is ON in General settings.\n", stderr)
            isTerminating = true
            NSApp.terminate(nil)
            return true
        }

        let context: LaunchNextCLIContext
        var socketPathForEndpoint: String?
        if needsEndpoint {
            guard let socketPath = LaunchNextCLIIPCConfig.socketPath() else {
                fputs("Failed to resolve LaunchNext CLI socket path.\n", stderr)
                isTerminating = true
                NSApp.terminate(nil)
                return true
            }
            socketPathForEndpoint = socketPath
            context = LaunchNextCLIContext(executeRemoteCommand: { request in
                LaunchNextCLIIPCClient.execute(request: request, socketPath: socketPath)
            })
        } else {
            context = LaunchNextCLIContext()
        }

        isHeadlessCLIRuntime = true

        if parsed.mode == .tui {
            isHeadlessTUIRuntime = true
            cliEndpointSocketPath = socketPathForEndpoint
            startCLIEndpointMonitorIfNeeded()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                _ = LaunchNextCLI.run(parsed: parsed, context: context)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.stopCLIEndpointMonitor()
                    self.isTerminating = true
                    NSApp.terminate(nil)
                }
            }
            return true
        }

        _ = LaunchNextCLI.run(parsed: parsed, context: context)
        isTerminating = true
        NSApp.terminate(nil)
        return true
    }

    private func startCLIEndpointMonitorIfNeeded() {
        guard isHeadlessTUIRuntime else { return }
        guard let socketPath = cliEndpointSocketPath else { return }

        stopCLIEndpointMonitor()

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.ancientkira.badlauncher.cli.endpoint-monitor"))
        var failureCount = 0
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.isHeadlessTUIRuntime, !self.isTerminating else { return }

            let pingResult = LaunchNextCLIIPCClient.execute(
                request: LaunchNextCLIRequest(command: "ping"),
                socketPath: socketPath
            )

            switch pingResult {
            case .success:
                failureCount = 0
            case .failure:
                failureCount += 1
            }

            if failureCount >= 2 {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.isHeadlessTUIRuntime, !self.isTerminating else { return }
                    fputs("LaunchNext GUI disconnected. Exiting TUI process.\n", stderr)
                    self.isTerminating = true
                    NSApp.terminate(nil)
                }
            }
        }
        cliEndpointMonitorTimer = timer
        timer.resume()
    }

    private func stopCLIEndpointMonitor() {
        cliEndpointMonitorTimer?.cancel()
        cliEndpointMonitorTimer = nil
    }

    private func requiresCLIEndpoint(_ parsed: LaunchNextCLIArguments) -> Bool {
        if parsed.mode == .tui {
            return true
        }
        if parsed.mode == .cli {
            return parsed.command == "list" || parsed.command == "snapshot" || parsed.command == "search" || parsed.command == "create-folder" || parsed.command == "move"
        }
        return false
    }

    private func buildCLISnapshotJSON() -> String? {
        let columns = max(appStore.gridColumnsPerPage, 1)
        let rows = max(appStore.gridRowsPerPage, 1)
        let itemsPerPage = max(columns * rows, 1)
        let totalItems = appStore.items.count
        let totalPages = max(1, (totalItems + itemsPerPage - 1) / itemsPerPage)

        var itemEntries: [[String: Any]] = []
        itemEntries.reserveCapacity(totalItems)

        for (index, item) in appStore.items.enumerated() {
            var payload: [String: Any] = [
                "globalIndex": index,
                "pageIndex": index / itemsPerPage,
                "position": index % itemsPerPage
            ]

            switch item {
            case .app(let app):
                payload["kind"] = "app"
                payload["name"] = app.name
                payload["path"] = app.url.path
            case .folder(let folder):
                payload["kind"] = "folder"
                payload["id"] = folder.id
                payload["name"] = folder.name
                payload["apps"] = folder.apps.enumerated().map { (appIndex, app) in
                    [
                        "index": appIndex,
                        "name": app.name,
                        "path": app.url.path
                    ]
                }
            case .empty(let token):
                payload["kind"] = "empty"
                payload["token"] = token
            case .missingApp(let placeholder):
                payload["kind"] = "missingApp"
                payload["name"] = placeholder.displayName
                payload["path"] = placeholder.bundlePath
                if let source = placeholder.removableSource {
                    payload["removableSource"] = source
                }
            }

            itemEntries.append(payload)
        }

        let root: [String: Any] = [
            "snapshotType": "launchNext.layout",
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "layout": [
                "columnsPerPage": columns,
                "rowsPerPage": rows,
                "itemsPerPage": itemsPerPage,
                "currentPage": appStore.currentPage,
                "totalItems": totalItems,
                "totalPages": totalPages,
                "fullscreenMode": appStore.isFullscreenMode
            ],
            "hiddenAppPaths": appStore.hiddenAppPaths.sorted(),
            "items": itemEntries
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func configureModelLayerIfNeeded() {
        if modelContainer == nil {
            modelContainer = makePreferredModelContainer() ?? makeFallbackModelContainer()
        }

        guard !didConfigureModelContext, let container = modelContainer else { return }
        appStore.configure(modelContext: container.mainContext)
        didConfigureModelContext = true
    }

    private func makePreferredModelContainer() -> ModelContainer? {
        do {
            let fm = FileManager.default
            let appSupport = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let storeDir = appSupport.appendingPathComponent("LaunchNext", isDirectory: true)
            if !fm.fileExists(atPath: storeDir.path) {
                try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
            }
            let storeURL = storeDir.appendingPathComponent("Data.store")
            let configuration = ModelConfiguration(url: storeURL)
            return try ModelContainer(for: TopItemData.self, PageEntryData.self, configurations: configuration)
        } catch {
            return nil
        }
    }

    private func makeFallbackModelContainer() -> ModelContainer? {
        try? ModelContainer(for: TopItemData.self, PageEntryData.self)
    }

    private func bindCLICodePreference() {
        appStore.$developmentEnableCLICode
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                self?.updateCLIIPCServer(enabled: enabled)
            }
            .store(in: &cancellables)
    }

    private func bindHotCornerPreference() {
        Publishers.CombineLatest4(
            appStore.$hotCornerEnabled.removeDuplicates(),
            appStore.$hotCornerPosition.removeDuplicates(),
            appStore.$hotCornerTriggerDelay.removeDuplicates(),
            appStore.$hotCornerHitboxSize.removeDuplicates()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] enabled, position, delay, hitboxSize in
            self?.updateHotCornerMonitor(
                enabled: enabled,
                position: position,
                triggerDelay: delay,
                hitboxSize: hitboxSize
            )
        }
        .store(in: &cancellables)
    }

    private func bindGesturePreference() {
        // Experimental gesture settings are funneled through one Combine pipeline
        // so the monitor can be rebuilt from a single source of truth.
        // If gesture support is removed later, delete this binder together with
        // updateGestureMonitor()/handleGestureTrigger() and the Gesture folder.
        Publishers.CombineLatest(
            Publishers.CombineLatest4(
                appStore.$gestureEnabled.removeDuplicates(),
                appStore.$gestureCloseOnPinchOut.removeDuplicates(),
                appStore.$gestureTapAction.removeDuplicates(),
                appStore.$gestureFingerCount.removeDuplicates()
            ),
            Publishers.CombineLatest(
                appStore.$gestureDeviceSelectionMode.removeDuplicates(),
                appStore.$gestureSelectedDeviceIDs.removeDuplicates()
            )
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] combined, deviceSelection in
            let (enabled, closeOnPinchOut, tapAction, fingerCount) = combined
            let (deviceSelectionMode, selectedDeviceIDs) = deviceSelection
            self?.updateGestureMonitor(
                enabled: enabled,
                closeOnPinchOut: closeOnPinchOut,
                tapAction: tapAction,
                fingerCount: fingerCount,
                deviceSelectionMode: deviceSelectionMode,
                selectedDeviceIDs: selectedDeviceIDs
            )
        }
        .store(in: &cancellables)
    }

    // Rebuilds the experimental gesture listener after sleep/wake.
    // The low-level multitouch listener can become stale after wake even when
    // its local "isListening" flag still looks healthy. If gesture support is
    // removed later, delete this binder together with schedule/cancel helpers.
    private func bindGestureWakeRecovery() {
        let center = NSWorkspace.shared.notificationCenter

        center.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.cancelGestureWakeRecovery()
            }
            .store(in: &cancellables)

        center.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleGestureWakeRecovery()
            }
            .store(in: &cancellables)

        center.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self else { return }
                if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    return
                }
                self.autoHideIfNeeded()
            }
            .store(in: &cancellables)
    }

    private func scheduleGestureWakeRecovery() {
        guard appStore.gestureEnabled || appStore.gestureTapAction != .off else { return }
        guard !isTerminating else { return }

        cancelGestureWakeRecovery()

        // Rebuild twice: once after the initial wake settles, then again as a
        // fallback for longer sleep/wake paths where the trackpad comes back
        // later than NSWorkspaceDidWakeNotification.
        for delay in [0.8, 2.0] {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard !self.isTerminating else { return }
                guard self.appStore.gestureEnabled || self.appStore.gestureTapAction != .off else { return }
                self.appStore.refreshGestureDeviceInventory()
                self.gestureMonitor?.restart()
            }
            gestureWakeRecoveryWorkItems.append(workItem)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }
    }

    private func cancelGestureWakeRecovery() {
        gestureWakeRecoveryWorkItems.forEach { $0.cancel() }
        gestureWakeRecoveryWorkItems.removeAll()
    }

    private func updateHotCornerMonitor(enabled: Bool,
                                        position: AppStore.HotCornerPosition,
                                        triggerDelay: Double,
                                        hitboxSize: Double) {
        let configuration = HotCornerMonitor.Configuration(
            isEnabled: enabled,
            position: position,
            triggerDelay: triggerDelay,
            hitboxSize: CGFloat(hitboxSize)
        )

        if hotCornerMonitor == nil {
            hotCornerMonitor = HotCornerMonitor(configuration: configuration) { [weak self] in
                DispatchQueue.main.async {
                    self?.handleHotCornerTrigger()
                }
            }
        }

        hotCornerMonitor?.update(configuration: configuration)
    }

    private func handleHotCornerTrigger() {
        guard !isTerminating else { return }
        guard !appStore.isSetting else { return }
        guard !isPerformingExternalSystemDrag else { return }
        guard !isAnimatingWindow else { return }

        if windowIsVisible {
            guard appStore.hotCornerToggleWhenOpen else { return }
            hideWindow()
            return
        }

        showWindow()
    }

    // Bridges Settings state into the experimental gesture monitor.
    // If gesture support needs to be removed later, this is one of the main seams:
    // delete LaunchNext/Gesture/, remove the Gesture settings/AppStore fields,
    // then remove this method together with bindGesturePreference().
    private func updateGestureMonitor(enabled: Bool,
                                      closeOnPinchOut: Bool,
                                      tapAction: AppStore.GestureTapAction,
                                      fingerCount: AppStore.GestureFingerCount,
                                      deviceSelectionMode: GestureDeviceSelectionMode,
                                      selectedDeviceIDs: [String]) {
        let configuration = GestureMonitor.Configuration(
            isEnabled: enabled || tapAction != .off,
            closeOnPinchOutEnabled: closeOnPinchOut,
            tapEnabled: tapAction != .off,
            tapTogglesWindow: tapAction == .toggle,
            deviceSelectionMode: deviceSelectionMode,
            selectedDeviceIDs: selectedDeviceIDs,
            requiredFingerCount: fingerCount.rawValue,
            minimumOpenParticipatingFingerCount: fingerCount.minimumOpenParticipatingFingerCount
        )

        if gestureMonitor == nil {
            gestureMonitor = GestureMonitor(configuration: configuration) { [weak self] action in
                DispatchQueue.main.async {
                    self?.handleGestureTrigger(action: action)
                }
            }
        }

        gestureMonitor?.update(configuration: configuration)
    }

    // Maps recognized gesture actions onto the existing window flow.
    // Keeping the behavior translation here avoids spreading experimental gesture
    // branches into showWindow()/hideWindow() and makes later rollback simple:
    // remove this handler and the gesture monitor callback wiring.
    private func handleGestureTrigger(action: GestureTriggerAction) {
        guard !isTerminating else { return }
        guard !isPerformingExternalSystemDrag else { return }
        guard !isAnimatingWindow else { return }

        switch action {
        case .open:
            guard !windowIsVisible else { return }
            showWindow()
        case .close:
            guard windowIsVisible else { return }
            hideWindow()
        case .toggle:
            if windowIsVisible {
                hideWindow()
            } else {
                showWindow()
            }
        }
    }

    private func updateCLIIPCServer(enabled: Bool) {
        if !enabled {
            cliIPCServer?.stop()
            return
        }
        guard let socketPath = LaunchNextCLIIPCConfig.socketPath() else { return }

        if cliIPCServer == nil {
            cliIPCServer = LaunchNextCLIIPCServer(socketPath: socketPath) { [weak self] command, arguments in
                guard let self else { return .failure("LaunchNext GUI is unavailable.") }
                return self.handleCLIIPCCommand(command, arguments: arguments)
            }
        }

        do {
            try cliIPCServer?.start()
        } catch {
            NSLog("LaunchNext: Failed to start CLI IPC server: \(error.localizedDescription)")
        }
    }

    private func handleCLIIPCCommand(_ command: String, arguments: [String: String]) -> LaunchNextCLICommandResult {
        let normalized = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return runOnMainSync {
            switch normalized {
            case "ping":
                return .success("ok")
            case "list":
                return .success(self.buildCLIListOutput())
            case "snapshot":
                guard let snapshot = self.buildCLISnapshotJSON() else {
                    return .failure("Layout snapshot is unavailable.")
                }
                return .success(snapshot)
            case "search":
                return self.handleCLISearch(arguments)
            case "create-folder":
                return self.handleCLICreateFolder(arguments)
            case "move":
                return self.handleCLIMove(arguments)
            default:
                return .failure("Unsupported CLI command: \(command)")
            }
        }
    }

    private func handleCLISearch(_ arguments: [String: String]) -> LaunchNextCLICommandResult {
        let rawQuery = arguments["query"] ?? ""
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return .failure("Missing search query. Use --query <text>.")
        }

        let format = arguments["format"]?.lowercased() ?? "text"
        let wantsJSON = format == "json"
        let requestedLimit = Int(arguments["limit"] ?? "")
        let maxResults = min(max(requestedLimit ?? 50, 1), 500)

        func normalized(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        }

        let normalizedQuery = normalized(query)
        func matches(_ value: String) -> Bool {
            normalized(value).contains(normalizedQuery)
        }

        var rows: [[String: String]] = []
        rows.reserveCapacity(min(maxResults, 64))

        func appendRow(_ row: [String: String]) -> Bool {
            rows.append(row)
            return rows.count >= maxResults
        }

        searchLoop: for (globalIndex, item) in appStore.items.enumerated() {
            switch item {
            case .app(let app):
                if matches(app.name) || matches(app.url.path) {
                    let shouldStop = appendRow([
                        "kind": "app",
                        "name": app.name,
                        "path": app.url.path,
                        "location": "top-level",
                        "index": String(globalIndex)
                    ])
                    if shouldStop { break searchLoop }
                }
            case .folder(let folder):
                if matches(folder.name) {
                    let shouldStop = appendRow([
                        "kind": "folder",
                        "name": folder.name,
                        "folderID": folder.id,
                        "location": "top-level",
                        "index": String(globalIndex)
                    ])
                    if shouldStop { break searchLoop }
                }

                for (folderIndex, app) in folder.apps.enumerated() {
                    if matches(app.name) || matches(app.url.path) {
                        let shouldStop = appendRow([
                            "kind": "app",
                            "name": app.name,
                            "path": app.url.path,
                            "location": "folder",
                            "folderName": folder.name,
                            "folderID": folder.id,
                            "folderIndex": String(folderIndex)
                        ])
                        if shouldStop { break searchLoop }
                    }
                }
            case .missingApp(let placeholder):
                if matches(placeholder.displayName) || matches(placeholder.bundlePath) {
                    let shouldStop = appendRow([
                        "kind": "missingApp",
                        "name": placeholder.displayName,
                        "path": placeholder.bundlePath,
                        "location": "top-level",
                        "index": String(globalIndex)
                    ])
                    if shouldStop { break searchLoop }
                }
            case .empty:
                continue
            }
        }

        if wantsJSON {
            let payload: [String: Any] = [
                "query": query,
                "returned": rows.count,
                "limit": maxResults,
                "results": rows
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
                  let output = String(data: data, encoding: .utf8) else {
                return .failure("Failed to build search JSON output.")
            }
            return .success(output)
        }

        guard !rows.isEmpty else {
            return .success("No matches for \"\(query)\".")
        }

        var lines: [String] = []
        lines.reserveCapacity(rows.count * 4 + 2)
        lines.append("Search query: \"\(query)\"")
        lines.append("Returned \(rows.count) result(s).")
        for (offset, row) in rows.enumerated() {
            let kind = row["kind"] ?? "item"
            let name = row["name"] ?? "(unnamed)"
            lines.append("\(offset + 1). [\(kind)] \(name)")

            if let path = row["path"], !path.isEmpty {
                lines.append("   Path: \(path)")
            }

            if row["location"] == "folder" {
                let folderName = row["folderName"] ?? "(folder)"
                let folderID = row["folderID"] ?? "-"
                let folderIndex = row["folderIndex"] ?? "-"
                lines.append("   Location: folder \"\(folderName)\" (id: \(folderID), index: \(folderIndex))")
            } else {
                let index = row["index"] ?? "-"
                lines.append("   Location: top-level index \(index)")
            }
        }
        return .success(lines.joined(separator: "\n"))
    }

    private func handleCLICreateFolder(_ arguments: [String: String]) -> LaunchNextCLICommandResult {
        if appStore.isLayoutLocked {
            return .failure("Layout is locked. Disable layout lock before using create-folder.")
        }

        guard let rawPathsJSON = arguments["appPathsJSON"], !rawPathsJSON.isEmpty else {
            return .failure("Missing app paths. Use --path multiple times.")
        }
        guard let pathsData = rawPathsJSON.data(using: .utf8),
              let rawPaths = try? JSONDecoder().decode([String].self, from: pathsData) else {
            return .failure("Invalid appPathsJSON payload.")
        }

        var normalizedPaths: [String] = []
        normalizedPaths.reserveCapacity(rawPaths.count)
        var seenPaths = Set<String>()
        for rawPath in rawPaths {
            let normalized = normalizedCLIPath(rawPath)
            if seenPaths.insert(normalized).inserted {
                normalizedPaths.append(normalized)
            }
        }
        if normalizedPaths.count < 2 {
            return .failure("create-folder needs at least two unique app paths.")
        }

        let dryRun = arguments["dryRun"] == "true"
        let destinationIndex: Int? = {
            guard let raw = arguments["destinationIndex"], !raw.isEmpty else { return nil }
            return Int(raw)
        }()
        if arguments["destinationIndex"] != nil, destinationIndex == nil {
            return .failure("Invalid destinationIndex.")
        }
        if let destinationIndex, destinationIndex < 0 {
            return .failure("destinationIndex must be non-negative.")
        }

        let folderName: String? = {
            guard let raw = arguments["folderName"] else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()

        var selectedApps: [AppInfo] = []
        var selectedItems: [[String: Any]] = []
        selectedApps.reserveCapacity(normalizedPaths.count)
        selectedItems.reserveCapacity(normalizedPaths.count)

        for path in normalizedPaths {
            if let topRef = topLevelAppReference(path: path) {
                selectedApps.append(topRef.app)
                selectedItems.append([
                    "name": topRef.app.name,
                    "path": path,
                    "index": topRef.index
                ])
                continue
            }

            if let folderRef = anyFolderAppReference(path: path) {
                return .failure("create-folder only supports top-level apps right now. App is inside folderID \(folderRef.folderID): \(path)")
            }

            return .failure("App is not found at top level: \(path)")
        }

        if dryRun {
            var extra: [String: Any] = [
                "folderName": folderName ?? "Untitled",
                "appCount": selectedApps.count,
                "apps": selectedItems
            ]
            if let destinationIndex {
                extra["destinationIndex"] = destinationIndex
            }
            return .success(buildCLICreateFolderJSON(
                ok: true,
                applied: false,
                dryRun: true,
                summary: "Dry run: create-folder",
                extra: extra
            ))
        }

        let createdFolder = appStore.createFolder(with: selectedApps, name: folderName ?? "Untitled", insertAt: destinationIndex)
        var extra: [String: Any] = [
            "folderID": createdFolder.id,
            "folderName": createdFolder.name,
            "appCount": selectedApps.count,
            "apps": selectedItems
        ]
        if let destinationIndex {
            extra["destinationIndex"] = destinationIndex
        }
        return .success(buildCLICreateFolderJSON(
            ok: true,
            applied: true,
            dryRun: false,
            summary: "Created folder from top-level apps.",
            extra: extra
        ))
    }

    private func handleCLIMove(_ arguments: [String: String]) -> LaunchNextCLICommandResult {
        if appStore.isLayoutLocked {
            return .failure("Layout is locked. Disable layout lock before using move.")
        }

        guard let requestedSourceType = arguments["sourceType"],
              let destinationType = arguments["destinationType"] else {
            return .failure("Invalid move request: missing sourceType or destinationType.")
        }
        guard requestedSourceType == "normal-app" || requestedSourceType == "folder-app" else {
            return .failure("Unsupported sourceType: \(requestedSourceType)")
        }

        let dryRun = arguments["dryRun"] == "true"
        var resolvedArguments = arguments

        // Resolve app source location from path so callers do not need to know whether it is top-level or inside a folder.
        if let rawPath = arguments["sourcePath"] {
            let normalizedPath = normalizedCLIPath(rawPath)
            resolvedArguments["sourcePath"] = normalizedPath

            if let source = topLevelAppReference(path: normalizedPath) {
                if requestedSourceType == "folder-app",
                   let expectedFolderID = arguments["sourceFolderID"],
                   !expectedFolderID.isEmpty {
                    return .failure("sourcePath does not belong to sourceFolderID \(expectedFolderID).")
                }
                resolvedArguments["sourceType"] = "normal-app"
                resolvedArguments.removeValue(forKey: "sourceFolderID")
                resolvedArguments["resolvedSourceIndex"] = String(source.index)
            } else if let source = anyFolderAppReference(path: normalizedPath) {
                if requestedSourceType == "folder-app",
                   let expectedFolderID = arguments["sourceFolderID"],
                   !expectedFolderID.isEmpty,
                   expectedFolderID != source.folderID {
                    return .failure("sourcePath belongs to folderID \(source.folderID), not \(expectedFolderID).")
                }
                resolvedArguments["sourceType"] = "folder-app"
                resolvedArguments["sourceFolderID"] = source.folderID
                resolvedArguments["resolvedSourceIndex"] = String(source.index)
            } else {
                return .failure("Source app is not found: \(normalizedPath)")
            }
        }

        guard let sourceType = resolvedArguments["sourceType"] else {
            return .failure("Invalid move request: sourceType resolution failed.")
        }

        switch (sourceType, destinationType) {
        case ("normal-app", "normal-index"):
            return moveNormalAppToNormalIndex(resolvedArguments, dryRun: dryRun)
        case ("folder-app", "normal-index"):
            return moveFolderAppToNormalIndex(resolvedArguments, dryRun: dryRun)
        case ("normal-app", "folder-append"):
            return moveNormalAppToFolderAppend(resolvedArguments, dryRun: dryRun)
        case ("folder-app", "folder-append"):
            return moveFolderAppToFolderAppend(resolvedArguments, dryRun: dryRun)
        case ("folder-app", "folder-index"):
            return moveFolderAppToFolderIndex(resolvedArguments, dryRun: dryRun)
        default:
            return .failure("Unsupported move combination: \(sourceType) -> \(destinationType)")
        }
    }

    private func moveNormalAppToNormalIndex(_ arguments: [String: String], dryRun: Bool) -> LaunchNextCLICommandResult {
        guard let sourcePathRaw = arguments["sourcePath"] else {
            return .failure("Missing sourcePath.")
        }
        guard let rawDestination = arguments["destinationIndex"], let destinationIndex = Int(rawDestination), destinationIndex >= 0 else {
            return .failure("Invalid destinationIndex.")
        }

        let sourcePath = normalizedCLIPath(sourcePathRaw)
        guard let source = topLevelAppReference(path: sourcePath) else {
            return .failure("Source normal-app is not found at top level.")
        }

        if dryRun {
            return .success(buildCLIMoveJSON(
                ok: true,
                applied: false,
                dryRun: true,
                summary: "Dry run: normal-app -> normal-index",
                extra: [
                    "sourceType": "normal-app",
                    "sourcePath": sourcePath,
                    "sourceIndex": source.index,
                    "destinationType": "normal-index",
                    "destinationIndex": destinationIndex
                ]
            ))
        }

        appStore.moveItemAcrossPagesWithCascade(item: .app(source.app), to: destinationIndex)
        return .success(buildCLIMoveJSON(
            ok: true,
            applied: true,
            dryRun: false,
            summary: "Moved normal-app to normal-index.",
            extra: [
                "sourceType": "normal-app",
                "sourcePath": sourcePath,
                "destinationType": "normal-index",
                "destinationIndex": destinationIndex
            ]
        ))
    }

    private func moveFolderAppToNormalIndex(_ arguments: [String: String], dryRun: Bool) -> LaunchNextCLICommandResult {
        guard let sourceFolderID = arguments["sourceFolderID"], !sourceFolderID.isEmpty else {
            return .failure("Missing sourceFolderID.")
        }
        guard let sourcePathRaw = arguments["sourcePath"] else {
            return .failure("Missing sourcePath.")
        }
        guard let rawDestination = arguments["destinationIndex"], let destinationIndex = Int(rawDestination), destinationIndex >= 0 else {
            return .failure("Invalid destinationIndex.")
        }

        let sourcePath = normalizedCLIPath(sourcePathRaw)
        guard let folderRef = folderReference(id: sourceFolderID) else {
            return .failure("Source folder is not found.")
        }
        guard let folderAppRef = folderAppReference(folder: folderRef.folder, path: sourcePath) else {
            return .failure("Source folder-app is not found.")
        }

        if dryRun {
            return .success(buildCLIMoveJSON(
                ok: true,
                applied: false,
                dryRun: true,
                summary: "Dry run: folder-app -> normal-index",
                extra: [
                    "sourceType": "folder-app",
                    "sourcePath": sourcePath,
                    "sourceFolderID": sourceFolderID,
                    "sourceFolderIndex": folderAppRef.index,
                    "destinationType": "normal-index",
                    "destinationIndex": destinationIndex
                ]
            ))
        }

        appStore.removeAppFromFolder(folderAppRef.app, folder: folderRef.folder)
        guard let topRef = topLevelAppReference(path: sourcePath) else {
            return .failure("Move failed: app did not appear at top level after folder removal.")
        }
        appStore.moveItemAcrossPagesWithCascade(item: .app(topRef.app), to: destinationIndex)

        return .success(buildCLIMoveJSON(
            ok: true,
            applied: true,
            dryRun: false,
            summary: "Moved folder-app to normal-index.",
            extra: [
                "sourceType": "folder-app",
                "sourcePath": sourcePath,
                "sourceFolderID": sourceFolderID,
                "destinationType": "normal-index",
                "destinationIndex": destinationIndex
            ]
        ))
    }

    private func moveNormalAppToFolderAppend(_ arguments: [String: String], dryRun: Bool) -> LaunchNextCLICommandResult {
        guard let sourcePathRaw = arguments["sourcePath"] else {
            return .failure("Missing sourcePath.")
        }
        guard let destinationFolderID = arguments["destinationFolderID"], !destinationFolderID.isEmpty else {
            return .failure("Missing destinationFolderID.")
        }

        let sourcePath = normalizedCLIPath(sourcePathRaw)
        guard let source = topLevelAppReference(path: sourcePath) else {
            return .failure("Source normal-app is not found at top level.")
        }
        guard let destinationFolder = folderReference(id: destinationFolderID)?.folder else {
            return .failure("Destination folder is not found.")
        }

        if dryRun {
            return .success(buildCLIMoveJSON(
                ok: true,
                applied: false,
                dryRun: true,
                summary: "Dry run: normal-app -> folder-append",
                extra: [
                    "sourceType": "normal-app",
                    "sourcePath": sourcePath,
                    "sourceIndex": source.index,
                    "destinationType": "folder-append",
                    "destinationFolderID": destinationFolderID,
                    "destinationFolderAppCount": destinationFolder.apps.count
                ]
            ))
        }

        appStore.addAppToFolder(source.app, folder: destinationFolder)
        return .success(buildCLIMoveJSON(
            ok: true,
            applied: true,
            dryRun: false,
            summary: "Moved normal-app into folder (append).",
            extra: [
                "sourceType": "normal-app",
                "sourcePath": sourcePath,
                "destinationType": "folder-append",
                "destinationFolderID": destinationFolderID
            ]
        ))
    }

    private func moveFolderAppToFolderAppend(_ arguments: [String: String], dryRun: Bool) -> LaunchNextCLICommandResult {
        guard let sourceFolderID = arguments["sourceFolderID"], !sourceFolderID.isEmpty else {
            return .failure("Missing sourceFolderID.")
        }
        guard let sourcePathRaw = arguments["sourcePath"] else {
            return .failure("Missing sourcePath.")
        }
        guard let destinationFolderID = arguments["destinationFolderID"], !destinationFolderID.isEmpty else {
            return .failure("Missing destinationFolderID.")
        }

        let sourcePath = normalizedCLIPath(sourcePathRaw)
        guard let sourceFolder = folderReference(id: sourceFolderID)?.folder else {
            return .failure("Source folder is not found.")
        }
        guard let sourceApp = folderAppReference(folder: sourceFolder, path: sourcePath)?.app else {
            return .failure("Source folder-app is not found.")
        }
        guard let destinationFolder = folderReference(id: destinationFolderID)?.folder else {
            return .failure("Destination folder is not found.")
        }

        if dryRun {
            return .success(buildCLIMoveJSON(
                ok: true,
                applied: false,
                dryRun: true,
                summary: "Dry run: folder-app -> folder-append",
                extra: [
                    "sourceType": "folder-app",
                    "sourcePath": sourcePath,
                    "sourceFolderID": sourceFolderID,
                    "destinationType": "folder-append",
                    "destinationFolderID": destinationFolderID
                ]
            ))
        }

        if sourceFolderID == destinationFolderID {
            let targetIndex = max(sourceFolder.apps.count - 1, 0)
            let reordered = reorderFolderApp(folderID: sourceFolderID, appPath: sourcePath, toIndex: targetIndex)
            if !reordered {
                return .failure("Move failed: unable to reorder folder app.")
            }
        } else {
            appStore.removeAppFromFolder(sourceApp, folder: sourceFolder)
            appStore.addAppToFolder(sourceApp, folder: destinationFolder)
        }

        return .success(buildCLIMoveJSON(
            ok: true,
            applied: true,
            dryRun: false,
            summary: "Moved folder-app into destination folder (append).",
            extra: [
                "sourceType": "folder-app",
                "sourcePath": sourcePath,
                "sourceFolderID": sourceFolderID,
                "destinationType": "folder-append",
                "destinationFolderID": destinationFolderID
            ]
        ))
    }

    private func moveFolderAppToFolderIndex(_ arguments: [String: String], dryRun: Bool) -> LaunchNextCLICommandResult {
        guard let sourceFolderID = arguments["sourceFolderID"], !sourceFolderID.isEmpty else {
            return .failure("Missing sourceFolderID.")
        }
        guard let sourcePathRaw = arguments["sourcePath"] else {
            return .failure("Missing sourcePath.")
        }
        guard let destinationFolderID = arguments["destinationFolderID"], !destinationFolderID.isEmpty else {
            return .failure("Missing destinationFolderID.")
        }
        guard let rawDestination = arguments["destinationIndex"], let destinationIndex = Int(rawDestination), destinationIndex >= 0 else {
            return .failure("Invalid destinationIndex.")
        }

        let sourcePath = normalizedCLIPath(sourcePathRaw)
        guard let sourceFolder = folderReference(id: sourceFolderID)?.folder else {
            return .failure("Source folder is not found.")
        }
        guard let sourceAppRef = folderAppReference(folder: sourceFolder, path: sourcePath) else {
            return .failure("Source folder-app is not found.")
        }
        guard let destinationFolder = folderReference(id: destinationFolderID)?.folder else {
            return .failure("Destination folder is not found.")
        }

        if dryRun {
            return .success(buildCLIMoveJSON(
                ok: true,
                applied: false,
                dryRun: true,
                summary: "Dry run: folder-app -> folder-index",
                extra: [
                    "sourceType": "folder-app",
                    "sourcePath": sourcePath,
                    "sourceFolderID": sourceFolderID,
                    "sourceFolderIndex": sourceAppRef.index,
                    "destinationType": "folder-index",
                    "destinationFolderID": destinationFolderID,
                    "destinationIndex": destinationIndex
                ]
            ))
        }

        if sourceFolderID == destinationFolderID {
            let reordered = reorderFolderApp(folderID: sourceFolderID, appPath: sourcePath, toIndex: destinationIndex)
            if !reordered {
                return .failure("Move failed: unable to reorder folder app.")
            }
        } else {
            appStore.removeAppFromFolder(sourceAppRef.app, folder: sourceFolder)
            appStore.addAppToFolder(sourceAppRef.app, folder: destinationFolder)

            let reordered = reorderFolderApp(folderID: destinationFolderID, appPath: sourcePath, toIndex: destinationIndex)
            if !reordered {
                return .failure("Move failed: unable to place app in destination folder index.")
            }
        }

        return .success(buildCLIMoveJSON(
            ok: true,
            applied: true,
            dryRun: false,
            summary: "Moved folder-app to folder-index.",
            extra: [
                "sourceType": "folder-app",
                "sourcePath": sourcePath,
                "sourceFolderID": sourceFolderID,
                "destinationType": "folder-index",
                "destinationFolderID": destinationFolderID,
                "destinationIndex": destinationIndex
            ]
        ))
    }

    private func normalizedCLIPath(_ raw: String) -> String {
        URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func topLevelAppReference(path normalizedPath: String) -> (index: Int, app: AppInfo)? {
        for (index, item) in appStore.items.enumerated() {
            guard case .app(let app) = item else { continue }
            if normalizedCLIPath(app.url.path) == normalizedPath {
                return (index, app)
            }
        }
        return nil
    }

    private func folderReference(id: String) -> (index: Int, folder: FolderInfo)? {
        guard let index = appStore.folders.firstIndex(where: { $0.id == id }) else { return nil }
        return (index, appStore.folders[index])
    }

    private func folderAppReference(folder: FolderInfo, path normalizedPath: String) -> (index: Int, app: AppInfo)? {
        for (index, app) in folder.apps.enumerated() {
            if normalizedCLIPath(app.url.path) == normalizedPath {
                return (index, app)
            }
        }
        return nil
    }

    private func anyFolderAppReference(path normalizedPath: String) -> (folderID: String, index: Int, app: AppInfo)? {
        for folder in appStore.folders {
            if let ref = folderAppReference(folder: folder, path: normalizedPath) {
                return (folder.id, ref.index, ref.app)
            }
        }
        return nil
    }

    private func reorderFolderApp(folderID: String, appPath normalizedPath: String, toIndex: Int) -> Bool {
        guard let folderIndex = appStore.folders.firstIndex(where: { $0.id == folderID }) else { return false }

        var folder = appStore.folders[folderIndex]
        guard let currentIndex = folder.apps.firstIndex(where: { normalizedCLIPath($0.url.path) == normalizedPath }) else {
            return false
        }
        let app = folder.apps.remove(at: currentIndex)
        let clamped = min(max(0, toIndex), folder.apps.count)
        folder.apps.insert(app, at: clamped)

        appStore.folders[folderIndex] = folder
        if appStore.openFolder?.id == folder.id {
            appStore.openFolder = folder
        }
        appStore.notifyFolderContentChanged(folder)
        return true
    }

    private func buildCLIMoveJSON(ok: Bool, applied: Bool, dryRun: Bool, summary: String, extra: [String: Any]) -> String {
        var payload: [String: Any] = [
            "ok": ok,
            "command": "move",
            "applied": applied,
            "dryRun": dryRun,
            "summary": summary
        ]
        payload["layout"] = [
            "totalItems": appStore.items.count,
            "totalFolders": appStore.folders.count,
            "currentPage": appStore.currentPage
        ]
        for (key, value) in extra {
            payload[key] = value
        }

        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"ok\":\(ok),\"command\":\"move\",\"summary\":\"\(summary)\"}"
        }
        return text
    }

    private func buildCLICreateFolderJSON(ok: Bool, applied: Bool, dryRun: Bool, summary: String, extra: [String: Any]) -> String {
        var payload: [String: Any] = [
            "ok": ok,
            "command": "create-folder",
            "applied": applied,
            "dryRun": dryRun,
            "summary": summary
        ]
        payload["layout"] = [
            "totalItems": appStore.items.count,
            "totalFolders": appStore.folders.count,
            "currentPage": appStore.currentPage
        ]
        for (key, value) in extra {
            payload[key] = value
        }

        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"ok\":\(ok),\"command\":\"create-folder\",\"summary\":\"\(summary)\"}"
        }
        return text
    }

    private func buildCLIListOutput() -> String {
        guard !appStore.apps.isEmpty else { return "No apps found." }

        var lines: [String] = []
        lines.reserveCapacity(appStore.apps.count * 2 + 1)
        for (index, app) in appStore.apps.enumerated() {
            lines.append("\(index + 1). \(app.name)")
            lines.append("   \(app.url.path)")
        }
        lines.append("Total: \(appStore.apps.count)")
        return lines.joined(separator: "\n")
    }

    private func runOnMainSync<T>(_ work: @escaping () -> T) -> T {
        if Thread.isMainThread {
            return work()
        }
        return DispatchQueue.main.sync(execute: work)
    }

    // MARK: - Global Hotkey

    func updateGlobalHotKey(configuration: AppStore.HotKeyConfiguration?) {
        unregisterGlobalHotKey()
        guard let configuration else { return }
        registerGlobalHotKey(configuration)
    }

    // func updateAIOverlayHotKey(configuration: AppStore.HotKeyConfiguration?) {
    //     unregisterAIOverlayHotKey()
    //     guard let configuration, appStore.isAIEnabled else { return }
    //     registerAIOverlayHotKey(configuration)
    // }

    private func registerGlobalHotKey(_ configuration: AppStore.HotKeyConfiguration) {
        ensureHotKeyEventHandler()
        let hotKeyID = EventHotKeyID(signature: launchpadHotKeySignature, id: 1)
        let status = RegisterEventHotKey(configuration.keyCodeUInt32,
                                         configuration.carbonModifierFlags,
                                         hotKeyID,
                                         GetEventDispatcherTarget(),
                                         0,
                                         &hotKeyRef)
        if status != noErr {
            NSLog("LaunchNext: Failed to register launchpad hotkey (status %d)", status)
            hotKeyRef = nil
        }
    }

    // private func registerAIOverlayHotKey(_ configuration: AppStore.HotKeyConfiguration) {
    //     ensureHotKeyEventHandler()
    //     var hotKeyID = EventHotKeyID(signature: aiOverlayHotKeySignature, id: 1)
    //     let status = RegisterEventHotKey(configuration.keyCodeUInt32,
    //                                      configuration.carbonModifierFlags,
    //                                      hotKeyID,
    //                                      GetEventDispatcherTarget(),
    //                                      0,
    //                                      &aiHotKeyRef)
    //     if status != noErr {
    //         NSLog("LaunchNext: Failed to register AI overlay hotkey (status %d)", status)
    //         aiHotKeyRef = nil
    //     }
    // }

    private func unregisterGlobalHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        cleanUpHotKeyEventHandlerIfNeeded()
    }

    // private func unregisterAIOverlayHotKey() {
    //     if let aiHotKeyRef {
    //         UnregisterEventHotKey(aiHotKeyRef)
    //         self.aiHotKeyRef = nil
    //     }
    //     cleanUpHotKeyEventHandlerIfNeeded()
    // }

    private func cleanUpHotKeyEventHandlerIfNeeded() {
        // if hotKeyRef == nil && aiHotKeyRef == nil, let handler = hotKeyEventHandler {
        if hotKeyRef == nil, let handler = hotKeyEventHandler {
            RemoveEventHandler(handler)
            hotKeyEventHandler = nil
        }
    }

    private func ensureHotKeyEventHandler() {
        guard hotKeyEventHandler == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetEventDispatcherTarget(), hotKeyEventCallback, 1, &eventType, UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()), &hotKeyEventHandler)
        if status != noErr {
            NSLog("LaunchNext: Failed to install hotkey handler (status %d)", status)
        }
    }

    fileprivate func handleHotKeyEvent(signature: OSType, id: UInt32) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch (signature, id) {
            case (self.launchpadHotKeySignature, 1):
                self.toggleWindow()
            // case (self.aiOverlayHotKeySignature, 1):
            //     self.appStore.toggleAIOverlayPreview()
            default:
                break
            }
        }
    }

    private func setupWindow(showImmediately: Bool = true) {
        guard let screen = NSScreen.main else { return }
        let rect = calculateContentRect(for: screen)
        
        let initialMask: NSWindow.StyleMask = (!appStore.isFullscreenMode && appStore.windowedAllowResize)
            ? [.borderless, .fullSizeContentView, .resizable]
            : [.borderless, .fullSizeContentView]
        let borderlessWindow = BorderlessWindow(contentRect: rect, styleMask: initialMask, backing: .buffered, defer: false)
        borderlessWindow.shouldAllowTopBarDrag = { [weak self] in
            guard let self else { return false }
            return !self.appStore.isFullscreenMode
                && self.appStore.windowedAllowDrag
                && self.appStore.openFolder == nil
                && !self.appStore.isSetting
                && !self.appStore.shouldShowOnboarding
        }
        window = borderlessWindow
        window?.delegate = self
        window?.isMovable = !appStore.isFullscreenMode && appStore.windowedAllowDrag
        window?.isMovableByWindowBackground = false
        window?.level = .floating
        window?.collectionBehavior = [.transient, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        window?.isOpaque = false
        window?.backgroundColor = .clear
        window?.contentAspectRatio = NSSize(width: 4, height: 3)
        if let window { updateMinimumWindowSize(window, for: screen) }
        
        configureModelLayerIfNeeded()
        if let container = modelContainer {
            window?.contentView = NSHostingView(rootView: LaunchpadView(appStore: appStore).modelContainer(container))
        } else {
            window?.contentView = NSHostingView(rootView: LaunchpadView(appStore: appStore))
        }
        
        applyCornerRadius()
        window?.alphaValue = 0
        window?.contentView?.alphaValue = 0
        windowIsVisible = false

        // 初始化完成后执行首个淡入
        if showImmediately {
            showWindow()
        }

        // 背景点击关闭逻辑改为 SwiftUI 内部实现，避免与输入控件冲突
    }

    private func bindAppearancePreference() {
        Publishers.CombineLatest3(appStore.$isFullscreenMode, appStore.$appearancePreference, appStore.$windowedAppearancePreference)
            .receive(on: RunLoop.main)
            .sink { [weak self] isFullscreen, fullPref, winPref in
                let effective = isFullscreen ? fullPref : winPref
                DispatchQueue.main.async {
                    self?.applyAppearancePreference(effective)
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest3(appStore.$isFullscreenMode, appStore.$windowedAllowDrag, appStore.$windowedAllowResize)
            .receive(on: RunLoop.main)
            .sink { [weak self] isFullscreen, allowDrag, allowResize in
                guard let self, let window = self.window else { return }
                window.isMovable = !isFullscreen && allowDrag
                window.isMovableByWindowBackground = false
                if !isFullscreen && allowResize {
                    window.styleMask.insert(.resizable)
                } else {
                    window.styleMask.remove(.resizable)
                }
            }
            .store(in: &cancellables)

        appStore.$isSetting
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] isSetting in
                guard let self, let window = self.window else { return }
                if isSetting {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        guard let self else { return }
                        self.applyAppearancePreference(self.appStore.effectiveAppearancePreference)
                    }
                    return
                }
                guard !self.appStore.isFullscreenMode else { return }
                // Re-apply the authoritative windowed frame right after the Settings sheet finishes dismissing
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self, !self.appStore.isSetting, !self.appStore.isFullscreenMode else { return }
                    let screen = window.screen ?? self.getCurrentActiveScreen() ?? NSScreen.main!
                    let target = self.calculateContentRect(for: screen)
                    self.isSnappingWindowCenter = true
                    window.setFrame(target, display: true, animate: false)
                    self.isSnappingWindowCenter = false
                }
            }
            .store(in: &cancellables)
    }

    

    private func bindControllerPreference() {
        appStore.$gameControllerEnabled
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { enabled in
                if enabled {
                    ControllerInputManager.shared.start()
                } else {
                    ControllerInputManager.shared.stop()
                }
            }
            .store(in: &cancellables)
    }

    private func bindControllerMenuToggle() {
        ControllerInputManager.shared.commands
            .receive(on: RunLoop.main)
            .sink { [weak self] command in
                guard let self else { return }
                guard case .menu = command else { return }
                guard self.appStore.gameControllerEnabled else { return }

                if self.appStore.gameControllerMenuTogglesLaunchpad {
                    self.toggleWindow()
                } else if self.windowIsVisible {
                    self.hideWindow()
                }
            }
            .store(in: &cancellables)
    }

    private func bindSystemUIVisibility() {
        Publishers.CombineLatest4(
            appStore.$hideDock.removeDuplicates(),
            appStore.$hideMenuBar.removeDuplicates(),
            appStore.$isFullscreenMode.removeDuplicates(),
            appStore.$openFolder.map { $0 != nil }.removeDuplicates()
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _, _ in
                self?.updateSystemUIVisibility()
            }
            .store(in: &cancellables)
    }

    func updateSystemUIVisibility() {
        let isFolderOpen = appStore.openFolder != nil
        let shouldSlideHideDock = (appStore.hideDock || (isFolderOpen && appStore.isFullscreenMode)) && windowIsVisible
        let shouldHideMenuBar = appStore.hideMenuBar && appStore.isFullscreenMode && windowIsVisible && activeModalDialogCount == 0
        var options: NSApplication.PresentationOptions = []
        if shouldSlideHideDock {
            // Slides the macOS Dock smoothly downward when a folder opens (or hideDock is on),
            // and slides it smoothly back up when the folder closes.
            options.insert(.autoHideDock)
        }
        if options != NSApp.presentationOptions {
            NSApp.presentationOptions = options
        }
        if !isAnimatingWindow {
            MenuBarAlphaController.shared.setAlpha(shouldHideMenuBar ? 0.0 : 1.0)
        }
        updateWindowLevelForSystemUI()
    }

    private func updateWindowLevelForSystemUI() {
        guard let window else { return }
        // Keep the main Launchpad window just below the Dock (level 19 vs Dock 20)
        // so the Dock stays visible on normal Launchpad and slides down natively for folders.
        let targetLevel: NSWindow.Level = (appStore.isFullscreenMode && windowIsVisible && activeModalDialogCount == 0)
            ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
            : .floating
        if window.level != targetLevel {
            window.level = targetLevel
        }
    }

    /// AppKit resets standalone modal panels to its modal level. Keep the
    /// launcher and its settings sheet below them without changing system UI
    /// visibility, then restore the level required by the current preferences.
    @discardableResult
    static func withModalDialog<Result>(_ present: () -> Result) -> Result {
        beginModalDialog()
        defer { endModalDialog() }
        return present()
    }

    static func beginModalDialog() {
        guard let delegate = shared else { return }
        delegate.activeModalDialogCount += 1
        delegate.updateWindowLevelForSystemUI()
    }

    static func endModalDialog() {
        guard let delegate = shared else { return }
        delegate.activeModalDialogCount = max(0, delegate.activeModalDialogCount - 1)
        delegate.updateWindowLevelForSystemUI()
    }

    private func wasLaunchedAsLoginItem() -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        guard event.eventID == kAEOpenApplication else { return false }
        guard let descriptor = event.paramDescriptor(forKeyword: keyAEPropData) else { return false }
        return descriptor.enumCodeValue == keyAELaunchedAsLogInItem
    }

    private func applyAppearancePreference(_ preference: AppearancePreference) {
        let appAppearance = preference.nsAppearance.flatMap { NSAppearance(named: $0) }
        // Theme applies to Windowed Mode's window color and Settings sheet; Fullscreen Launchpad always stays dark.
        window?.appearance = appStore.isFullscreenMode ? NSAppearance(named: .darkAqua) : appAppearance
        window?.attachedSheet?.appearance = appAppearance
        NSApp.appearance = appAppearance
    }

    func presentLaunchError(_ error: Error, for url: URL) { }
    
    func showWindow() {
        pendingShow = true
        pendingHide = false
        startPendingWindowTransition()
    }
    
    func hideWindow() {
        pendingHide = true
        pendingShow = false
        startPendingWindowTransition()
    }

    func openExternalURL(_ url: URL) {
        // LaunchNext uses a floating window, so opening a URL alone can leave the
        // settings sheet covering the browser. Follow the same handoff policy as
        // launching an app: dismiss LaunchNext, then let the target app activate.
        appStore.isSetting = false
        hideWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if !NSWorkspace.shared.open(url) {
                NSSound.beep()
            }
        }
    }

    func beginExternalSystemDragSession() {
        isPerformingExternalSystemDrag = true
    }

    func endExternalSystemDragSession() {
        guard isPerformingExternalSystemDrag else { return }
        isPerformingExternalSystemDrag = false
        guard windowIsVisible, !appStore.isSetting, let window else { return }
        guard !window.isKeyWindow && !window.isMainWindow else { return }
        hideWindow()
    }

    func toggleWindow() {
        if windowIsVisible {
            hideWindow()
        } else {
            showWindow()
        }
    }

    // MARK: - Quit with fade
    func quitWithFade() {
        guard !isTerminating else { NSApp.terminate(nil); return }
        isTerminating = true
        if let window = window {
            pendingShow = false
            pendingHide = false
            animateWindow(to: 0, resumePending: false) {
                window.orderOut(nil)
                window.alphaValue = 1
                window.contentView?.alphaValue = 1
                NSApp.terminate(nil)
            }
        } else {
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        quitWithFade()
        return .terminateLater
    }

    deinit {
        stopCLIEndpointMonitor()
        cliIPCServer?.stop()
        unregisterGlobalHotKey()
    }
    
    func updateWindowMode(isFullscreen: Bool) {
        guard let window = window else { return }
        let screen = getCurrentActiveScreen() ?? NSScreen.main!
        updateMinimumWindowSize(window, for: screen)
        window.isMovable = !isFullscreen && appStore.windowedAllowDrag
        window.isMovableByWindowBackground = false
        if isFullscreen || !appStore.windowedAllowResize {
            window.styleMask.remove(.resizable)
            if isFullscreen {
                window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            }
        } else {
            window.styleMask.insert(.resizable)
        }
        window.contentAspectRatio = isFullscreen ? NSSize(width: 0, height: 0) : NSSize(width: 4, height: 3)
        window.setFrame(isFullscreen ? screen.frame : calculateContentRect(for: screen), display: true)
        applyCornerRadius()
    }
    
    func updateWindowShadow() {
        guard let window else { return }
        let enabled = !appStore.isFullscreenMode && appStore.windowShadowEnabled
        if window.hasShadow != enabled { window.hasShadow = enabled }
    }

    private func applyCornerRadius() {
        updateWindowShadow()
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true
        contentView.layer?.cornerRadius = appStore.isFullscreenMode ? 0 : 26
        contentView.layer?.masksToBounds = true
    }
    
    private var customWindowedFrame: NSRect? {
        get {
            guard let raw = UserDefaults.standard.string(forKey: AppStore.windowedCustomFrameKey),
                  !raw.isEmpty else { return nil }
            let rect = NSRectFromString(raw)
            return rect.width > 0 && rect.height > 0 ? rect : nil
        }
        set {
            if let rect = newValue, rect.width > 0, rect.height > 0 {
                UserDefaults.standard.set(NSStringFromRect(rect), forKey: AppStore.windowedCustomFrameKey)
            } else {
                UserDefaults.standard.removeObject(forKey: AppStore.windowedCustomFrameKey)
            }
        }
    }
    private var isSnappingWindowCenter = false
    private var wasSnappedCenterX = false
    private var wasSnappedCenterY = false
    private lazy var siriFieldEditor: SiriGlowingFieldEditor = {
        let editor = SiriGlowingFieldEditor()
        editor.isFieldEditor = true
        return editor
    }()

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        guard sender === window, appStore.enableSiriAI else { return nil }
        return siriFieldEditor
    }

    func centerWindowedWindow() {
        guard let window else { return }
        let screen = window.screen ?? getCurrentActiveScreen() ?? NSScreen.main!
        let visible = screen.visibleFrame
        let currentSize = appStore.isFullscreenMode ? calculateContentRect(for: screen).size : window.frame.size
        let target = NSRect(
            x: round(visible.midX - currentSize.width / 2),
            y: round(visible.midY - currentSize.height / 2),
            width: currentSize.width,
            height: currentSize.height
        )
        customWindowedFrame = target
        if !appStore.isFullscreenMode {
            isSnappingWindowCenter = true
            window.setFrame(target, display: true, animate: false)
            isSnappingWindowCenter = false
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
    }

    func resetWindowedWindowSize() {
        guard let window else { return }
        let screen = window.screen ?? getCurrentActiveScreen() ?? NSScreen.main!
        let defaultRect = CompactWindowLayout.frame(
            in: screen.visibleFrame,
            minimum: minimumContentSize,
            maximumWidth: appStore.compactWindowMaxWidth,
            maximumHeight: appStore.compactWindowMaxHeight
        )
        var target = defaultRect
        if !appStore.isFullscreenMode {
            if appStore.windowedAllowDrag {
                let current = window.frame
                let vis = screen.visibleFrame
                let x = max(vis.minX, min(round(current.midX - defaultRect.width / 2), vis.maxX - defaultRect.width))
                let y = max(vis.minY, min(round(current.midY - defaultRect.height / 2), vis.maxY - defaultRect.height))
                target = NSRect(x: x, y: y, width: defaultRect.width, height: defaultRect.height)
            }
            customWindowedFrame = target
            isSnappingWindowCenter = true
            window.setFrame(target, display: true, animate: false)
            isSnappingWindowCenter = false
        } else {
            customWindowedFrame = nil
        }
    }

    private func calculateContentRect(for screen: NSScreen) -> NSRect {
        let defaultRect = CompactWindowLayout.frame(in: screen.visibleFrame, minimum: minimumContentSize,
                                                    maximumWidth: appStore.compactWindowMaxWidth,
                                                    maximumHeight: appStore.compactWindowMaxHeight)
        guard let saved = customWindowedFrame else {
            return defaultRect
        }
        let minSize = CompactWindowLayout.minimumSize(in: screen.visibleFrame, preferred: minimumContentSize)
        let maxSize = CompactWindowLayout.maximumSize(in: screen.visibleFrame,
                                                      maximumWidth: appStore.compactWindowMaxWidth,
                                                      maximumHeight: appStore.compactWindowMaxHeight)
        let w = max(minSize.width, min(saved.width, maxSize.width))
        let h = w * 3.0 / 4.0
        let vis = screen.visibleFrame
        let x = max(vis.minX, min(saved.origin.x, vis.maxX - w))
        let y = max(vis.minY, min(saved.origin.y, vis.maxY - h))
        return NSRect(x: x, y: y, width: w, height: h)
    }

    private func updateMinimumWindowSize(_ window: NSWindow, for screen: NSScreen) {
        let minSize = CompactWindowLayout.minimumSize(in: screen.visibleFrame, preferred: minimumContentSize)
        window.contentMinSize = minSize
        window.minSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: minSize)).size
        if !appStore.isFullscreenMode {
            let maxSize = CompactWindowLayout.maximumSize(in: screen.visibleFrame,
                                                          maximumWidth: appStore.compactWindowMaxWidth,
                                                          maximumHeight: appStore.compactWindowMaxHeight)
            window.contentMaxSize = maxSize
            window.maxSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: maxSize)).size
        }
    }
    
    private func getCurrentActiveScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        // CGRect.contains misses a pointer pinned to the top edge (y == maxY),
        // which is where a top hot corner fires.
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }

    // MARK: - Window animation helpers

    private func startPendingWindowTransition() {
        guard !isAnimatingWindow else { return }
        if pendingShow {
            performShowWindow()
        } else if pendingHide {
            performHideWindow()
        }
    }

    private func performShowWindow() {
        pendingShow = false
        guard let window = window else { return }

        if windowIsVisible && !isAnimatingWindow && window.alphaValue >= 0.99 {
            return
        }

        let screen = getCurrentActiveScreen() ?? NSScreen.main!
        let rect = appStore.isFullscreenMode ? screen.frame : calculateContentRect(for: screen)
        updateMinimumWindowSize(window, for: screen)
        window.setFrame(rect, display: true)
        applyCornerRadius()

        if window.alphaValue <= 0.01 || !windowIsVisible {
            window.alphaValue = 0
            window.contentView?.alphaValue = 0
        }

        window.makeKeyAndOrderFront(nil)
        window.collectionBehavior = [.transient, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        window.orderFrontRegardless()
        
        // Force window to become key and main window for proper focus
        NSApp.activate(ignoringOtherApps: true)
        window.makeKey()
        window.makeMain()

        lastShowAt = Date()
        windowIsVisible = true
        updateSystemUIVisibility()
        appStore.reconcileApplicationsOnWindowShow()
        SoundManager.shared.play(.launchpadOpen)
        NotificationCenter.default.post(name: .launchpadWindowShown, object: nil)

        let finalizeShow: () -> Void = {
            self.windowIsVisible = true
            self.updateSystemUIVisibility()
            // Ensure focus after animation completes
            DispatchQueue.main.async {
                self.window?.makeKey()
                self.window?.makeMain()
            }
        }

        if appStore.enableWindowOpenAnimation {
            animateWindow(to: 1) {
                finalizeShow()
            }
        } else {
            window.alphaValue = 1
            window.contentView?.alphaValue = 1
            finalizeShow()
        }
    }

    private func performHideWindow() {
        pendingHide = false
        guard let window = window else { return }

        let shouldPlaySound = windowIsVisible && !isTerminating

        let finalize: () -> Void = {
            self.windowIsVisible = false
            self.appStore.siriAI.isChatPresented = false
            self.updateSystemUIVisibility()
            window.orderOut(nil)
            window.alphaValue = 1
            window.contentView?.alphaValue = 1
            if let layer = window.contentView?.layer {
                layer.removeAnimation(forKey: "windowedPopScale")
                layer.transform = CATransform3DIdentity
            }
            self.appStore.isSetting = false
            if self.appStore.rememberLastPage {
                self.appStore.persistCurrentPageIfNeeded()
            } else {
                self.appStore.currentPage = 0
            }
            self.appStore.searchText = ""
            self.appStore.openFolder = nil
            self.appStore.saveAllOrder()
            NotificationCenter.default.post(name: .launchpadWindowHidden, object: nil)
        }

        if (!windowIsVisible && window.alphaValue <= 0.01) || isTerminating {
            if shouldPlaySound {
                SoundManager.shared.play(.launchpadClose)
            }
            finalize()
            return
        }

        if shouldPlaySound {
            SoundManager.shared.play(.launchpadClose)
        }

        if appStore.enableWindowOpenAnimation {
            NotificationCenter.default.post(name: .launchpadWindowClosing, object: nil)
            animateWindow(to: 0) {
                finalize()
            }
        } else {
            finalize()
        }
    }

    private func animateWindow(to targetAlpha: CGFloat, resumePending: Bool = true, completion: (() -> Void)? = nil) {
        guard let window = window else {
            completion?()
            return
        }

        let isOpening = targetAlpha > 0.5
        let isWindowed = !appStore.isFullscreenMode
        let duration: TimeInterval = isOpening ? (isWindowed ? 0.34 : 0.28) : 0.22
        let timing = isOpening
            ? CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            : CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.67, 1.0)

        if appStore.hideMenuBar && appStore.isFullscreenMode {
            MenuBarAlphaController.shared.animateAlpha(to: isOpening ? 0.0 : 1.0, duration: duration)
        }

        if isWindowed, let contentView = window.contentView {
            contentView.wantsLayer = true
            if let layer = contentView.layer {
                let bounds = contentView.bounds
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
                layer.removeAnimation(forKey: "windowedPopScale")
                if isOpening {
                    layer.transform = CATransform3DIdentity
                    let spring = CASpringAnimation(keyPath: "transform")
                    spring.fromValue = NSValue(caTransform3D: CATransform3DMakeScale(1.08, 1.08, 1.0))
                    spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                    spring.damping = 19
                    spring.stiffness = 320
                    spring.mass = 0.85
                    spring.duration = spring.settlingDuration
                    layer.add(spring, forKey: "windowedPopScale")
                } else {
                    let outTransform = CATransform3DMakeScale(1.08, 1.08, 1.0)
                    let anim = CABasicAnimation(keyPath: "transform")
                    anim.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
                    anim.toValue = NSValue(caTransform3D: outTransform)
                    anim.duration = duration
                    anim.timingFunction = timing
                    layer.transform = outTransform
                    layer.add(anim, forKey: "windowedPopScale")
                }
                CATransaction.commit()
            }
        }

        isAnimatingWindow = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = isWindowed && isOpening ? 0.20 : duration
            ctx.timingFunction = timing
            window.animator().alphaValue = targetAlpha
            window.contentView?.animator().alphaValue = targetAlpha
        }, completionHandler: {
            window.alphaValue = targetAlpha
            window.contentView?.alphaValue = targetAlpha
            self.isAnimatingWindow = false
            completion?()
            if resumePending {
                self.startPendingWindowTransition()
            }
        })
    }
    
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let minSize = sender.contentMinSize
        let maxSize = sender.contentMaxSize
        let contentSize = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: frameSize)).size
        let clampedW = max(minSize.width, min(contentSize.width, maxSize.width))
        let clampedH = max(minSize.height, min(contentSize.height, maxSize.height))
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: clampedW, height: clampedH))).size
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window == self.window,
              !appStore.isFullscreenMode,
              appStore.windowedAllowResize,
              !appStore.isSetting,
              !isSnappingWindowCenter,
              windowIsVisible else { return }
        customWindowedFrame = window.frame
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window == self.window,
              !appStore.isFullscreenMode,
              appStore.windowedAllowDrag,
              !appStore.isSetting,
              windowIsVisible,
              !isSnappingWindowCenter,
              let screen = window.screen ?? getCurrentActiveScreen() ?? NSScreen.main else { return }

        let visible = screen.visibleFrame
        var frame = window.frame
        let snapThreshold: CGFloat = 18

        let nearCenterX = abs(frame.midX - visible.midX) <= snapThreshold
        let nearCenterY = abs(frame.midY - visible.midY) <= snapThreshold

        var didSnap = false
        var shouldHaptic = false

        if nearCenterX {
            let snappedX = round(visible.midX - frame.width / 2)
            if abs(frame.origin.x - snappedX) > 0.5 {
                frame.origin.x = snappedX
                didSnap = true
            }
            if !wasSnappedCenterX { shouldHaptic = true }
            wasSnappedCenterX = true
        } else {
            wasSnappedCenterX = false
        }

        if nearCenterY {
            let snappedY = round(visible.midY - frame.height / 2)
            if abs(frame.origin.y - snappedY) > 0.5 {
                frame.origin.y = snappedY
                didSnap = true
            }
            if !wasSnappedCenterY { shouldHaptic = true }
            wasSnappedCenterY = true
        } else {
            wasSnappedCenterY = false
        }

        if didSnap {
            isSnappingWindowCenter = true
            window.setFrameOrigin(frame.origin)
            isSnappingWindowCenter = false
        }
        if shouldHaptic {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
        customWindowedFrame = window.frame
    }
    
    func windowDidResignKey(_ notification: Notification) { autoHideIfNeeded() }
    func windowDidResignMain(_ notification: Notification) { autoHideIfNeeded() }
    func applicationDidResignActive(_ notification: Notification) { autoHideIfNeeded() }
    private func autoHideIfNeeded() {
        guard windowIsVisible else { return }
        guard activeModalDialogCount == 0 else { return }
        guard appStore.closeOnFocusLoss else { return }
        guard !isPerformingExternalSystemDrag else { return }
        guard !appStore.isSetting else { return }
        guard !(appStore.isPresentingUninstallPrompt && appStore.keepLaunchpadVisibleDuringPrompts) else { return }
        hideWindow()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu(title: "BadLauncher")
        let iconSize = NSSize(width: 16, height: 16)
        let folderIcon: NSImage = {
            let img = NSWorkspace.shared.icon(for: .folder).copy() as? NSImage ?? NSWorkspace.shared.icon(for: .folder)
            img.size = iconSize
            return img
        }()

        enum DockEntry {
            case app(AppInfo)
            case folder(FolderInfo)

            var sortName: String {
                switch self {
                case .app(let app): return app.name
                case .folder(let folder): return folder.name
                }
            }
        }

        var entries: [DockEntry] = []
        var seenAppPaths: Set<String> = []
        let hiddenPaths = appStore.hiddenAppPaths

        for item in appStore.items {
            switch item {
            case .app(let app):
                guard !hiddenPaths.contains(app.url.path), !seenAppPaths.contains(app.url.path) else { continue }
                seenAppPaths.insert(app.url.path)
                entries.append(.app(app))
            case .folder(let folder):
                let visibleApps = folder.apps.filter { !hiddenPaths.contains($0.url.path) }
                guard !visibleApps.isEmpty else { continue }
                entries.append(.folder(folder))
            case .empty, .missingApp:
                continue
            }
        }

        entries.sort { $0.sortName.localizedCaseInsensitiveCompare($1.sortName) == .orderedAscending }

        for entry in entries {
            switch entry {
            case .app(let app):
                let item = NSMenuItem(title: app.name, action: #selector(launchDockMenuApp(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = app.url
                let icon = NSWorkspace.shared.icon(forFile: app.url.path)
                icon.size = iconSize
                item.image = icon
                menu.addItem(item)

            case .folder(let folder):
                let folderMenuItem = NSMenuItem(title: folder.name, action: nil, keyEquivalent: "")
                folderMenuItem.image = folderIcon
                let submenu = NSMenu(title: folder.name)
                let sortedApps = folder.apps
                    .filter { !hiddenPaths.contains($0.url.path) }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                for app in sortedApps {
                    let subItem = NSMenuItem(title: app.name, action: #selector(launchDockMenuApp(_:)), keyEquivalent: "")
                    subItem.target = self
                    subItem.representedObject = app.url
                    let icon = NSWorkspace.shared.icon(forFile: app.url.path)
                    icon.size = iconSize
                    subItem.image = icon
                    submenu.addItem(subItem)
                }
                folderMenuItem.submenu = submenu
                menu.addItem(folderMenuItem)
            }
        }

        return menu
    }

    @objc private func launchDockMenuApp(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isHeadlessCLIRuntime {
            // TUI/CLI helper process should not absorb Dock reopen events.
            isTerminating = true
            NSApp.terminate(nil)
            return true
        }
        if isAnimatingWindow {
            // Dock activation can overlap auto-hide. isVisible remains true
            // until orderOut, so treating this as a toggle would queue another
            // hide. Queue a show instead; during fade-in it simply coalesces
            // with the current show and cancels any pending hide.
            showWindow()
        } else if window?.isVisible == true {
            hideWindow()
        } else {
            showWindow()
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        MenuBarAlphaController.shared.setAlpha(1.0)
        stopCLIEndpointMonitor()
        ControllerInputManager.shared.stop()
    }
    
    private func isInteractiveView(_ view: NSView?) -> Bool {
        var v = view
        while let cur = v {
            if cur is NSControl || cur is NSTextView || cur is NSScrollView || cur is NSVisualEffectView { return true }
            v = cur.superview
        }
        return false
    }

    @objc private func handleBackgroundClick(_ sender: NSClickGestureRecognizer) {
        guard appStore.openFolder == nil && !appStore.isFolderNameEditing else { return }
        guard let view = sender.view else { return }
        let p = sender.location(in: view)
        if let hit = view.hitTest(p), isInteractiveView(hit) { return }
        hideWindow()
    }

    // MARK: - NSGestureRecognizerDelegate
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        guard let contentView = window?.contentView else { return true }
        let point = contentView.convert(event.locationInWindow, from: nil)
        if let hit = contentView.hitTest(point), isInteractiveView(hit) {
            return false
        }
        return true
    }
}

private func hotKeyEventCallback(eventHandlerCallRef: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let userData, let event else { return noErr }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event,
                                   EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID),
                                   nil,
                                   MemoryLayout<EventHotKeyID>.size,
                                   nil,
                                   &hotKeyID)
    if status != noErr {
        return status
    }
    let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
    delegate.handleHotKeyEvent(signature: hotKeyID.signature, id: hotKeyID.id)
    return noErr
}

private func fourCharCode(_ string: String) -> FourCharCode {
    var result: UInt32 = 0
    for scalar in string.unicodeScalars.prefix(4) {
        result = (result << 8) | (scalar.value & 0xFF)
    }
    return result
}
