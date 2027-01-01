import AppKit
import ScreenCaptureKit

/// From the shortcut to a finished snip. One capture at a time.
final class CaptureController {
    enum Outcome {
        case snip(Snip)
        case text(Snip)
        case record(CGRect, CaptureDisplay)
        case scroll(CGRect, CaptureDisplay)
        case color(PickedColor)
        case measured(CGSize)
        case failed(String)
    }

    private static let areaKey = "capture.previousArea"
    private static let modeKey = "capture.mode"

    var finished: ((Outcome) -> Void)?
    /// The screen can't be captured yet, because macOS has not been told to allow it.
    var needsPermission: (() -> Void)?
    var windowShadow = false

    let screens = CaptureScreens()
    let overlay = CaptureOverlay()
    private let countdown = CountdownPill()
    private let hotKeys: SnapHotKeys
    private var run = 0
    private var windows: [CaptureWindow] = []
    private var pictures: [CGWindowID: Task<(image: CGImage, scale: CGFloat), Error>] = [:]
    private var surfaces: [CaptureSurface] = []

    init(hotKeys: SnapHotKeys) {
        self.hotKeys = hotKeys
        overlay.choose = { [weak self] in self?.chosen($0, mode: $1) }
        overlay.perform = { [weak self] in self?.handle($0) }
        overlay.cancel = { [weak self] in self?.cancel() }
        overlay.wantsWindow = { [weak self] in self?.fetch($0) }
        countdown.cancel = { [weak self] in self?.cancel() }
        screens.displaysChanged = { [weak self] in
            self?.cancel()
            self?.overlay.prepare()
        }
    }

    /// Everything a snip needs that can be made before it is asked for.
    func prepare() {
        overlay.prepare()
        // After the panels exist: macOS only lists apps that own a window.
        screens.warm()
        askOnce()
    }

    /// macOS has a second question for apps that record the screen without its
    /// own picker. It comes with the first picture ever taken, so one is taken
    /// right after setup and thrown away, instead of during the first snip.
    private func askOnce() {
        let key = "capture.confirmed"
        guard CGPreflightScreenCaptureAccess(), !UserDefaults.standard.bool(forKey: key) else { return }
        let picture = screens.shoot(Array(CaptureDisplay.all.prefix(1)))
        Task { @MainActor in
            if (try? await picture.value) != nil { UserDefaults.standard.set(true, forKey: key) }
        }
    }

    var isBusy: Bool { overlay.isVisible || countdown.isVisible }

    // MARK: Starting

    /// Dims the screen. Without a mode it is the last one used, as in Windows.
    func start(_ mode: CaptureMode? = nil) {
        guard !isBusy else { cancel(); return }
        guard allowed() else { return }
        begin(mode ?? UserDefaults.standard.string(forKey: Self.modeKey).flatMap(CaptureMode.init) ?? .area)
    }

    private func allowed() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        needsPermission?()
        return false
    }

    private func begin(_ mode: CaptureMode) {
        run += 1
        let current = run
        // The picture never contains our own windows, so the screen can dim while
        // it is being taken: nothing has to be hidden or waited for.
        let picture = screens.shoot(CaptureDisplay.all)
        overlay.present(mode)
        if mode == .extractor, WideReader.wasNeeded || WideReader.hasKeyboard { VisionHelper.expectLines() }
        hotKeys.escape = { [weak self] in self?.cancel() }
        windows = CaptureWindow.onScreen()
        overlay.setWindows(windows)
        // From time to time macOS asks the user whether this app may still record
        // the screen, and the picture waits for the answer. The dimmed screen
        // would cover that question, so it steps aside.
        var steppedAside = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, current == self.run, !self.overlay.isFrozen else { return }
            steppedAside = true
            self.end()
        }
        Task { @MainActor in
            do {
                let surfaces = try await picture.value
                if steppedAside, !isBusy { begin(mode) }
                guard current == run else { return }
                self.surfaces = surfaces
                overlay.freeze(surfaces)
                screens.warm() // windows opened since the last snip
            } catch {
                guard current == run || steppedAside else { return }
                if current == run { end() }
                finished?(.failed(Self.explain(error)))
            }
        }
    }

    private static func explain(_ error: Error) -> String {
        if (error as NSError).domain == SCStreamErrorDomain, (error as NSError).code == SCStreamError.userDeclined.rawValue {
            return "Allow Screen Recording for BetterSnap in System Settings, Privacy & Security."
        }
        return "The screen couldn’t be captured. \(error.localizedDescription)"
    }

    func fullScreen() {
        guard !isBusy else { cancel(); return }
        guard allowed(), let display = CaptureDisplay.containing(ScreenSpace.flip(NSEvent.mouseLocation)) else { return }
        shoot(display.frame, on: [display])
    }

    func repeatArea() {
        guard !isBusy else { cancel(); return }
        guard allowed() else { return }
        let area = UserDefaults.standard.string(forKey: Self.areaKey).map(NSRectFromString) ?? .zero
        let displays = CaptureDisplay.all.filter { $0.frame.intersects(area) }
        guard !area.isEmpty, !displays.isEmpty else { start(.area); return }
        shoot(area, on: displays)
    }

    private func shoot(_ area: CGRect, on displays: [CaptureDisplay]) {
        run += 1
        let current = run, picture = screens.shoot(displays)
        Task { @MainActor in
            do {
                let surfaces = try await picture.value
                if current == run { deliver(area, lasso: [], from: surfaces, as: .area) }
            } catch {
                if current == run { finished?(.failed(Self.explain(error))) }
            }
        }
    }

    func cancel() {
        VisionHelper.expectNothing()
        end()
    }

    private func end() {
        run += 1
        hotKeys.escape = nil
        countdown.hide()
        overlay.dismiss()
        pictures.values.forEach { $0.cancel() }
        pictures = [:]
        surfaces = []
        windows = []
    }

    // MARK: Finishing

    private func handle(_ command: CaptureToolbar.Command) {
        let pointer = ScreenSpace.flip(NSEvent.mouseLocation)
        switch command {
        case .mode: break
        case .close: end()
        case .fullScreen:
            guard let surface = surfaces.first(where: { $0.frame.contains(pointer) }) ?? surfaces.first else { return }
            let taken = surfaces
            end()
            deliver(surface.frame, lasso: [], from: taken, as: .area)
        case .repeatArea: end(); repeatArea()
        case .delay(let seconds):
            let mode = overlay.mode
            end()
            hotKeys.escape = { [weak self] in self?.cancel() }
            countdown.show(seconds) { [weak self] in
                self?.hotKeys.escape = nil
                self?.start(mode)
            }
        }
    }

    private func chosen(_ choice: CaptureOverlay.Choice, mode: CaptureMode) {
        if mode.isRemembered { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
        let taken = surfaces, windows = windows
        switch choice {
        case .area(let area, let lasso):
            let display = CaptureDisplay.all.first { $0.frame.contains(CGPoint(x: area.midX, y: area.midY)) }
            end()
            if mode.staysOnOneDisplay {
                guard let display else { return }
                finished?(mode == .record ? .record(area, display) : .scroll(area, display))
                return
            }
            if mode == .area { UserDefaults.standard.set(NSStringFromRect(area), forKey: Self.areaKey) }
            deliver(area, lasso: lasso, from: taken, as: mode, windows: windows)
        case .window(let window):
            fetch(window)
            let picture = pictures.removeValue(forKey: window.id)
            end()
            let current = run
            Task { @MainActor in
                // A menu may already be closed. What was on screen still counts.
                guard let picture, let shot = try? await picture.value else {
                    if current == run { deliver(window.frame, lasso: [], from: taken, as: .area, windows: windows) }
                    return
                }
                guard current == run else { return }
                let image = windowShadow ? CaptureSurface.withShadow(shot.image, scale: shot.scale) : shot.image
                finished?(.snip(Snip(image: image, scale: shot.scale, appName: window.appName)))
            }
        case .color(let color): end(); finished?(.color(color))
        case .measured(let size): end(); finished?(.measured(size))
        }
    }

    private func deliver(_ area: CGRect, lasso: [CGPoint], from surfaces: [CaptureSurface], as mode: CaptureMode,
                         windows: [CaptureWindow]? = nil) {
        guard let (image, scale) = CaptureSurface.crop(area, from: surfaces, lasso: lasso) else {
            finished?(.failed("That area is too large to capture."))
            return
        }
        let center = CGPoint(x: area.midX, y: area.midY)
        let app = (windows ?? CaptureWindow.onScreen()).first { $0.frame.contains(center) }?.appName
        let snip = Snip(image: image, scale: scale, appName: app)
        if mode != .extractor { VisionHelper.expectNothing() }
        finished?(mode == .extractor ? .text(snip) : .snip(snip))
    }

    /// Takes a window's picture while the pointer rests on it, so that the click
    /// itself has nothing left to wait for.
    private func fetch(_ window: CaptureWindow) {
        guard pictures[window.id] == nil else { return }
        let job = Task { @MainActor in try await screens.shoot(window) }
        pictures[window.id] = job
        let current = run
        Task { @MainActor in
            if let shot = try? await job.value, current == run { overlay.setPicture(shot.image, of: window) }
        }
    }
}
