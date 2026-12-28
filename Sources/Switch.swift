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
  init?(_ e: AXUIElement) {
    guard str(e, kAXRoleAttribute) == kAXButtonRole, let frame = bounds(e), frame.height >= 50,
      frame.width >= 50, frame.width < 230
    else { return nil }
    element = e
    rect = frame
    labels = ([e] + descendants(e)).flatMap { node in
      ["AXAttributedDescription", kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute].map
      { str(node, $0) }
    }.filter { !$0.isEmpty }
  }
}

private struct Panel: Equatable {
  let window: AXUIElement
  let frame: CGRect
  let tiles: [Tile]
  static func read(_ pid: pid_t) -> Panel? {
    var panels = [Panel]()
    for window in arr(AXUIElementCreateApplication(pid), kAXWindowsAttribute) {
      guard let frame = bounds(window) else { continue }
      var remaining = descendants(window).compactMap(Tile.init).sorted {
        $0.rect.midY < $1.rect.midY
      }
      guard remaining.count >= 2 else { continue }
      var ordered = [Tile]()
      while let first = remaining.first {
        let row = remaining.prefix { $0.rect.midY - first.rect.midY < first.rect.height / 2 }
        ordered += row.sorted { $0.rect.midX < $1.rect.midX }
        remaining.removeFirst(row.count)
      }
      for (i, tile) in ordered.enumerated() {
        guard frame.insetBy(dx: -1, dy: -1).contains(tile.rect),
          !ordered.prefix(i).contains(where: { $0.rect.insetBy(dx: 1, dy: 1).intersects(tile.rect) }
          )
        else { return nil }
      }
      panels.append(Panel(window: window, frame: frame, tiles: ordered))
    }
    return panels.count == 1 ? panels.first : nil
  }

  // Filter by owning process and window, so another app covering a tile cannot supply its label.
  func recognize(_ missing: [Int], pid: pid_t) async throws -> [Int: String] {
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
        .compactMap { $0.topCandidates(1).first }
      if lines.allSatisfy({ $0.confidence >= 0.8 }) {
        results[i] = lines.map(\.string).joined(separator: " ")
      }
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
    guard let pid = systemProcess("ControlCenter"), let panel = Panel.read(pid) else {
      previous = nil
      continue
    }
    guard previous == panel else {
      previous = panel
      continue
    }
    var labels = panel.tiles.map(\.labels)
    let missing = labels.indices.filter { directory.matches(labels[$0]).isEmpty }
    if !missing.isEmpty {
      guard CGPreflightScreenCaptureAccess() else {
        _ = CGRequestScreenCaptureAccess()
        return
          "Some profile labels require local text recognition. Allow Screen Recording in Privacy & Security, relaunch and retry."
      }
      guard let text = try? await panel.recognize(missing, pid: pid) else {
        return "Could not read the system profile menu."
      }
      for i in missing { labels[i] = [text[i] ?? ""] }
    }
    guard let index = directory.target(labels, current: NSUserName(), direction: direction) else {
      return
        "Could not uniquely identify all visible profiles and the current account. No switch requested."
    }
    guard Panel.read(pid) == panel, foreground(),
      AXUIElementPerformAction(panel.tiles[index].element, kAXPressAction as CFString) == .success
    else { return "The menu changed or macOS could not select the profile." }
    return nil
  }
  return "Could not find a stable menu with at least two visible profiles."
}
