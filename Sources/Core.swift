import Carbon
import Foundation

func normalized(_ value: String) -> String {
  value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").folding(
    options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
}

struct Account {
  let login: String
  let full: String
}

enum Direction: Int, CaseIterable {
  case next = 1
  case previous = -1
}

struct Directory {
  private var aliases: [String: Set<String>] = [:]
  init(_ accounts: [Account]) {
    for account in accounts {
      for name in [account.login, account.full] where !normalized(name).isEmpty {
        aliases[normalized(name), default: []].insert(account.login)
      }
    }
  }
  func matches(_ labels: [String]) -> Set<String> {
    labels.reduce(into: Set<String>()) { $0.formUnion(aliases[normalized($1)] ?? []) }
  }
  func target(_ profiles: [[String]], current: String, direction: Direction) -> Int? {
    guard profiles.count > 1 else { return nil }
    var seen = Set<String>()
    var start: Int?
    for (index, labels) in profiles.enumerated() {
      let ids = matches(labels)
      guard ids.count == 1, let id = ids.first, seen.insert(id).inserted else { return nil }
      if id == current { start = index }
    }
    guard let start else { return nil }
    return (start + direction.rawValue + profiles.count) % profiles.count
  }
}

struct Shortcut: Codable, Hashable {
  var code: UInt32
  var modifiers: UInt32
  static let flags: [(String, UInt32)] = [
    ("⌃", UInt32(controlKey)), ("⌥", UInt32(optionKey)), ("⇧", UInt32(shiftKey)),
    ("⌘", UInt32(cmdKey)),
  ]
  static let keys: [(String, UInt32)] =
    [("→", 124), ("←", 123), ("↑", 126), ("↓", 125)]
    + zip(
      "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789",
      [
        0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16,
        6, 29, 18, 19, 20, 21, 23, 22, 26, 28, 25,
      ] as [UInt32]
    ).map { (String($0), $1) }
  var valid: Bool {
    keysContainCode && modifiers & UInt32(controlKey | optionKey | cmdKey) != 0
      && modifiers & ~Self.flags.reduce(UInt32(0)) { $0 | $1.1 } == 0
  }
  private var keysContainCode: Bool { Self.keys.contains { $0.1 == code } }
  var label: String {
    Self.flags.filter { modifiers & $0.1 != 0 }.map { $0.0 }.joined()
      + (Self.keys.first { $0.1 == code }?.0 ?? "?")
  }
}

struct Bindings: Codable, Equatable {
  var next: Shortcut
  var previous: Shortcut
  static let defaults: Bindings = {
    let flags = UInt32(controlKey | optionKey | cmdKey)
    return Bindings(
      next: Shortcut(code: UInt32(kVK_RightArrow), modifiers: flags),
      previous: Shortcut(code: UInt32(kVK_LeftArrow), modifiers: flags))
  }()
  var valid: Bool { next.valid && previous.valid && next != previous }
  static let key = "shortcuts"
  static func load(_ store: UserDefaults) -> Bindings {
    guard let data = store.data(forKey: key),
      let pair = try? JSONDecoder().decode(Self.self, from: data), pair.valid
    else { return defaults }
    return pair
  }
}

// Keep the old registrations until both requested combinations are available.
// Registration IDs belong to keys so swapping directions needs no re-registration.
final class Registry<Token> {
  let register: (Shortcut, UInt32) -> Token?
  let release: (Token) -> Void
  private var live: [Shortcut: (UInt32, Token)] = [:]
  private var serial: UInt32 = 0
  private(set) var pair: Bindings?
  init(register: @escaping (Shortcut, UInt32) -> Token?, release: @escaping (Token) -> Void) {
    self.register = register
    self.release = release
  }
  func direction(_ id: UInt32) -> Direction? {
    guard let pair else { return nil }
    if live[pair.next]?.0 == id { return .next }
    if live[pair.previous]?.0 == id { return .previous }
    return nil
  }
  func apply(_ candidate: Bindings, saveTo store: UserDefaults? = nil) -> String? {
    guard candidate.valid, let data = try? JSONEncoder().encode(candidate) else {
      return "Choose two different shortcuts, each with Control, Option or Command."
    }
    var pending: [Shortcut: (UInt32, Token)] = [:]
    let wanted = [candidate.next, candidate.previous]
    for key in wanted where live[key] == nil {
      serial &+= 1
      guard let token = register(key, serial) else {
        for item in pending.values { release(item.1) }
        return "\(key.label) is unavailable. Check system and app shortcuts."
      }
      pending[key] = (serial, token)
    }
    for (key, item) in live where !wanted.contains(key) {
      release(item.1)
      live.removeValue(forKey: key)
    }
    live.merge(pending) { _, new in new }
    pair = candidate
    store?.set(data, forKey: Bindings.key)
    return nil
  }
}
