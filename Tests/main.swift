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
    }, release: { active.removeValue(forKey: $0) })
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
