import AppKit
import SwiftUI

// MARK: - Model

enum WindowStatus {
	/// At its saved place: the lock holds it.
	case inPlace
	/// Away from its saved place: it moves freely.
	case moved
	case noPlace
	/// The saved place's screen is missing and the place says to skip.
	case screenMissing

	var label: String {
		switch self {
		case .inPlace: return localized("In place, locked")
		case .moved: return localized("Moved")
		case .noPlace: return localized("No saved place")
		case .screenMissing: return localized("Screen missing")
		}
	}

	var color: Color {
		switch self {
		case .inPlace: return .green
		case .moved: return .orange
		case .noPlace: return .gray
		case .screenMissing: return .purple
		}
	}
}

struct ScreenInfo: Identifiable {
	let id: String
	let name: String
	let frame: CGRect
}

/// An open window of another app, where it is now and where its saved place is.
struct WindowInfo: Identifiable {
	let id: String
	let element: AXUIElement
	let app: NSRunningApplication
	let title: String
	/// AppKit coordinates.
	let frame: CGRect
	/// The current position as a place: what Save would keep.
	let current: Placement
	let placement: Placement?
	/// Where the saved place puts the window, AppKit coordinates.
	let target: CGRect?
	let status: WindowStatus
	/// Stacking order on screen: 0 is the front-most window.
	var depth = Int.max

	var appName: String {
		app.localizedName ?? app.bundleIdentifier ?? "?"
	}

	/// Windows with the same key save into the same place, so only one of them can be checked.
	var placeKey: String {
		placement.map { $0.id.uuidString } ?? "new:\(current.bundleID)"
	}
}

final class PlacesModel: ObservableObject {
	@Published private(set) var windows: [WindowInfo] = []
	@Published private(set) var screens: [ScreenInfo] = []
	@Published private(set) var selected: Set<String> = []
	@Published var hovered: String?

	private let store: PlacementStore

	init(store: PlacementStore) {
		self.store = store
	}

	func refresh() {
		screens = NSScreen.screens.enumerated().map { index, screen in
			ScreenInfo(id: "\(index)-\(screen.localizedName)", name: screen.localizedName, frame: screen.frame)
		}
		let ownPid = ProcessInfo.processInfo.processIdentifier
		let order = Self.stackingOrder()
		var list: [WindowInfo] = []
		for app in NSWorkspace.shared.runningApplications
		where app.activationPolicy == .regular && app.processIdentifier != ownPid && app.bundleIdentifier != nil {
			for (index, window) in WindowPlacer.windows(of: app.processIdentifier).enumerated() {
				guard
					WindowPlacer.isStandardWindow(window), !WindowPlacer.isMinimized(window), !WindowPlacer.isFullScreen(window),
					let frame = WindowPlacer.frame(of: window),
					let current = WindowPlacer.capture(window: window, app: app)
				else {
					continue
				}
				let title = WindowPlacer.title(of: window) ?? ""
				let placement = store.placement(for: app.bundleIdentifier, title: title)
				let target = placement.flatMap(WindowPlacer.targetFrame)
				let status: WindowStatus
				if placement == nil {
					status = .noPlace
				} else if let target {
					status = WindowPlacer.isClose(frame, target) ? .inPlace : .moved
				} else {
					status = .screenMissing
				}
				var info = WindowInfo(id: "\(app.processIdentifier)-\(index)", element: window, app: app, title: title,
				                      frame: frame, current: current, placement: placement, target: target, status: status)
				info.depth = order[StackKey(pid: app.processIdentifier, frame: frame)] ?? .max
				list.append(info)
			}
		}
		windows = list.sorted { ($0.appName.localizedLowercase, $0.title) < ($1.appName.localizedLowercase, $1.title) }
		selected.formIntersection(Set(windows.map(\.id)))
	}

	private struct StackKey: Hashable {
		let pid: pid_t
		let x, y, width, height: Int

		init(pid: pid_t, frame: CGRect) {
			self.pid = pid
			x = Int(frame.minX.rounded())
			y = Int(frame.minY.rounded())
			width = Int(frame.width.rounded())
			height = Int(frame.height.rounded())
		}
	}

	/// Front-to-back order of the windows on screen, matched to Accessibility windows by app and
	/// frame: the window server doesn't give Accessibility elements.
	private static func stackingOrder() -> [StackKey: Int] {
		guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
			as? [[String: Any]] else {
			return [:]
		}
		var order: [StackKey: Int] = [:]
		for (index, info) in list.enumerated() {
			guard
				(info[kCGWindowLayer as String] as? Int) == 0,
				let pid = info[kCGWindowOwnerPID as String] as? pid_t,
				let bounds = info[kCGWindowBounds as String] as? NSDictionary,
				let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
			else {
				continue
			}
			let key = StackKey(pid: pid, frame: WindowPlacer.appKitFrame(fromServer: frame))
			if order[key] == nil {
				order[key] = index
			}
		}
		return order
	}

	func isSelected(_ window: WindowInfo) -> Bool {
		selected.contains(window.id)
	}

	func toggle(_ window: WindowInfo) {
		if selected.contains(window.id) {
			selected.remove(window.id)
		} else {
			selected.subtract(windows.filter { $0.placeKey == window.placeKey }.map(\.id))
			selected.insert(window.id)
		}
	}

	func selectMoved() {
		var keys = Set<String>()
		selected = []
		for window in windows where window.status == .moved && !keys.contains(window.placeKey) {
			keys.insert(window.placeKey)
			selected.insert(window.id)
		}
	}

	func clearSelection() {
		selected = []
	}

	var movedCount: Int {
		windows.filter { $0.status == .moved }.count
	}

	/// Puts windows back at their saved place, where the lock holds them again.
	func putBack(_ list: [WindowInfo]) {
		for window in list where window.status == .moved {
			if let placement = window.placement {
				WindowPlacer.apply(placement, to: window.element)
			}
		}
		// Apps take a moment to finish moving.
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
			self?.refresh()
		}
	}

	/// Saves the current position of the checked windows: their place, or a new one.
	@discardableResult
	func saveSelected() -> Int {
		let chosen = windows.filter { selected.contains($0.id) }
		for window in chosen {
			if let placement = window.placement {
				store.move(placement.id, to: window.current)
			} else {
				store.upsert(window.current)
			}
		}
		writeLog("saved places: saved \(chosen.count) from the window")
		selected = []
		refresh()
		return chosen.count
	}
}

// MARK: - Window

final class PlacesWindowController: NSWindowController, NSWindowDelegate {
	let model: PlacesModel

	init(store: PlacementStore) {
		model = PlacesModel(store: store)
		let window = NSWindow(contentViewController: NSHostingController(rootView: PlacesView(model: model)))
		window.title = localized("Windows and Saved Places")
		window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
		window.setContentSize(NSSize(width: 960, height: 700))
		window.minSize = NSSize(width: 680, height: 500)
		window.isReleasedWhenClosed = false
		window.setFrameAutosaveName("PlacesWindow")
		super.init(window: window)
		window.delegate = self
	}

	required init?(coder: NSCoder) {
		fatalError("not used")
	}

	var isVisible: Bool {
		window?.isVisible ?? false
	}

	func show() {
		model.refresh()
		// In the Dock and in ⌘-Tab while the window is open.
		NSApp.setActivationPolicy(.regular)
		if window?.isVisible == false {
			window?.center()
		}
		showWindow(nil)
		NSApp.activate(ignoringOtherApps: true)
	}

	func windowDidBecomeKey(_ notification: Notification) {
		model.refresh()
	}

	func windowWillClose(_ notification: Notification) {
		NSApp.setActivationPolicy(.accessory)
	}
}

// MARK: - Views

struct PlacesView: View {
	@ObservedObject var model: PlacesModel
	@State private var message: String?

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			HStack {
				Text(localized("Check the windows whose current position you want to save. A window at its saved place is locked."))
					.foregroundStyle(.secondary)
				Spacer()
				Button {
					model.refresh()
				} label: {
					Label(localized("Refresh"), systemImage: "arrow.clockwise")
				}
			}

			ScreenMap(model: model)
				.frame(minHeight: 220, idealHeight: 280)
				.background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))

			Legend()

			List(model.windows) { window in
				WindowRow(window: window, selected: model.isSelected(window),
				          toggle: { model.toggle(window) }, putBack: { model.putBack([window]) })
					.onHover { inside in hover(window, inside) }
					.listRowBackground(model.hovered == window.id ? Color.accentColor.opacity(0.08) : Color.clear)
			}
			.listStyle(.inset(alternatesRowBackgrounds: false))
			.frame(minHeight: 160)
			.overlay {
				if model.windows.isEmpty {
					Text(AXIsProcessTrusted() ? localized("No open windows") : localized("Waiting for Accessibility access…"))
						.foregroundStyle(.secondary)
				}
			}

			HStack {
				Button(localized("Check Moved Windows")) { model.selectMoved() }
					.disabled(model.movedCount == 0)
				Button(localized("Uncheck All")) { model.clearSelection() }
					.disabled(model.selected.isEmpty)
				Spacer()
				Button {
					model.putBack(model.windows)
				} label: {
					Label(putBackTitle, systemImage: "arrow.uturn.backward")
				}
				.disabled(model.movedCount == 0)
				.help(localized("Put all moved windows back at their saved place"))
				if let message {
					Text(message).foregroundStyle(.secondary)
				}
				Button(saveTitle) {
					let count = model.saveSelected()
					message = String(format: localized(count > 1 ? "%d positions saved" : "%d position saved"), count)
					DispatchQueue.main.asyncAfter(deadline: .now() + 3) { message = nil }
				}
				.keyboardShortcut(.defaultAction)
				.disabled(model.selected.isEmpty)
			}
		}
		.padding(16)
	}

	private var putBackTitle: String {
		switch model.movedCount {
		case 0: return localized("Put the Moved Windows Back")
		case 1: return localized("Put the Moved Window Back")
		default: return String(format: localized("Put the %d Moved Windows Back"), model.movedCount)
		}
	}

	private var saveTitle: String {
		switch model.selected.count {
		case 0: return localized("Save")
		case 1: return localized("Save 1 Position")
		default: return String(format: localized("Save %d Positions"), model.selected.count)
		}
	}

	private func hover(_ window: WindowInfo, _ inside: Bool) {
		if inside {
			model.hovered = window.id
		} else if model.hovered == window.id {
			model.hovered = nil
		}
	}
}

struct Legend: View {
	var body: some View {
		HStack(spacing: 16) {
			ForEach([WindowStatus.inPlace, .moved, .noPlace, .screenMissing], id: \.label) { status in
				HStack(spacing: 5) {
					RoundedRectangle(cornerRadius: 2).fill(status.color.opacity(0.35))
						.overlay(RoundedRectangle(cornerRadius: 2).stroke(status.color))
						.frame(width: 14, height: 10)
					Text(status.label)
				}
			}
			HStack(spacing: 5) {
				RoundedRectangle(cornerRadius: 2)
					.stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
					.frame(width: 14, height: 10)
				Text(localized("Saved place (hover)"))
			}
		}
		.font(.caption)
		.foregroundStyle(.secondary)
	}
}

struct WindowRow: View {
	let window: WindowInfo
	let selected: Bool
	let toggle: () -> Void
	let putBack: () -> Void

	var body: some View {
		HStack(spacing: 10) {
			Toggle("", isOn: Binding(get: { selected }, set: { _ in toggle() }))
				.toggleStyle(.checkbox)
				.labelsHidden()
			if let icon = window.app.icon {
				Image(nsImage: icon).resizable().frame(width: 22, height: 22)
			}
			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 6) {
					Text(window.appName).fontWeight(.medium)
					if !window.title.isEmpty {
						Text(window.title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
					}
				}
				Text(String(format: localized("Now: %@"), window.current.placementText))
					.font(.caption).foregroundStyle(.secondary)
				if let placement = window.placement, window.status != .inPlace {
					Text(String(format: localized("Saved: %@"), placement.placementText))
						.font(.caption).foregroundStyle(.secondary)
				}
			}
			Spacer()
			if window.status == .moved {
				Button(action: putBack) {
					Label(localized("Put Back"), systemImage: "arrow.uturn.backward")
				}
				.controlSize(.small)
				.help(localized("Put this window back at its saved place"))
			}
			Text(window.status.label)
				.font(.caption.weight(.medium))
				.padding(.horizontal, 8)
				.padding(.vertical, 3)
				.background(Capsule().fill(window.status.color.opacity(0.18)))
				.foregroundStyle(window.status.color)
		}
		.padding(.vertical, 3)
		.contentShape(Rectangle())
		.onTapGesture(perform: toggle)
	}
}

/// All the screens to scale, with each window on them in its stacking order.
struct ScreenMap: View {
	@ObservedObject var model: PlacesModel

	var body: some View {
		GeometryReader { geometry in
			let union = model.screens.reduce(CGRect.null) { $0.union($1.frame) }
			if union.isNull || union.width == 0 {
				Color.clear
			} else {
				let padding: CGFloat = 14
				let scale = min((geometry.size.width - 2 * padding) / union.width,
				                (geometry.size.height - 2 * padding) / union.height)
				let offsetX = (geometry.size.width - union.width * scale) / 2
				let offsetY = (geometry.size.height - union.height * scale) / 2
				let map: (CGRect) -> CGRect = { rect in
					CGRect(x: offsetX + (rect.minX - union.minX) * scale,
					       y: offsetY + (union.maxY - rect.maxY) * scale, // AppKit y goes up, the view's goes down.
					       width: rect.width * scale, height: rect.height * scale)
				}

				ZStack(alignment: .topLeading) {
					ForEach(model.screens) { screen in
						let rect = map(screen.frame)
						RoundedRectangle(cornerRadius: 4)
							.fill(Color.primary.opacity(0.06))
							.overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.3)))
							.frame(width: rect.width, height: rect.height)
							.offset(x: rect.minX, y: rect.minY)
					}

					ForEach(ordered) { window in
						windowBox(window, map(window.frame))
					}

					// Screen names stay readable above the windows.
					ForEach(model.screens) { screen in
						let rect = map(screen.frame)
						Text(screen.name)
							.font(.caption2.weight(.medium))
							.padding(.horizontal, 5)
							.padding(.vertical, 2)
							.background(Capsule().fill(Color.black.opacity(0.55)))
							.foregroundStyle(.white)
							.padding(4)
							.frame(width: rect.width, height: rect.height, alignment: .bottomTrailing)
							.offset(x: rect.minX, y: rect.minY)
							.allowsHitTesting(false)
					}

					if let window = model.windows.first(where: { $0.id == model.hovered }), let target = window.target,
					   window.status == .moved {
						let rect = map(target)
						RoundedRectangle(cornerRadius: 3)
							.stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
							.frame(width: rect.width, height: rect.height)
							.offset(x: rect.minX, y: rect.minY)
							.allowsHitTesting(false)
					}
				}
			}
		}
	}

	/// Back to front: the real stacking order, then checked and hovered windows on top.
	private var ordered: [WindowInfo] {
		model.windows.sorted { (rank($0), -$0.depth) < (rank($1), -$1.depth) }
	}

	private func rank(_ window: WindowInfo) -> Int {
		(model.isSelected(window) ? 1 : 0) + (model.hovered == window.id ? 2 : 0)
	}

	private func windowBox(_ window: WindowInfo, _ rect: CGRect) -> some View {
		let selected = model.isSelected(window)
		let hovered = model.hovered == window.id
		// Opaque, like real windows: the one on top hides those under it.
		return RoundedRectangle(cornerRadius: 3)
			.fill(Color(nsColor: .windowBackgroundColor))
			.overlay(RoundedRectangle(cornerRadius: 3).fill(window.status.color.opacity(hovered ? 0.5 : 0.3)))
			.overlay(
				RoundedRectangle(cornerRadius: 3)
					.stroke(selected ? Color.accentColor : window.status.color, lineWidth: selected ? 2.5 : 1)
			)
			.overlay(alignment: .topLeading) {
				HStack(spacing: 3) {
					if selected {
						Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
					} else if window.status == .inPlace {
						Image(systemName: "lock.fill").foregroundStyle(window.status.color)
					}
					Text(window.appName).lineLimit(1)
				}
				.font(.system(size: 10, weight: .medium))
				.padding(3)
			}
			.clipped()
			.frame(width: max(rect.width, 4), height: max(rect.height, 4))
			.contentShape(Rectangle())
			.onTapGesture { model.toggle(window) }
			.onHover { inside in
				if inside {
					model.hovered = window.id
				} else if model.hovered == window.id {
					model.hovered = nil
				}
			}
			.help("\(window.appName)\(window.title.isEmpty ? "" : " — \(window.title)") · \(window.status.label)")
			.offset(x: rect.minX, y: rect.minY)
	}
}
