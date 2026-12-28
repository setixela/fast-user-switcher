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
  // Require the leading reading to identify an account. Alternatives can veto it,
  // but never promote a lower-ranked guess. Bound multiline combinations.
  func recognized(_ lines: [[String]]) -> String? {
    guard !lines.isEmpty, lines.count <= 4 else { return nil }
    var phrases = [""]
    var evidence = Set<String>()
    var suffixes = [String]()
    for line in lines {
      guard !line.isEmpty, phrases.count * line.count <= 256 else { return nil }
      phrases = phrases.flatMap { prefix in line.map { prefix + " " + $0 } }
      suffixes = line + suffixes.flatMap { prefix in line.map { prefix + " " + $0 } }
      evidence.formUnion(matches(suffixes))
    }
    guard evidence.count == 1, let first = phrases.first, matches([first]) == evidence
    else { return nil }
    return normalized(first)
  }

  func identities(_ profiles: [[String]]) -> [String]? {
    var ids = [String]()
    for labels in profiles {
      let found = matches(labels)
      guard found.count == 1, let id = found.first, !ids.contains(id) else { return nil }
      ids.append(id)
    }
    return ids
  }

  func target(_ profiles: [[String]], current: String, direction: Direction) -> Int? {
    guard profiles.count > 1, let ids = identities(profiles),
      let start = ids.firstIndex(of: current) else { return nil }
    return (start + direction.rawValue + profiles.count) % profiles.count
  }
}

// Geometry alone cannot distinguish other Control Center modules from profiles.
struct ProfileEvidence {
  let visible: Bool
  let roleDescription: String
  let labels: [String]
}

extension Directory {
  func acceptsPanel(identifier: String, title: String, profiles: [ProfileEvidence]) -> Bool {
    guard identifier == "com.apple.menuextra.user" || normalized(title) == "fast user switching",
      profiles.count >= 2 else { return false }
    var seen = Set<String>()
    for profile in profiles {
      guard profile.visible else { return false }
      let ids = matches(profile.labels)
      if ids.isEmpty {
        guard ["user profile", "user account", "user profile button", "user account button"]
          .contains(normalized(profile.roleDescription)) else { return false }
      } else {
        guard ids.count == 1, let id = ids.first, seen.insert(id).inserted else { return false }
      }
    }
    return true
  }

  func verifiedTarget(_ first: [[String]], _ second: [[String]], current: String,
    direction: Direction) -> Int? {
    guard let ids = identities(first), identities(second) == ids else { return nil }
    return target(second, current: current, direction: direction)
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
  let release: (Token) -> Bool
  private var live: [Shortcut: (UInt32, Token)] = [:]
  private var serial: UInt32 = 0
  private(set) var pair: Bindings?
  init(register: @escaping (Shortcut, UInt32) -> Token?, release: @escaping (Token) -> Bool) {
    self.register = register
    self.release = release
  }
  private(set) var failure: String?

  // A failed release can leave a key reserved until exit. Retain every
  // outstanding token and disable dispatch, including after partial cleanup.
  private func disable(_ pending: [Shortcut: (UInt32, Token)]) -> String {
    live.merge(pending) { _, new in new }
    pair = nil
    let message = "Could not unregister a shortcut. Shortcuts disabled. Quit and relaunch to release keys."
    failure = message
    return message
  }

  func direction(_ id: UInt32) -> Direction? {
    guard let pair else { return nil }
    if live[pair.next]?.0 == id { return .next }
    if live[pair.previous]?.0 == id { return .previous }
    return nil
  }
  func apply(_ candidate: Bindings, saveTo store: UserDefaults? = nil) -> String? {
    if let failure { return failure }
    guard candidate.valid, let data = try? JSONEncoder().encode(candidate) else {
      return "Choose two different shortcuts, each with Control, Option or Command."
    }
    var pending: [Shortcut: (UInt32, Token)] = [:]
    let wanted = [candidate.next, candidate.previous]
    for key in wanted where live[key] == nil {
      serial &+= 1
      guard let token = register(key, serial) else {
        for (key, item) in pending {
          guard release(item.1) else { return disable(pending) }
          pending.removeValue(forKey: key)
        }
        return "\(key.label) is unavailable. Check system and app shortcuts."
      }
      pending[key] = (serial, token)
    }
    for (key, item) in live where !wanted.contains(key) {
      guard release(item.1) else { return disable(pending) }
      live.removeValue(forKey: key)
    }
    live.merge(pending) { _, new in new }
    pair = candidate
    store?.set(data, forKey: Bindings.key)
    return nil
  }
}
