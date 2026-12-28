import AppKit
import Carbon

let signature: OSType = 0x4655_5357
let registry = Registry<EventHotKeyRef>(
  register: { key, id in
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      key.code, key.modifiers, EventHotKeyID(signature: signature, id: id),
      GetApplicationEventTarget(), 0, &ref)
    return status == noErr ? ref : nil
  }, release: { UnregisterEventHotKey($0) == noErr })

final class Editor {
  let keys = NSPopUpButton()
  let flags = Shortcut.flags.map { NSButton(checkboxWithTitle: $0.0, target: nil, action: nil) }
  func row(_ name: String) -> [NSView] {
    keys.addItems(withTitles: Shortcut.keys.map { $0.0 })
    keys.setAccessibilityLabel(name + " key")
    for (button, label) in zip(flags, ["Control", "Option", "Shift", "Command"]) {
      button.toolTip = label
      button.setAccessibilityLabel(name + " " + label)
    }
    return [NSTextField(labelWithString: name)] + flags + [keys]
  }
  var value: Shortcut {
    get {
      var mask: UInt32 = 0
      for (button, flag) in zip(flags, Shortcut.flags) where button.state == .on { mask |= flag.1 }
      return Shortcut(code: Shortcut.keys[keys.indexOfSelectedItem].1, modifiers: mask)
    }
    set {
      keys.selectItem(withTitle: Shortcut.keys.first { $0.1 == newValue.code }?.0 ?? "")
      for (button, flag) in zip(flags, Shortcut.flags) {
        button.state = newValue.modifiers & flag.1 == 0 ? .off : .on
      }
    }
  }
}

final class Controller: NSObject, NSApplicationDelegate {
  var item: NSStatusItem!
  var handler: EventHandlerRef?
  var busy = false
  let next = Editor(), previous = Editor()
  let message = NSTextField(wrappingLabelWithString: "")
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 440, height: 230), styleMask: [.titled, .closable],
    backing: .buffered, defer: false)
  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.image = NSImage(
      systemSymbolName: "person.2", accessibilityDescription: "Fast User Switcher")
    let menu = NSMenu()
    for (name, action) in [
      ("Next Account", #selector(forward)), ("Previous Account", #selector(back)),
      ("Settings…", #selector(settings)), ("Quit Fast User Switcher", #selector(quit)),
    ] {
      menu.addItem(withTitle: name, action: action, keyEquivalent: "").target = self
    }
    item.menu = menu
    window.title = "Fast User Switcher Settings"
    window.isReleasedWhenClosed = false
    let grid = NSGridView(views: [next.row("Next"), previous.row("Previous")])
    grid.columnSpacing = 12
    grid.rowSpacing = 10
    let actions = NSStackView(views: [
      NSButton(title: "Reset to Defaults", target: self, action: #selector(reset)),
      NSButton(title: "Apply", target: self, action: #selector(apply)),
    ])
    let stack = NSStackView(views: [
      NSTextField(labelWithString: "Global shortcuts · US keyboard positions"), grid, message,
      actions,
    ])
    stack.orientation = .vertical
    stack.spacing = 14
    message.preferredMaxLayoutWidth = 400
    stack.translatesAutoresizingMaskIntoConstraints = false
    window.contentView!.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: window.contentView!.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: window.contentView!.centerYAnchor),
    ])
    window.center()
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == signature,
          let direction = registry.direction(id.id)
        else { return OSStatus(eventNotHandledErr) }
        controller.start(direction)
        return noErr
      }, 1, &spec, nil, &handler)
    if status != noErr {
      alert("Could not install the keyboard handler. Use the menu to switch.")
      return
    }
    if let error = registry.apply(.load(.standard)) {
      settings()
      message.stringValue = error
    } else if !AXIsProcessTrusted() {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
  }
  func alert(_ text: String) {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "Fast User Switcher"
    alert.informativeText = text
    alert.runModal()
  }
  func start(_ direction: Direction) {
    guard !busy else { return }
    busy = true
    Task { @MainActor in
      let error = await choose(direction)
      if let error { alert(error) }
      busy = false
    }
  }
  @objc func forward() { start(.next) }
  @objc func back() { start(.previous) }
  @objc func quit() { NSApp.terminate(nil) }
  func show(_ pair: Bindings) {
    next.value = pair.next
    previous.value = pair.previous
  }
  @objc func settings() {
    show(registry.pair ?? .load(.standard))
    message.stringValue = registry.failure ?? "Select modifiers and a key for each direction."
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }
  @objc func reset() {
    show(.defaults)
    apply()
  }
  @objc func apply() {
    guard handler != nil else {
      message.stringValue = "Keyboard handler unavailable. Relaunch to retry."
      return
    }
    message.stringValue =
      registry.apply(Bindings(next: next.value, previous: previous.value), saveTo: .standard)
      ?? "Shortcuts saved and active."
  }
}

let app = NSApplication.shared
let controller = Controller()
app.setActivationPolicy(.accessory)
app.delegate = controller
app.run()
