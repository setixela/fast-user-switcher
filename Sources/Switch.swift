import AppKit
import ApplicationServices
import Carbon
import Foundation
import OpenDirectory
import ScreenCaptureKit
import SystemConfiguration
import Vision

func get(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
  var v: CFTypeRef?
  return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
}
func arr(_ e: AXUIElement, _ key: String) -> [AXUIElement] { get(e, key) as? [AXUIElement] ?? [] }
func str(_ e: AXUIElement, _ key: String) -> String {
  if let s = get(e, key) as? String { return s }
  if let s = get(e, key) as? NSAttributedString { return s.string }
  return ""
}
func descendants(_ e: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
  if depth > 5 { return [] }
  let cs = arr(e, kAXChildrenAttribute)
  return cs + cs.flatMap { descendants($0, depth + 1) }
}
func bounds(_ e: AXUIElement) -> CGRect? {
  guard let p = get(e, kAXPositionAttribute), let s = get(e, kAXSizeAttribute),
    CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
  else { return nil }
  var point = CGPoint.zero
  var size = CGSize.zero
  guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
    AXValueGetValue(s as! AXValue, .cgSize, &size)
  else { return nil }
  return CGRect(origin: point, size: size)
}

private func localDirectory() throws -> Directory {
  let node = try ODNode(session: .default(), name: "/Local/Default")
  let query = try ODQuery(
    node: node, forRecordTypes: kODRecordTypeUsers, attribute: nil, matchType: 0, queryValues: nil,
    returnAttributes: [kODAttributeTypeRecordName, kODAttributeTypeFullName], maximumResults: 0)
  let records = try query.resultsAllowingPartial(false) as? [ODRecord] ?? []
  var accounts = [Account]()
  for record in records {
    guard let login = record.recordName else { continue }
    let names = try record.values(forAttribute: kODAttributeTypeFullName) as? [String] ?? []
    for name in names + [login] { accounts.append(Account(login: login, full: name)) }
  }
  return Directory(accounts)
}

private func systemProcess(_ name: String) -> pid_t? {
  NSWorkspace.shared.runningApplications.first {
    guard $0.bundleURL?.path.hasPrefix("/System/") == true else { return false }
    return $0.bundleIdentifier?.lowercased() == "com.apple." + name.lowercased()
      || $0.localizedName?.replacingOccurrences(of: " ", with: "").lowercased() == name.lowercased()
      || $0.executableURL?.lastPathComponent.lowercased() == name.lowercased()
  }?.processIdentifier
}

private func userMenu() -> AXUIElement? {
  guard let pid = systemProcess("MenuBarAgent") else { return nil }
  let bar = AXUIElementCreateApplication(pid)
  var roots = arr(bar, "AXMenuBars")
  for key in ["AXExtrasMenuBar", kAXMenuBarAttribute] {
    if let m = get(bar, key), CFGetTypeID(m) == AXUIElementGetTypeID() {
      roots.append(m as! AXUIElement)
    }
  }
  roots += arr(bar, kAXChildrenAttribute) + arr(bar, kAXWindowsAttribute)
  for root in roots {
    if let item = ([root] + descendants(root)).first(where: {
      str($0, kAXIdentifierAttribute) == "com.apple.menuextra.user"
    }) {
      return item
    }
  }
  return nil
}

private struct Tile: Equatable {
  let element: AXUIElement
  let rect: CGRect
  let labels: [String]
  let roleDescription: String
  init?(_ e: AXUIElement) {
    guard str(e, kAXRoleAttribute) == kAXButtonRole, let frame = bounds(e), frame.height >= 50,
      frame.width >= 50, frame.width < 230
    else { return nil }
    roleDescription = str(e, kAXRoleDescriptionAttribute)
    element = e
    rect = frame
    labels = ([e] + descendants(e)).flatMap { node in
      ["AXAttributedDescription", kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute].map
      { str(node, $0) }
    }.filter { !$0.isEmpty }
  }
  // Reject obscured and clipped controls. A hit may land on the avatar
  // or text inside the button.
  func visible(in window: AXUIElement) -> Bool {
    guard get(element, kAXEnabledAttribute) as? Bool == true else { return false }
    var actions: CFArray?
    guard AXUIElementCopyActionNames(element, &actions) == .success,
      (actions as? [String])?.contains(kAXPressAction) == true else { return false }
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
      Float(rect.midX), Float(rect.midY), &hit) == .success, var node = hit
    else { return false }
    var found = false
    for _ in 0..<16 {
      guard get(node, "AXHidden") as? Bool != true, get(node, "AXVisible") as? Bool != false
      else { return false }
      if CFEqual(node, element) { found = true }
      if CFEqual(node, window) { return found }
      if found, let clip = bounds(node), !clip.contains(rect) { return false }
      guard let parent = get(node, kAXParentAttribute),
        CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
      node = parent as! AXUIElement
    }
    return false
  }
}

private struct Panel: Equatable {
  let window: AXUIElement
  let frame: CGRect
  let tiles: [Tile]
  static func read(_ pid: pid_t, _ directory: Directory) -> Panel? {
    let windows = arr(AXUIElementCreateApplication(pid), kAXWindowsAttribute)
    guard windows.count == 1, let window = windows.first, let frame = bounds(window)
    else { return nil }
    var remaining = descendants(window).compactMap(Tile.init).sorted {
      $0.rect.midY < $1.rect.midY
    }
    guard remaining.count >= 2 else { return nil }
    var ordered = [Tile]()
    while let first = remaining.first {
      let row = remaining.prefix { $0.rect.midY - first.rect.midY < first.rect.height / 2 }
      ordered += row.sorted { $0.rect.midX < $1.rect.midX }
      remaining.removeFirst(row.count)
    }
    for (i, tile) in ordered.enumerated() {
      guard frame.contains(tile.rect),
        !ordered.prefix(i).contains(where: { $0.rect.insetBy(dx: 1, dy: 1).intersects(tile.rect) }
        )
      else { return nil }
    }
    guard get(window, kAXMinimizedAttribute) as? Bool != true,
      directory.acceptsPanel(identifier: str(window, kAXIdentifierAttribute),
        title: str(window, kAXTitleAttribute), profiles: ordered.map {
          ProfileEvidence(visible: $0.visible(in: window), roleDescription: $0.roleDescription,
            labels: $0.labels)
        }) else { return nil }
    return Panel(window: window, frame: frame, tiles: ordered)
  }

  // Filter by owning process and window, so another app covering a tile cannot supply its label.
  func recognize(_ missing: [Int], pid: pid_t, directory: Directory) async throws -> [Int: String] {
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    let windows = content.windows.filter {
      $0.owningApplication?.processID == pid && $0.frame.equalTo(frame)
    }
    guard windows.count == 1, let source = windows.first else { return [:] }
    let filter = SCContentFilter(desktopIndependentWindow: source)
    let config = SCStreamConfiguration()
    config.ignoreShadowsSingleWindow = true
    config.width = Int(frame.width * 2)
    config.height = Int(frame.height * 2)
    guard foreground(), Panel.read(pid, directory) == self else { return [:] }
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
    var results = [Int: String]()
    for i in missing {
      let rect = tiles[i].rect.offsetBy(dx: -frame.minX, dy: -frame.minY).applying(
        CGAffineTransform(scaleX: 2, y: 2))
      guard let crop = image.cropping(to: rect) else { continue }
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = false
      try VNImageRequestHandler(cgImage: crop).perform([request])
      let lines = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        .map { $0.topCandidates(10) }
      guard lines.allSatisfy({ ($0.first?.confidence ?? 0) >= 0.8 }),
        let name = directory.recognized(lines.map { $0.map(\.string) })
      else { return [:] }
      results[i] = name
    }
    return results
  }
}

private func foreground() -> Bool {
  SCDynamicStoreCopyConsoleUser(nil, nil, nil) as String? == NSUserName()
}

func choose(_ direction: Direction) async -> String? {
  guard foreground() else { return nil }
  guard AXIsProcessTrusted() else {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    return "Allow Fast User Switcher in Privacy & Security → Accessibility, then retry."
  }
  guard let directory = try? localDirectory() else {
    return "Could not read the local account directory."
  }
  guard let menu = userMenu(), foreground(),
    AXUIElementPerformAction(menu, kAXPressAction as CFString) == .success
  else {
    return
      "Enable Fast User Switching in System Settings → Menu Bar and make sure its icon is visible."
  }
  var previous: Panel?
  for _ in 0..<15 {
    try? await Task.sleep(nanoseconds: 150_000_000)
    guard let pid = systemProcess("ControlCenter"), let panel = Panel.read(pid, directory) else {
      previous = nil
      continue
    }
    guard previous == panel else {
      previous = panel
      continue
    }
    guard foreground() else { return nil }
    let missing = panel.tiles.indices.filter { directory.matches(panel.tiles[$0].labels).isEmpty }
    if !missing.isEmpty && !CGPreflightScreenCaptureAccess() {
      _ = CGRequestScreenCaptureAccess()
      return
        "Some profile labels require local text recognition. Allow Screen Recording in Privacy & Security, relaunch and retry."
    }
    func resolve(_ snapshot: Panel) async throws -> [[String]]? {
      var labels = snapshot.tiles.map(\.labels)
      if !missing.isEmpty {
        let text = try await snapshot.recognize(missing, pid: pid, directory: directory)
        for i in missing {
          guard let name = text[i] else { return nil }
          labels[i] = [name]
        }
      }
      return labels
    }
    // AX handles can be reused while the displayed names change. Repeat
    // recognition even when all handles and frames compare equal.
    guard let first = try? await resolve(panel),
      let secondPanel = Panel.read(pid, directory), secondPanel == panel,
      let second = try? await resolve(secondPanel),
      let index = directory.verifiedTarget(first, second, current: NSUserName(), direction: direction),
      let fresh = Panel.read(pid, directory), fresh == secondPanel, foreground(),
      AXUIElementPerformAction(fresh.tiles[index].element, kAXPressAction as CFString) == .success
    else { return "Could not verify stable profile identities or select the profile." }
    return nil
  }
  return "Could not find a stable menu with at least two visible profiles."
}
