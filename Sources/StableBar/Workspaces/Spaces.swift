import AppKit

private struct ManagedDisplay: Decodable {
    let identifier: String
    let currentSpace: ManagedSpace
    let spaces: [ManagedSpace]

    enum CodingKeys: String, CodingKey {
        case identifier = "Display Identifier"
        case currentSpace = "Current Space"
        case spaces = "Spaces"
    }
}

private struct ManagedSpace: Decodable {
    let id: UInt64
    let type: Int

    enum CodingKeys: String, CodingKey {
        case id = "ManagedSpaceID"
        case type
    }
}

private struct SpaceWindow: Decodable {
    let id: Int
    let pid: Int32
    let app: String
    let title: String?
    let layer: Int

    enum CodingKeys: String, CodingKey {
        case id = "kCGWindowNumber"
        case pid = "kCGWindowOwnerPID"
        case app = "kCGWindowOwnerName"
        case title = "kCGWindowName"
        case layer = "kCGWindowLayer"
    }
}

func spacesSnapshot(displays: Data, windows: Data, windowSpaces: [Int: [UInt64]], activeSpace: UInt64,
                    screenUUIDs: [String], bundleIDs: [Int32: String]) throws -> [Workspace] {
    let windows = try PropertyListDecoder().decode([SpaceWindow].self, from: windows)
        .filter { $0.layer == 0 && bundleIDs[$0.pid] != nil }
    let displays = try PropertyListDecoder().decode([ManagedDisplay].self, from: displays)
    return spacesSnapshot(displays: displays, windows: windows, windowSpaces: windowSpaces,
                          activeSpace: activeSpace, screenUUIDs: screenUUIDs, bundleIDs: bundleIDs)
}

private func spacesSnapshot(displays: [ManagedDisplay], windows: [SpaceWindow], windowSpaces: [Int: [UInt64]],
                            activeSpace: UInt64, screenUUIDs: [String], bundleIDs: [Int32: String]) -> [Workspace] {
    var number = 0
    return displays.flatMap { display in
        let monitor = display.identifier == "Main" ? 0 : screenUUIDs.firstIndex(of: display.identifier)
        return display.spaces.filter { $0.type == 0 }.compactMap { space -> Workspace? in
            number += 1
            guard let monitor else { return nil }
            let name = String(number)
            var apps: [WorkspaceApp] = []
            var workspaceWindows: [WorkspaceWindow] = []
            var seen = Set<String>()
            for window in windows where windowSpaces[window.id]?.contains(space.id) == true {
                let app = WorkspaceApp(workspace: name, name: window.app, bundleID: bundleIDs[window.pid]!)
                workspaceWindows.append(WorkspaceWindow(id: window.id, title: window.title ?? "", app: app))
                if seen.insert(app.bundleID).inserted {
                    apps.append(app)
                }
            }
            return Workspace(name: name, isFocused: space.id == activeSpace, isVisible: space.id == display.currentSpace.id,
                             monitor: monitor + 1,
                             apps: apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                             windows: workspaceWindows)
        }
    }
}

private func parseManagedSpace(_ dictionary: [String: Any]) -> ManagedSpace? {
    guard let id = (dictionary["ManagedSpaceID"] as? NSNumber)?.uint64Value,
          let type = (dictionary["type"] as? NSNumber)?.intValue else { return nil }
    return ManagedSpace(id: id, type: type)
}

private func parseManagedDisplays(_ raw: CFArray) -> [ManagedDisplay]? {
    guard let array = raw as? [[String: Any]] else { return nil }
    var displays: [ManagedDisplay] = []
    displays.reserveCapacity(array.count)
    for item in array {
        guard let identifier = item["Display Identifier"] as? String,
              let currentRaw = item["Current Space"] as? [String: Any],
              let current = parseManagedSpace(currentRaw),
              let spacesRaw = item["Spaces"] as? [[String: Any]] else { return nil }
        let spaces = spacesRaw.compactMap(parseManagedSpace)
        guard spaces.count == spacesRaw.count else { return nil }
        displays.append(ManagedDisplay(identifier: identifier, currentSpace: current, spaces: spaces))
    }
    return displays
}

func currentSpaces(copyManagedDisplaySpaces: ((Int32) -> Unmanaged<CFArray>?)? = PrivateAPI.copyManagedDisplaySpaces)
    throws -> [Workspace] {
    guard let connection = PrivateAPI.mainConnectionID?(), let getActiveSpace = PrivateAPI.getActiveSpace,
          let copySpacesForWindows = PrivateAPI.copySpacesForWindows,
          let managedDisplaySpaces = copyManagedDisplaySpaces?(connection)?.takeRetainedValue() else {
        throw CommandFailure(message: "This version of macOS doesn't let StableBar read its Spaces.")
    }
    let bundleIDs = NSWorkspace.shared.runningApplications.reduce(into: [Int32: String]()) { result, app in
        if app.activationPolicy == .regular { result[app.processIdentifier] = app.bundleIdentifier }
    }
    let info = CGWindowListCopyWindowInfo(.excludeDesktopElements, kCGNullWindowID) as? [[String: Any]] ?? []
    var windows: [SpaceWindow] = []
    var windowSpaces: [Int: [UInt64]] = [:]
    for window in info {
        guard let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0,
              let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, bundleIDs[pid] != nil,
              let id = (window[kCGWindowNumber as String] as? NSNumber)?.intValue,
              let app = window[kCGWindowOwnerName as String] as? String else { continue }
        windows.append(SpaceWindow(id: id, pid: pid, app: app, title: window[kCGWindowName as String] as? String, layer: layer))
        windowSpaces[id] = copySpacesForWindows(connection, 7, [id] as CFArray)?.takeRetainedValue() as? [UInt64]
    }
    let screens = NSScreen.screens.map { screen in
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        return CFUUIDCreateString(nil, CGDisplayCreateUUIDFromDisplayID(id).takeRetainedValue()) as String
    }
    let activeSpace = getActiveSpace(connection)
    if let displays = parseManagedDisplays(managedDisplaySpaces) {
        return spacesSnapshot(displays: displays, windows: windows, windowSpaces: windowSpaces,
                              activeSpace: activeSpace, screenUUIDs: screens, bundleIDs: bundleIDs)
    }
    return try spacesSnapshot(
        displays: PropertyListSerialization.data(fromPropertyList: managedDisplaySpaces, format: .binary, options: 0),
        windows: PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0),
        windowSpaces: windowSpaces, activeSpace: activeSpace, screenUUIDs: screens, bundleIDs: bundleIDs)
}

struct DesktopShortcutUnavailable: LocalizedError {
    let number: Int
    var errorDescription: String? {
        "Turn on “Switch to Desktop \(number)” in System Settings → Keyboard → Keyboard Shortcuts → Mission Control."
    }
}

func switchToDesktop(_ number: Int, shortcuts: DesktopShortcuts = DesktopShortcuts()) throws {
    guard let shortcut = shortcuts.shortcut(for: number) else { throw DesktopShortcutUnavailable(number: number) }
    guard AXIsProcessTrusted() else {
        throw CommandFailure(message: "Allow StableBar in System Settings → Privacy & Security → \(MacOSVersion().accessibilityName) to switch Spaces.")
    }
    for keyDown in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.key, keyDown: keyDown) else {
            throw CommandFailure(message: "macOS couldn't send the desktop shortcut. Try switching again.")
        }
        event.flags = CGEventFlags(rawValue: shortcut.modifiers)
        event.post(tap: .cghidEventTap)
    }
}
