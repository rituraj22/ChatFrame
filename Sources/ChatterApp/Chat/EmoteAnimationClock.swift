import AppKit
import QuartzCore
import ChatterCore

/// Lightweight CALayer that displays a single static or animated emote (or zero-width overlay).
/// Tracks last frame index so CoreAnimation commits are skipped whenever the frame hasn't changed.
public final class AnimatedEmoteLayer: CALayer {
    private var lastFrameIndex: Int = -1
    /// Owning NSView so EmoteAnimationClock skips ticking emotes inside hidden background tabs (0% CPU).
    public weak var hostView: NSView?

    public var media: DecodedEmoteMedia? {
        didSet {
            lastFrameIndex = -1
            if let first = media?.firstFrame {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.contents = first
                CATransaction.commit()
                lastFrameIndex = 0
            }
        }
    }

    public override init() {
        super.init()
        self.contentsGravity = .resizeAspect
        self.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    }

    public override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    @inline(__always)
    public func nextFrameIndex(clockTime: TimeInterval) -> Int? {
        guard let media, media.isAnimated else { return nil }
        let idx = media.frameIndex(at: clockTime)
        guard idx != lastFrameIndex, idx >= 0, idx < media.frames.count else { return nil }
        return idx
    }

    @inline(__always)
    public func applyFrame(at index: Int) {
        guard let media, index >= 0, index < media.frames.count else { return }
        if let scale = hostView?.window?.backingScaleFactor, scale > 0, self.contentsScale != scale {
            self.contentsScale = scale
        }
        lastFrameIndex = index
        self.contents = media.frames[index].image
    }
}

/// Single shared animation timer for ALL visible animated emotes across all splits & tabs.
/// Automatically pauses when no animated emotes are visible, window is occluded/minimized, or animations are disabled.
@MainActor
public final class EmoteAnimationClock {
    public static let shared = EmoteAnimationClock()

    public var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                stopTimer()
            } else if layers.anyObject != nil {
                startTimerIfNeeded()
            }
        }
    }

    private let layers = NSHashTable<AnimatedEmoteLayer>.weakObjects()
    private var timer: Timer?
    private let startTime = CACurrentMediaTime()
    private var idleTickCount: Int = 0
    private var cachedHasVisibleWindow: Bool = true
    private var observers: [NSObjectProtocol] = []

    private init() {
        let nc = NotificationCenter.default
        let resumeNames: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didBecomeKeyNotification,
            NSApplication.didUnhideNotification,
            NSApplication.didBecomeActiveNotification
        ]
        for name in resumeNames {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refreshVisibleWindowState()
                    if self.cachedHasVisibleWindow {
                        self.resumeIfNeeded()
                    } else {
                        self.stopTimer()
                    }
                }
            })
        }
        let pauseNames: [Notification.Name] = [
            NSApplication.didHideNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.willCloseNotification
        ]
        for name in pauseNames {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refreshVisibleWindowState()
                    if !self.cachedHasVisibleWindow {
                        self.stopTimer()
                    }
                }
            })
        }
    }

    public func register(_ layer: AnimatedEmoteLayer) {
        layers.add(layer)
        idleTickCount = 0
        // Sync immediately to the live shared animation clock so recycled/reloaded rows never flash frame 0.
        let now = CACurrentMediaTime() - startTime
        if let idx = layer.nextFrameIndex(clockTime: now) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.applyFrame(at: idx)
            CATransaction.commit()
        }
        if isEnabled {
            refreshVisibleWindowState()
            startTimerIfNeeded()
        }
    }

    public func unregister(_ layer: AnimatedEmoteLayer) {
        layers.remove(layer)
        if layers.anyObject == nil {
            stopTimer()
        }
    }

    /// Call when a tab or view becomes visible again so paused animations resume immediately.
    public func resumeIfNeeded() {
        refreshVisibleWindowState()
        guard isEnabled, layers.anyObject != nil, cachedHasVisibleWindow else { return }
        idleTickCount = 0
        startTimerIfNeeded()
    }

    private func refreshVisibleWindowState() {
        guard !NSApp.isHidden else {
            cachedHasVisibleWindow = false
            return
        }
        cachedHasVisibleWindow = NSApp.windows.contains { win in
            // Ignore NSStatusBarWindow and non-content auxiliary windows
            (win.canBecomeMain || win is NSPanel)
                && win.isVisible
                && !win.isMiniaturized
                && win.occlusionState.contains(.visible)
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil, isEnabled, cachedHasVisibleWindow else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        t.tolerance = 0.008
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard isEnabled else {
            stopTimer()
            return
        }
        // Stop timer immediately when the app has no visible, unoccluded windows.
        guard cachedHasVisibleWindow else {
            stopTimer()
            return
        }
        let active = layers.allObjects
        if active.isEmpty {
            stopTimer()
            return
        }
        let now = CACurrentMediaTime() - startTime
        var beganTransaction = false
        var visibleLayerCount = 0
        for layer in active {
            guard !layer.isHidden, layer.superlayer != nil else { continue }
            if let host = layer.hostView {
                if host.window == nil || host.isHiddenOrHasHiddenAncestor {
                    continue
                }
                // Skip off-screen prepared NSTableView rows clipped outside their scroll viewport
                // so CoreAnimation only commits layers the user can actually see.
                let vis = host.visibleRect
                if vis.width <= 0 || vis.height <= 0 {
                    continue
                }
            }
            guard let media = layer.media, media.isAnimated else { continue }
            visibleLayerCount += 1
            if let idx = layer.nextFrameIndex(clockTime: now) {
                if !beganTransaction {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    beganTransaction = true
                }
                layer.applyFrame(at: idx)
            }
        }
        if beganTransaction {
            CATransaction.commit()
        }
        // If all registered layers are in hidden background tabs, pause timer until visibility changes.
        if visibleLayerCount == 0 {
            idleTickCount += 1
            if idleTickCount >= 10 {
                stopTimer()
            }
        } else {
            idleTickCount = 0
        }
    }
}
