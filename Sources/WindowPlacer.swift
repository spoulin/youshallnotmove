import AppKit
import ApplicationServices

extension NSRunningApplication {
	/// What saved places and app lists know an app by: its bundle id, or the name of its executable
	/// for an app that isn't in a bundle, like the Android emulator (`qemu-system-aarch64`).
	/// nil for a background process without a bundle id.
	var appID: String? {
		if let bundleIdentifier {
			return bundleIdentifier
		}
		return activationPolicy == .regular ? executableURL?.lastPathComponent : nil
	}

	/// The name shown to the user. The Android emulator has no name of its own but `qemu-system-…`.
	var displayName: String {
		if bundleIdentifier == nil, let path = executableURL?.path,
		   path.contains("/emulator/"), path.contains("/qemu-system-") {
			return "Android Emulator"
		}
		return localizedName ?? appID ?? "?"
	}

	static func running(appID: String) -> NSRunningApplication? {
		runningApplications(withBundleIdentifier: appID).first
			?? NSWorkspace.shared.runningApplications.first { $0.appID == appID }
	}
}

/// Reads and moves windows of other apps through Accessibility, for the saved places.
/// Frames here are in AppKit coordinates (origin at the bottom left of the main screen, y up).
/// Accessibility and the window server use the top left of the main screen, y down.
enum WindowPlacer {
	/// Apps round sizes to their own steps (Terminal by rows, for instance): a window this
	/// close to its saved place is at its saved place.
	static let tolerance: CGFloat = 4

	// MARK: Attributes

	static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
		var value: CFTypeRef?
		guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
			return nil
		}
		return value as? T
	}

	static func title(of window: AXUIElement) -> String? {
		attribute(window, kAXTitleAttribute)
	}

	/// Whether the window can have a saved place: a standard window. A plain executable, like the
	/// Android emulator, may show its main window as a dialog: its title tells it from tool bars.
	static func isPlaceable(_ window: AXUIElement, of app: NSRunningApplication) -> Bool {
		let subrole: String? = attribute(window, kAXSubroleAttribute)
		if subrole == kAXStandardWindowSubrole {
			return true
		}
		return app.bundleIdentifier == nil && subrole == kAXDialogSubrole && !(title(of: window) ?? "").isEmpty
	}

	static func placeableWindows(of app: NSRunningApplication, timeout: Float = 0) -> [AXUIElement] {
		windows(of: app.processIdentifier, timeout: timeout).filter { isPlaceable($0, of: app) }
	}

	static func isMinimized(_ window: AXUIElement) -> Bool {
		let minimized: Bool? = attribute(window, kAXMinimizedAttribute)
		return minimized ?? false
	}

	static func isFullScreen(_ window: AXUIElement) -> Bool {
		let fullScreen: Bool? = attribute(window, "AXFullScreen")
		return fullScreen ?? false
	}

	/// `timeout` keeps a busy app from blocking the caller, like the event tap.
	static func windows(of pid: pid_t, timeout: Float = 0) -> [AXUIElement] {
		let app = AXUIElementCreateApplication(pid)
		if timeout > 0 {
			AXUIElementSetMessagingTimeout(app, timeout)
		}
		let list: [AXUIElement]? = attribute(app, kAXWindowsAttribute)
		return list ?? []
	}

	static func focusedWindow(of runningApp: NSRunningApplication) -> AXUIElement? {
		let pid = runningApp.processIdentifier
		let app = AXUIElementCreateApplication(pid)
		if let window: AXUIElement = attribute(app, kAXFocusedWindowAttribute) {
			// The emulator's tool bar can have the focus: its place is the one of the main window.
			if runningApp.bundleIdentifier == nil, !isPlaceable(window, of: runningApp) {
				return placeableWindows(of: runningApp).first
			}
			return window
		}
		if let window: AXUIElement = attribute(app, kAXMainWindowAttribute) {
			return window
		}
		return windows(of: pid).first
	}

	/// Title of the app's window at this frame, found quickly enough for the event tap.
	static func title(ofWindowAt frame: CGRect, pid: pid_t) -> String? {
		for window in windows(of: pid, timeout: 0.05) {
			if let current = self.frame(of: window), isClose(current, frame) {
				return title(of: window)
			}
		}
		return nil
	}

	// MARK: Frames

	static var mainScreenHeight: CGFloat {
		NSScreen.screens.first?.frame.height ?? 0
	}

	static func appKitFrame(fromServer frame: CGRect) -> CGRect {
		CGRect(x: frame.minX, y: mainScreenHeight - frame.maxY, width: frame.width, height: frame.height)
	}

	static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
		abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
			&& abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
	}

	static func frame(of window: AXUIElement) -> CGRect? {
		guard
			let positionValue: AXValue = attribute(window, kAXPositionAttribute),
			let sizeValue: AXValue = attribute(window, kAXSizeAttribute)
		else {
			return nil
		}
		var position = CGPoint.zero
		var size = CGSize.zero
		AXValueGetValue(positionValue, .cgPoint, &position)
		AXValueGetValue(sizeValue, .cgSize, &size)
		return CGRect(x: position.x, y: mainScreenHeight - position.y - size.height, width: size.width, height: size.height)
	}

	/// Moves and resizes a window.
	@discardableResult
	static func setFrame(_ window: AXUIElement, _ frame: CGRect) -> Bool {
		var position = CGPoint(x: frame.minX, y: mainScreenHeight - frame.maxY)
		var size = frame.size
		guard
			let positionValue = AXValueCreate(.cgPoint, &position),
			let sizeValue = AXValueCreate(.cgSize, &size)
		else {
			return false
		}
		// Size, then position, then size again: a window moved to another screen may be
		// clamped to the old screen's size on the first try.
		AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
		let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue) == .success
		AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
		return moved
	}

	// MARK: Screens and saved places

	static func isConnected(_ name: String?) -> Bool {
		guard let name else {
			return true // No screen in the place: any screen.
		}
		return NSScreen.screens.contains { $0.localizedName == name }
	}

	static func screen(named name: String?) -> NSScreen? {
		if let name, let screen = NSScreen.screens.first(where: { $0.localizedName == name }) {
			return screen
		}
		return NSScreen.main ?? NSScreen.screens.first
	}

	static func screen(containing frame: CGRect) -> NSScreen? {
		NSScreen.screens.max { area($0.frame.intersection(frame)) < area($1.frame.intersection(frame)) }
	}

	private static func area(_ rect: CGRect) -> CGFloat {
		rect.isNull ? 0 : rect.width * rect.height
	}

	/// A saved place made from where the window is now.
	static func capture(window: AXUIElement, app: NSRunningApplication) -> Placement? {
		guard let appID = app.appID, let frame = frame(of: window), let screen = screen(containing: frame) else {
			return nil
		}
		let visible = screen.visibleFrame
		return Placement(
			bundleID: appID,
			appName: app.displayName,
			screen: screen.localizedName,
			x: (frame.minX - visible.minX) / visible.width,
			// From the top of the screen, which is how people think about it.
			y: (visible.maxY - frame.maxY) / visible.height,
			width: frame.width / visible.width,
			height: frame.height / visible.height
		)
	}

	/// Where the saved place puts a window. nil when the place must not move the window:
	/// its screen is missing and the place says to skip in that case.
	static func targetFrame(for placement: Placement) -> CGRect? {
		if placement.skipIfScreenMissing, !isConnected(placement.screen) {
			return nil
		}
		guard let screen = screen(named: placement.screen) else {
			return nil
		}
		let visible = screen.visibleFrame
		let width = (placement.width * visible.width).rounded()
		let height = (placement.height * visible.height).rounded()
		let top = visible.maxY - placement.y * visible.height
		return CGRect(x: (visible.minX + placement.x * visible.width).rounded(), y: (top - height).rounded(),
		              width: width, height: height)
	}

	@discardableResult
	static func apply(_ placement: Placement, to window: AXUIElement) -> Bool {
		guard !isFullScreen(window), let target = targetFrame(for: placement) else {
			return false
		}
		if let current = frame(of: window), current.integral == target.integral {
			return true
		}
		return setFrame(window, target)
	}
}
