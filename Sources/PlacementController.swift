import AppKit

/// The saved places: the store, the watcher that places new windows, the window that shows
/// them all, and the Saved Places submenu of the menu bar menu.
final class PlacementController: NSObject, NSMenuDelegate {
	let store = PlacementStore()
	private lazy var watcher = PlacementWatcher(store: store)
	private lazy var placesWindow = PlacesWindowController(store: store)
	private var placesWindowCreated = false
	/// The last app the user worked in, not this one: the one Save the Place of… acts on.
	private var lastApp: NSRunningApplication?

	func start() {
		lastApp = otherFrontmostApp()
		NSWorkspace.shared.notificationCenter.addObserver(
			forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
		) { [weak self] note in
			guard
				let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
				app.processIdentifier != ProcessInfo.processInfo.processIdentifier
			else {
				return
			}
			self?.lastApp = app
		}
		store.observe { [weak self] in
			guard let self else {
				return
			}
			self.watcher.refresh()
			if self.placesWindowCreated, self.placesWindow.isVisible {
				self.placesWindow.model.refresh()
			}
		}
		watcher.start()
	}

	/// Accessibility access just arrived: watch the apps that have a saved place.
	func accessGranted() {
		watcher.refresh()
	}

	private func otherFrontmostApp() -> NSRunningApplication? {
		let front = NSWorkspace.shared.frontmostApplication
		return front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
	}

	// MARK: Menu

	/// The items for the menu bar menu. The submenu is filled each time it opens.
	func menuItems() -> [NSMenuItem] {
		let showItem = item(localized("Windows and Saved Places…"), #selector(showPlacesWindow))
		let placesItem = NSMenuItem(title: localized("Saved Places"), action: nil, keyEquivalent: "")
		let placesMenu = NSMenu()
		placesMenu.delegate = self
		placesItem.submenu = placesMenu
		return [showItem, placesItem]
	}

	func menuNeedsUpdate(_ menu: NSMenu) {
		menu.removeAllItems()
		menu.addItem(note(localized("A window at its saved place is locked; elsewhere it moves freely")))
		menu.addItem(.separator())

		if let app = lastApp, !app.isTerminated {
			let name = app.displayName
			menu.addItem(item(String(format: localized("Save the Place of “%@”"), name), #selector(saveFrontWindow)))
			if store.hasPlacement(for: app.appID) {
				menu.addItem(item(String(format: localized("Put “%@” Back in Place"), name), #selector(putBackFrontApp)))
			}
		} else {
			menu.addItem(note(localized("Click a window, then come back here")))
		}
		menu.addItem(item(localized("Put All Windows Back in Place"), #selector(putBackAll)))

		menu.addItem(.separator())
		if store.placements.isEmpty {
			menu.addItem(note(localized("No saved places")))
		}
		for placement in store.placements {
			menu.addItem(placementItem(placement))
		}
		let unplaced = openAppsWithoutPlace()
		if !unplaced.isEmpty {
			menu.addItem(.separator())
			menu.addItem(note(localized("Open, without a saved place: click to save it")))
			for app in unplaced {
				let entry = item(app.displayName, #selector(saveOpenApp(_:)))
				entry.representedObject = app
				menu.addItem(entry)
			}
		}
		menu.addItem(.separator())
		menu.addItem(item(localized("Edit Saved Places File…"), #selector(openFile)))
		menu.addItem(item(localized("Reload Saved Places"), #selector(reload)))
	}

	/// Open apps that have a window to save and no place yet, even a disabled one.
	private func openAppsWithoutPlace() -> [NSRunningApplication] {
		let placed = Set(store.placements.map(\.bundleID))
		var seen = Set<String>()
		return NSWorkspace.shared.runningApplications
			.filter { app in
				guard
					app.activationPolicy == .regular, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
					let id = app.appID, !placed.contains(id), windowToSave(of: app) != nil
				else {
					return false
				}
				// Two emulators share the same id, so the same place.
				return seen.insert(id).inserted
			}
			.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
	}

	/// The focused window of the app when it can have a place, else its first one that can.
	private func windowToSave(of app: NSRunningApplication) -> AXUIElement? {
		// The timeout keeps a busy app from holding the menu back.
		let windows = WindowPlacer.placeableWindows(of: app, timeout: 0.1)
			.filter { !WindowPlacer.isMinimized($0) && !WindowPlacer.isFullScreen($0) }
		guard windows.count > 1, let focused = WindowPlacer.focusedWindow(of: app) else {
			return windows.first
		}
		return windows.first { CFEqual($0, focused) } ?? windows.first
	}

	private func placementItem(_ placement: Placement) -> NSMenuItem {
		let top = NSMenuItem(title: placement.summary, action: nil, keyEquivalent: "")
		top.state = placement.enabled ? .on : .off
		let menu = NSMenu()
		menu.addItem(item(localized("Enabled"), #selector(toggleEnabled(_:)), id: placement.id, checked: placement.enabled))
		menu.addItem(.separator())
		menu.addItem(item(localized("At App Launch Only"), #selector(setLaunchTrigger(_:)), id: placement.id,
		                  checked: placement.trigger == .launch))
		menu.addItem(item(localized("Every New Window"), #selector(setEveryWindowTrigger(_:)), id: placement.id,
		                  checked: placement.trigger == .everyWindow))
		menu.addItem(.separator())
		if let screen = placement.screen {
			menu.addItem(item(String(format: localized("Skip When “%@” Is Not Connected"), screen),
			                  #selector(toggleSkipIfScreenMissing(_:)), id: placement.id, checked: placement.skipIfScreenMissing))
			menu.addItem(.separator())
		}
		menu.addItem(item(localized("Put Back Now"), #selector(putBackPlacement(_:)), id: placement.id))
		menu.addItem(item(localized("Replace with Current Position"), #selector(replaceWithCurrent(_:)), id: placement.id))
		menu.addItem(item(localized("Filter by Window Title…"), #selector(editTitleFilter(_:)), id: placement.id))
		menu.addItem(.separator())
		menu.addItem(item(localized("Delete"), #selector(deletePlacement(_:)), id: placement.id))
		top.submenu = menu
		return top
	}

	private func item(_ title: String, _ action: Selector, id: UUID? = nil, checked: Bool = false) -> NSMenuItem {
		let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
		entry.target = self
		entry.representedObject = id
		entry.state = checked ? .on : .off
		return entry
	}

	private func note(_ title: String) -> NSMenuItem {
		let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
		entry.isEnabled = false
		return entry
	}

	// MARK: Actions

	@objc func showPlacesWindow() {
		placesWindowCreated = true
		placesWindow.show()
	}

	@objc private func saveFrontWindow() {
		guard let app = lastApp, hasAccess() else {
			return
		}
		save(WindowPlacer.focusedWindow(of: app), of: app)
	}

	@objc private func saveOpenApp(_ sender: NSMenuItem) {
		if let app = sender.representedObject as? NSRunningApplication, hasAccess() {
			save(windowToSave(of: app), of: app)
		}
	}

	private func save(_ window: AXUIElement?, of app: NSRunningApplication) {
		guard let window, let placement = WindowPlacer.capture(window: window, app: app) else {
			return alert(String(format: localized("No window found for “%@”."), app.displayName))
		}
		store.upsert(placement)
		writeLog("saved places: saved \(placement.appName) at \(placement.placementText)")
	}

	@objc private func putBackFrontApp() {
		guard let app = lastApp, hasAccess() else {
			return
		}
		for window in WindowPlacer.placeableWindows(of: app) {
			if let placement = store.placement(for: app.appID, title: WindowPlacer.title(of: window)) {
				WindowPlacer.apply(placement, to: window)
			}
		}
	}

	@objc private func putBackAll() {
		if hasAccess() {
			watcher.applyAll()
		}
	}

	@objc private func toggleEnabled(_ sender: NSMenuItem) {
		change(sender) { $0.enabled.toggle() }
	}

	@objc private func setLaunchTrigger(_ sender: NSMenuItem) {
		change(sender) { $0.trigger = .launch }
	}

	@objc private func setEveryWindowTrigger(_ sender: NSMenuItem) {
		change(sender) { $0.trigger = .everyWindow }
	}

	@objc private func toggleSkipIfScreenMissing(_ sender: NSMenuItem) {
		change(sender) { $0.skipIfScreenMissing.toggle() }
	}

	private func change(_ sender: NSMenuItem, _ edit: (inout Placement) -> Void) {
		if let id = sender.representedObject as? UUID {
			store.update(id, edit)
		}
	}

	@objc private func putBackPlacement(_ sender: NSMenuItem) {
		if let id = sender.representedObject as? UUID, hasAccess() {
			watcher.applyAll(only: id)
		}
	}

	@objc private func replaceWithCurrent(_ sender: NSMenuItem) {
		guard
			let id = sender.representedObject as? UUID, hasAccess(),
			let placement = store.placements.first(where: { $0.id == id })
		else {
			return
		}
		guard let app = NSRunningApplication.running(appID: placement.bundleID) else {
			return alert(String(format: localized("“%@” is not open."), placement.appName))
		}
		let windows = WindowPlacer.placeableWindows(of: app)
		let window = windows.first { placement.matches(bundleID: placement.bundleID, title: WindowPlacer.title(of: $0)) }
			?? windows.first
		guard let window, let current = WindowPlacer.capture(window: window, app: app) else {
			return alert(String(format: localized("No window found for “%@”."), placement.appName))
		}
		store.move(id, to: current)
	}

	@objc private func editTitleFilter(_ sender: NSMenuItem) {
		guard
			let id = sender.representedObject as? UUID,
			let placement = store.placements.first(where: { $0.id == id })
		else {
			return
		}
		let alert = NSAlert()
		alert.messageText = String(format: localized("Filter “%@” by title"), placement.appName)
		alert.informativeText = localized("The saved place only applies to windows whose title contains this text. Leave empty for all windows.")
		let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
		field.stringValue = placement.titleContains ?? ""
		alert.accessoryView = field
		alert.addButton(withTitle: localized("OK"))
		alert.addButton(withTitle: localized("Cancel"))
		NSApp.activate(ignoringOtherApps: true)
		alert.window.initialFirstResponder = field
		guard alert.runModal() == .alertFirstButtonReturn else {
			return
		}
		let text = field.stringValue.trimmingCharacters(in: .whitespaces)
		store.update(id) { $0.titleContains = text.isEmpty ? nil : text }
	}

	@objc private func deletePlacement(_ sender: NSMenuItem) {
		if let id = sender.representedObject as? UUID {
			store.remove(id)
		}
	}

	@objc private func openFile() {
		if !FileManager.default.fileExists(atPath: PlacementStore.file.path) {
			store.save()
		}
		NSWorkspace.shared.open(PlacementStore.file)
	}

	@objc private func reload() {
		if let error = store.load() {
			alert(localized("The saved places file is invalid") + "\n\n\(PlacementStore.file.path)\n\n\(error.localizedDescription)")
		}
	}

	// MARK: Helpers

	private func hasAccess() -> Bool {
		if AXIsProcessTrusted() {
			return true
		}
		alert(localized("Accessibility access is needed to move windows."))
		NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
		return false
	}

	private func alert(_ text: String) {
		let alert = NSAlert()
		alert.messageText = "YouShallNotMove"
		alert.informativeText = text
		NSApp.activate(ignoringOtherApps: true)
		alert.runModal()
	}
}
