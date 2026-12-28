import Carbon
import Foundation

let accounts = (0..<6).map { Account(login: "id\($0)", full: "Profile \($0)") }
let directory = Directory(accounts)
for n in 2...6 {
  let labels = accounts.prefix(n).map { [$0.full.uppercased(), $0.login] }
  for i in 0..<n {
    precondition(
      directory.target(labels, current: accounts[i].login, direction: .next) == (i + 1) % n)
    precondition(
      directory.target(labels, current: accounts[i].login, direction: .previous) == (i + n - 1) % n)
  }
}
for invalid in [
  [], [["id0"]], [["id1"], ["id2"]], [["id0"], ["id0"]], [["id0"], ["id1"], ["Profile 1"]],
  [["id0"], ["id1"], ["unknown"]], [["id0"], ["id1", "id2"]],
] as [[[String]]] {
  precondition(directory.target(invalid, current: "id0", direction: .next) == nil)
}
for ambiguous in ["Profile 1", "ID1", "profile   1"] {
  let collision = Directory(accounts + [Account(login: "extra", full: ambiguous)])
  precondition(
    collision.target([["id0"], [ambiguous]], current: "id0", direction: .previous) == nil)
}
precondition(normalized("É-1") != normalized("E1"))
print("Cycle and identity checks passed")

func testRegistration() {
  let suite = "local.fastuserswitcher.tests." + UUID().uuidString
  let store = UserDefaults(suiteName: suite)!
  defer { store.removePersistentDomain(forName: suite) }
  var active = [UInt32: Shortcut]()
  var taken: Shortcut?
  let registry = Registry<UInt32>(
    register: { key, id in
      guard taken != key, !active.values.contains(key) else { return nil }
      active[id] = key
      return id
    }, release: { active.removeValue(forKey: $0) != nil })
  let defaults = Bindings.defaults
  precondition(defaults.next.label == "⌃⌥⌘→" && defaults.previous.label == "⌃⌥⌘←")
  precondition(Bindings.load(store) == defaults)
  let swapped = Bindings(next: defaults.previous, previous: defaults.next)
  taken = defaults.previous
  precondition(registry.apply(defaults) != nil && active.isEmpty)
  taken = nil
  precondition(registry.apply(defaults) == nil)
  let old = active
  let nextID = active.first { $0.value == defaults.next }!.key
  precondition(registry.direction(nextID) == Direction.next)
  precondition(registry.apply(swapped, saveTo: store) == nil && old == active)
  precondition(registry.direction(nextID) == Direction.previous && Bindings.load(store) == swapped)
  var custom = defaults
  custom.next.code = 125
  custom.previous.code = 126
  taken = custom.previous
  precondition(registry.apply(custom, saveTo: store) != nil)
  precondition(old == active && registry.pair == swapped && Bindings.load(store) == swapped)
  taken = nil
  precondition(registry.apply(custom, saveTo: store) == nil && Bindings.load(store) == custom)
  precondition(registry.direction(nextID) == nil && active.count == 2)
  var invalid = custom
  invalid.next = invalid.previous
  precondition(registry.apply(invalid, saveTo: store) != nil)
  invalid.next.modifiers = UInt32(shiftKey)
  precondition(registry.apply(invalid, saveTo: store) != nil && Bindings.load(store) == custom)
  precondition(registry.apply(defaults, saveTo: store) == nil && Bindings.load(store) == defaults)
  store.set(Data([0]), forKey: Bindings.key)
  precondition(Bindings.load(store) == defaults)
}
testRegistration()
print("Conflict, rollback, swap, persistence and reset checks passed")

func testPanel() {
  func tile(_ labels: [String], role: String = "button", visible: Bool = true) -> ProfileEvidence {
    ProfileEvidence(visible: visible, roleDescription: role, labels: labels)
  }
  let known = tile(["id0"])
  let unknown = tile([], role: "User Profile")
  func accepts(_ tiles: [ProfileEvidence], title: String = "Fast User Switching") -> Bool {
    directory.acceptsPanel(identifier: "", title: title, profiles: tiles)
  }
  precondition(!accepts([known, tile(["id1"])], title: "Control Center"))
  precondition(!accepts([known, tile([])]))
  precondition(!accepts([known, tile(["id1"], visible: false)]))
  precondition(!accepts([known, tile(["id1", "id2"])]))
  precondition(!accepts([known, known]))
  precondition(accepts([known, unknown]) && accepts([unknown, unknown]))
  precondition(directory.recognized([["Profile"], ["1"]]) == "profile 1")
  precondition(directory.recognized([["id1", "id2"]]) == nil)
  precondition(directory.recognized([["unknown", "id1"]]) == nil)
  precondition(directory.recognized([["Profile"], ["1", "2"]]) == nil)
  let first = [["id0"], ["id1"], ["id2"], ["id3"]]
  for changed in [[0, 2, 1, 3], [0, 1, 3, 2], [1, 0, 2, 3]] {
    let second = changed.map { [directory.recognized([["Profile \($0)"]])!] }
    precondition(directory.verifiedTarget(first, second, current: "id0", direction: .next) == nil)
  }
  precondition(directory.verifiedTarget(first, first, current: "id0", direction: .previous) == 3)
}
testPanel()
print("Panel, visibility, OCR conflict and identity recheck checks passed")

func testReleaseFailure(rollback: Bool) {
  let store = UserDefaults(suiteName: "local.fastuserswitcher.tests." + UUID().uuidString)!
  let original = Bindings(next: Bindings.defaults.previous, previous: Bindings.defaults.next)
  defer { store.removeObject(forKey: Bindings.key) }
  var active = Set<UInt32>()
  var releases = 0
  let registry = Registry<UInt32>(
    register: { _, id in
      if rollback && id == 4 { return nil }
      active.insert(id)
      return id
    }, release: { id in
      releases += 1
      if rollback || releases == 2 { return false }
      return active.remove(id) != nil
    })
  precondition(registry.apply(original, saveTo: store) == nil)
  var custom = original
  custom.next.code = 125
  custom.previous.code = 126
  let error = registry.apply(custom, saveTo: store)
  precondition(error?.contains("unregister") == true && registry.pair == nil)
  precondition(active.count == 3 && active.allSatisfy { registry.direction($0) == nil })
  precondition(registry.apply(.defaults, saveTo: store) == error && Bindings.load(store) == original)
}
testReleaseFailure(rollback: true)
testReleaseFailure(rollback: false)
print("Unregister failure checks passed")
