import AppKit
import ScreenCaptureKit

/// A connected display. `frame` is in Quartz points, like everything in Capture*.
struct CaptureDisplay: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat

    /// Height of the menu bar or camera housing at the top.
    var topInset: CGFloat {
        guard let screen else { return 0 }
        return max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
    }

    static var all: [CaptureDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CaptureDisplay(id: number.uint32Value, frame: ScreenSpace.flip(screen.frame), scale: screen.backingScaleFactor)
        }
    }
    var screen: NSScreen? { NSScreen.screens.first { ScreenSpace.flip($0.frame) == frame } }
    static func containing(_ point: CGPoint) -> CaptureDisplay? {
        let all = Self.all
        return all.first { $0.frame.contains(point) } ?? all.first
    }
}

/// A window that can be picked. Read from the window server in under a millisecond.
struct CaptureWindow: Equatable {
    let id: CGWindowID
    let frame: CGRect
    let appName: String

    /// Front to back, without the desktop, the Dock, the menu bar and ourselves.
    static func onScreen() -> [CaptureWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return list.compactMap { row in
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let level = row[kCGWindowLayer as String] as? Int,
                  // Ordinary and floating windows, and open menus.
                  (0..<20).contains(level) || level == Int(CGWindowLevelForKey(.popUpMenuWindow)),
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 40, frame.height >= 24
            else { return nil }
            return CaptureWindow(id: id, frame: frame, appName: row[kCGWindowOwnerName as String] as? String ?? "")
        }
    }
}

/// Takes the pictures. Listing displays and apps costs macOS around 30 ms, so
/// the list is made once and kept until the displays change.
final class CaptureScreens {
    private var content: SCShareableContent?
    private var loading: Task<SCShareableContent, Error>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (.default, NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.checkDisplays() }),
            (workspace, workspace.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.warm() })]
    }

    /// Called when a display came, went or changed size. macOS also sends its
    /// notification for the Dock, which matters to nobody here.
    var displaysChanged: (() -> Void)?
    private var displays = CaptureDisplay.all

    private func checkDisplays() {
        let now = CaptureDisplay.all
        guard now != displays else { return }
        displays = now
        warm()
        displaysChanged?()
    }

    deinit { observers.forEach { $0.0.removeObserver($0.1) } }

    /// Lists displays, apps and windows in the background.
    func warm() {
        guard CGPreflightScreenCaptureAccess() else { return }
        loading?.cancel()
        loading = Task { @MainActor in
            let new = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            content = new
            return new
        }
    }

    @MainActor private func current(fresh: Bool = false) async throws -> SCShareableContent {
        if !fresh, let content { return content }
        if fresh || loading == nil { warm() }
        guard let loading else { throw CaptureProblem("Allow Screen Recording for BetterSnap in System Settings.") }
        return try await loading.value
    }

    /// A display without anything BetterSnap itself is showing.
    @MainActor func filter(for id: CGDirectDisplayID, fresh: Bool = false) async throws -> SCContentFilter {
        if !fresh, let content, let filter = try? Self.filter(for: id, in: content) { return filter }
        return try Self.filter(for: id, in: try await current(fresh: true))
    }

    private static func filter(for id: CGDirectDisplayID, in content: SCShareableContent) throws -> SCContentFilter {
        guard let display = content.displays.first(where: { $0.displayID == id }),
              let us = content.applications.first(where: { $0.processID == getpid() })
        else { throw CaptureProblem("This display can’t be captured right now.") }
        return SCContentFilter(display: display, excludingApplications: [us], exceptingWindows: [])
    }

    /// Starts at once and off the main thread, which is busy dimming the screen.
    func shoot(_ displays: [CaptureDisplay]) -> Task<[CaptureSurface], Error> {
        let ready = content.flatMap { content in try? displays.map { ($0, try Self.filter(for: $0.id, in: content)) } }
        return Task.detached(priority: .userInitiated) {
            if let ready, let surfaces = try? await Self.shoot(ready) { return surfaces }
            // First use, or a display was swapped since the list was made.
            var jobs: [(CaptureDisplay, SCContentFilter)] = []
            for display in displays { jobs.append((display, try await self.filter(for: display.id, fresh: true))) }
            return try await Self.shoot(jobs)
        }
    }

    private static func shoot(_ jobs: [(CaptureDisplay, SCContentFilter)]) async throws -> [CaptureSurface] {
        try await withThrowingTaskGroup(of: (Int, CaptureSurface).self) { group in
            for (index, (display, filter)) in jobs.enumerated() {
                let configuration = SCStreamConfiguration()
                configuration.width = Int((display.frame.width * display.scale).rounded())
                configuration.height = Int((display.frame.height * display.scale).rounded())
                configuration.captureResolution = .best
                configuration.showsCursor = false
                group.addTask {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                    return (index, CaptureSurface(frame: display.frame, image: image))
                }
            }
            var surfaces: [(Int, CaptureSurface)] = []
            for try await surface in group { surfaces.append(surface) }
            return surfaces.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// One whole window, including parts that are covered, with clear corners.
    @MainActor func shoot(_ window: CaptureWindow) async throws -> (image: CGImage, scale: CGFloat) {
        var target = try await current().windows.first { $0.windowID == window.id }
        if target == nil { target = try await current(fresh: true).windows.first { $0.windowID == window.id } }
        guard let target else { throw CaptureProblem("That window is no longer open.") }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let scale = max(1, CGFloat(filter.pointPixelScale))
        let configuration = SCStreamConfiguration()
        configuration.width = Int((filter.contentRect.width * scale).rounded())
        configuration.height = Int((filter.contentRect.height * scale).rounded())
        configuration.captureResolution = .best
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.shouldBeOpaque = false
        return (try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration), scale)
    }
}

struct CaptureProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
