import AppKit

// MARK: - Saved places

/// When a saved place is applied to a window that appears.
enum PlacementTrigger: String, Codable {
	/// Only windows that appear in the first seconds after the app starts.
	case launch
	/// Every new window of the app, at any time.
	case everyWindow
}

/// The place saved for an app's windows. The frame is stored as fractions of the screen's
/// visible area (without the menu bar and the Dock), so it survives resolution changes.
/// A window exactly at its saved place is locked; anywhere else it moves freely.
struct Placement: Codable, Identifiable {
	var id = UUID()
	/// The app's `appID`: its bundle id, or its executable's name when it has none.
	var bundleID: String
	var appName: String
	/// Only windows whose title contains this text. Empty or nil: any window of the app.
	var titleContains: String?
	/// Name of the screen (NSScreen.localizedName). Falls back to the main screen.
	var screen: String?
	var x: Double
	var y: Double
	var width: Double
	var height: Double
	var trigger: PlacementTrigger = .launch
	var enabled = true
	/// When the screen is not connected: true leaves the window where macOS puts it,
	/// false uses the same proportions on another screen.
	var skipIfScreenMissing = false

	init(bundleID: String, appName: String, titleContains: String? = nil, screen: String?,
	     x: Double, y: Double, width: Double, height: Double) {
		self.bundleID = bundleID
		self.appName = appName
		self.titleContains = titleContains
		self.screen = screen
		self.x = x
		self.y = y
		self.width = width
		self.height = height
	}

	/// Keys added in later versions, or left out of a hand-edited file, get their default.
	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
		bundleID = try c.decode(String.self, forKey: .bundleID)
		appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? bundleID
		titleContains = try c.decodeIfPresent(String.self, forKey: .titleContains)
		screen = try c.decodeIfPresent(String.self, forKey: .screen)
		x = try c.decode(Double.self, forKey: .x)
		y = try c.decode(Double.self, forKey: .y)
		width = try c.decode(Double.self, forKey: .width)
		height = try c.decode(Double.self, forKey: .height)
		trigger = try c.decodeIfPresent(PlacementTrigger.self, forKey: .trigger) ?? .launch
		enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
		skipIfScreenMissing = try c.decodeIfPresent(Bool.self, forKey: .skipIfScreenMissing) ?? false
	}

	var hasTitleFilter: Bool {
		!(titleContains ?? "").isEmpty
	}

	func matches(bundleID: String?, title: String?) -> Bool {
		guard enabled, bundleID == self.bundleID else {
			return false
		}
		guard let needle = titleContains, !needle.isEmpty else {
			return true
		}
		return (title ?? "").localizedCaseInsensitiveContains(needle)
	}

	/// "U32J59x, 40%×50% at (10%, 5%)"
	var placementText: String {
		let percent = { (value: Double) in "\(Int((value * 100).rounded()))%" }
		return String(format: localized("%@, %@×%@ at (%@, %@)"),
		              screen ?? localized("main screen"), percent(width), percent(height), percent(x), percent(y))
	}

	var summary: String {
		var text = "\(appName) — \(placementText)"
		if let title = titleContains, !title.isEmpty {
			text = String(format: localized("%@ — title “%@”"), text, title)
		}
		if skipIfScreenMissing, !WindowPlacer.isConnected(screen) {
			text = String(format: localized("%@ — screen missing, skipped"), text)
		}
		return text
	}
}

final class PlacementStore {
	private(set) var placements: [Placement] = []
	private var observers: [() -> Void] = []

	static let folder: URL = {
		if let dir = ProcessInfo.processInfo.environment["YSNM_PLACEMENTS_DIR"] {
			return URL(fileURLWithPath: dir, isDirectory: true)
		}
		return applicationSupport.appendingPathComponent("YouShallNotMove", isDirectory: true)
	}()
	static let file = folder.appendingPathComponent("placements.json")
	/// The rules of Placeur, the app these saved places come from. Imported once.
	private static let placeurFile = applicationSupport.appendingPathComponent("Placeur/rules.json")
	private static var applicationSupport: URL {
		FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
	}

	init() {
		if let error = load() {
			writeLog("saved places: cannot read \(Self.file.path): \(error)")
		}
	}

	/// Called after every change.
	func observe(_ observer: @escaping () -> Void) {
		observers.append(observer)
	}

	/// Reads the file again. Returns the error when the file is invalid: the places stay as they were.
	@discardableResult
	func load() -> Error? {
		defer { notify() }
		guard let data = try? Data(contentsOf: Self.file) else {
			importFromPlaceur()
			return nil
		}
		do {
			placements = try JSONDecoder().decode([Placement].self, from: data)
			return nil
		} catch {
			return error
		}
	}

	private func importFromPlaceur() {
		guard
			ProcessInfo.processInfo.environment["YSNM_PLACEMENTS_DIR"] == nil,
			let data = try? Data(contentsOf: Self.placeurFile),
			let imported = try? JSONDecoder().decode([Placement].self, from: data),
			!imported.isEmpty
		else {
			return
		}
		placements = imported
		save()
		writeLog("saved places: imported \(imported.count) from Placeur")
	}

	func save() {
		do {
			try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
			let encoder = JSONEncoder()
			encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
			try encoder.encode(placements).write(to: Self.file, options: .atomic)
		} catch {
			writeLog("saved places: cannot save: \(error)")
		}
		notify()
	}

	private func notify() {
		observers.forEach { $0() }
	}

	/// The saved place that applies to a window. One with a title filter wins over a generic one.
	func placement(for bundleID: String?, title: String?) -> Placement? {
		let candidates = placements.filter { $0.matches(bundleID: bundleID, title: title) }
		return candidates.first { $0.hasTitleFilter } ?? candidates.first
	}

	func hasPlacement(for bundleID: String?) -> Bool {
		placements.contains { $0.enabled && $0.bundleID == bundleID }
	}

	/// Whether the window is exactly at the place saved for it: the lock holds only those.
	/// `frame` is in window server coordinates. Runs in the event tap: no Accessibility call
	/// unless one of the app's places filters by title.
	func isAtSavedPlace(bundleID: String?, pid: pid_t, frame: CGRect) -> Bool {
		guard let bundleID, hasPlacement(for: bundleID) else {
			return false
		}
		let appKitFrame = WindowPlacer.appKitFrame(fromServer: frame)
		var title: String?
		if placements.contains(where: { $0.enabled && $0.bundleID == bundleID && $0.hasTitleFilter }) {
			title = WindowPlacer.title(ofWindowAt: appKitFrame, pid: pid)
		}
		guard let placement = placement(for: bundleID, title: title),
		      let target = WindowPlacer.targetFrame(for: placement) else {
			return false
		}
		return WindowPlacer.isClose(appKitFrame, target)
	}

	/// Adds a place, or replaces the generic place of the same app (keeping its options).
	func upsert(_ placement: Placement) {
		if let index = placements.firstIndex(where: { $0.id == placement.id }) {
			placements[index] = placement
		} else if !placement.hasTitleFilter,
		          let index = placements.firstIndex(where: { $0.bundleID == placement.bundleID && !$0.hasTitleFilter }) {
			var replaced = placement
			replaced.id = placements[index].id
			replaced.trigger = placements[index].trigger
			replaced.enabled = placements[index].enabled
			replaced.skipIfScreenMissing = placements[index].skipIfScreenMissing
			placements[index] = replaced
		} else {
			placements.append(placement)
		}
		save()
	}

	func update(_ id: UUID, _ change: (inout Placement) -> Void) {
		guard let index = placements.firstIndex(where: { $0.id == id }) else {
			return
		}
		change(&placements[index])
		save()
	}

	/// Sets the frame of a place from a window's current position.
	func move(_ id: UUID, to current: Placement) {
		update(id) {
			$0.screen = current.screen
			$0.x = current.x
			$0.y = current.y
			$0.width = current.width
			$0.height = current.height
		}
	}

	func remove(_ id: UUID) {
		placements.removeAll { $0.id == id }
		save()
	}
}
