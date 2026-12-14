import SwiftUI

struct Preferences: Codable {
  var symbols = Symbol.examples
  var compact = false
  var passthrough = false
  var opacity = 0.88
  var size = 13.0
  var palette = 0
  var dark = true
  var snap = true
  var allSpaces = true
}

@MainActor
final class Store: ObservableObject {
  @Published var prefs: Preferences {
    didSet {
      defaults.set(try? JSONEncoder().encode(prefs), forKey: "preferences")
      changed?()
      if Set(oldValue.symbols.map(\.id)) != Set(prefs.symbols.map(\.id)) { restart() }
    }
  }
  let charts = HistoryCache()
  @Published private(set) var quotes = [String: Quote]()
  @Published private(set) var missing = Set<String>()
  @Published private(set) var now = Date()
  @Published private(set) var failures = 0
  @Published private(set) var loading = true
  var changed: (() -> Void)?
  let provider: QuoteProvider
  let defaults: UserDefaults
  private var loop: Task<Void, Never>?
  var session: Market { Market.session(now) }
  var width: CGFloat { (prefs.compact ? 180 : 350) * prefs.size / 13 }
  var height: CGFloat {
    CGFloat(max(1, min(10, prefs.symbols.count))) * rowHeight + (prefs.compact ? 45 : 77)
  }
  var rowHeight: CGFloat { prefs.size + (prefs.compact ? 12 : 21) }

  init(provider: QuoteProvider = Tencent(), defaults: UserDefaults = .standard) {
    self.provider = provider
    self.defaults = defaults
    prefs =
      (try? JSONDecoder().decode(
        Preferences.self, from: defaults.data(forKey: "preferences") ?? Data())) ?? Preferences()
    charts.onUpdate = { [weak self] in self?.objectWillChange.send() }
  }
  func delayed(_ id: String) -> Bool {
    missing.contains(id) || quotes[id]?.stale(now) == true
  }
  var warning: Bool { prefs.symbols.contains { delayed($0.id) } }
  var status: String {
    if failures > 0 { return "连接异常" }
    if warning { return "行情延迟" }
    if loading && quotes.isEmpty && !prefs.symbols.isEmpty { return "连接中" }
    return session.rawValue
  }

  var trendKey: String {
    guard !prefs.compact else { return "" }
    let bucket = session.active ? Int(now.timeIntervalSince1970 / 60) : 0
    return prefs.symbols.map(\.id).joined(separator: ",") + session.rawValue + String(bucket)
  }

  func trend(_ id: String, period: Period = .minute) -> History? {
    charts.cached(id, period, quote: quotes[id])
  }

  func refreshChart(_ id: String, period: Period) async throws {
    guard let source = provider as? HistoryProvider else { throw URLError(.unsupportedURL) }
    try await charts.refresh(id, period, source: source, quote: quotes[id])
  }

  func loadTrends() async {
    guard !prefs.compact else { return }
    let ids = prefs.symbols.map(\.id)
    await withTaskGroup(of: Void.self) { group in
      var active = 0
      for id in ids {
        if active == 3 {
          await group.next()
          active -= 1
        }
        guard !Task.isCancelled else { return }
        group.addTask { try? await self.refreshChart(id, period: .minute) }
        active += 1
      }
    }
  }

  func restart() {
    loop?.cancel()
    let ids = prefs.symbols.map(\.id)
    quotes = quotes.filter { ids.contains($0.key) }
    missing.formIntersection(ids)
    failures = 0
    loop = Task { [weak self] in
      var due = Date.distantPast
      var previous: Market?
      var settled = false
      while !Task.isCancelled {
        guard let self else { return }
        self.now = Date()
        let phase = self.session
        if !ids.isEmpty && (phase != previous || self.now >= due) {
          if previous != phase { settled = false }
          let start = self.now
          await self.update(ids)
          guard !Task.isCancelled else { return }
          if self.failures > 0 && (phase.active || self.failures <= 3) {
            let delay = min(60, 3 << min(self.failures, 5))
            due = Date().addingTimeInterval(TimeInterval(delay))
          } else if !settled && (phase == .closed || phase == .lunch)
            && (self.warning || previous?.active == true)
          {
            // A close snapshot may still be in transit at the session boundary.
            settled = true
            due = Date().addingTimeInterval(15)
          } else if phase.active {
            due = start.addingTimeInterval(3)
          } else {
            due = .distantFuture
          }
        }
        previous = phase
        // Align idle checks to the next minute without polling the provider.
        let time = Date().timeIntervalSince1970
        let nextMinute = 60 - time.truncatingRemainder(dividingBy: 60)
        let wait = min(nextMinute, max(0.15, due.timeIntervalSinceNow))
        try? await Task.sleep(for: .seconds(ids.isEmpty ? nextMinute : wait))
      }
    }
  }

  func update(_ ids: [String]) async {
    loading = true
    let fresh = (try? await provider.fetch(ids)) ?? [:]
    guard !Task.isCancelled else { return }
    now = Date()
    missing = Set(ids).subtracting(fresh.keys)
    failures = fresh.isEmpty ? failures + 1 : 0
    quotes.merge(fresh) { old, new in old.date > new.date ? old : new }
    loading = false
  }
}
