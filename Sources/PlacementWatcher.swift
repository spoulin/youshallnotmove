import AppKit
import ApplicationServices

/// Watches apps that start and puts their new windows at their saved place.
final class PlacementWatcher {
	/// Windows that appear this long after an app starts count as "at launch".
	static let launchWindow: TimeInterval = 15
	/// Some apps restore their own saved frame just after the window appears,
	/// so the place is applied again a few times.
	static let retryDelays: [TimeInterval] = [0, 0.25, 0.75, 1.5, 3]

	private let store: PlacementStore
	private var observers: [pid_t: AXObserver] = [:]
	private var launchedAt: [pid_t: Date] = [:]
	private var tokens: [NSObjectProtocol] = []

	init(store: PlacementStore) {
		self.store = store
	}

	func start() {
		let center = NSWorkspace.shared.notificationCenter
		tokens.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
			guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
				return
			}
			self?.launchedAt[app.processIdentifier] = Date()
			self?.attach(app, attempt: 0)
		})
		tokens.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
			guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
				return
			}
			self?.detach(app.processIdentifier)
		})
		refresh()
	}

	/// Watches the running apps that have a saved place, and stops watching the others.
	/// Called when the places change and when Accessibility access arrives.
	func refresh() {
		for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
			if store.hasPlacement(for: app.bundleIdentifier) {
				if observers[app.processIdentifier] == nil {
					attach(app, attempt: 0)
				}
			} else {
				detach(app.processIdentifier)
			}
		}
	}

	// MARK: Observers

	private func attach(_ app: NSRunningApplication, attempt: Int) {
		let pid = app.processIdentifier
		guard AXIsProcessTrusted(), !app.isTerminated, observers[pid] == nil,
		      store.hasPlacement(for: app.bundleIdentifier) else {
			return
		}
		var created: AXObserver?
		guard AXObserverCreate(pid, placementCallback, &created) == .success, let observer = created else {
			return
		}
		let element = AXUIElementCreateApplication(pid)
		let refcon = Unmanaged.passUnretained(self).toOpaque()
		guard AXObserverAddNotification(observer, element, kAXWindowCreatedNotification as CFString, refcon) == .success else {
			// An app is often not ready for Accessibility right after it starts.
			if attempt < 40 {
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
					self?.attach(app, attempt: attempt + 1)
				}
			}
			return
		}
		CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
		observers[pid] = observer
		// Windows opened before the observer was ready.
		for window in WindowPlacer.windows(of: pid) {
			windowAppeared(window, pid: pid)
		}
	}

	private func detach(_ pid: pid_t) {
		if let observer = observers.removeValue(forKey: pid) {
			CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
		}
		launchedAt.removeValue(forKey: pid)
	}

	fileprivate func windowAppeared(_ window: AXUIElement, pid: pid_t) {
		let atLaunch = launchedAt[pid].map { Date().timeIntervalSince($0) < Self.launchWindow } ?? false
		let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
		for delay in Self.retryDelays {
			DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
				guard let self, WindowPlacer.isStandardWindow(window) else {
					return
				}
				// The title is often empty at first, so match it each time.
				guard let placement = self.store.placement(for: bundleID, title: WindowPlacer.title(of: window)),
				      placement.trigger == .everyWindow || atLaunch else {
					return
				}
				if WindowPlacer.apply(placement, to: window), delay == 0 {
					writeLog("saved places: \(placement.appName) window put at its place")
				}
			}
		}
	}

	// MARK: Manual actions

	/// Puts every window of the running apps back at its saved place, or only those of one place.
	func applyAll(only id: UUID? = nil) {
		for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
			for window in WindowPlacer.windows(of: app.processIdentifier) where WindowPlacer.isStandardWindow(window) {
				guard let placement = store.placement(for: app.bundleIdentifier, title: WindowPlacer.title(of: window)) else {
					continue
				}
				if let id, placement.id != id {
					continue
				}
				WindowPlacer.apply(placement, to: window)
			}
		}
	}
}

private func placementCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
	guard let refcon else {
		return
	}
	let watcher = Unmanaged<PlacementWatcher>.fromOpaque(refcon).takeUnretainedValue()
	var pid: pid_t = 0
	AXUIElementGetPid(element, &pid)
	watcher.windowAppeared(element, pid: pid)
}
