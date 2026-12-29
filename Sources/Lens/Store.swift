import SwiftUI

struct Preferences: Codable {
  var symbols = Symbol.examples
  var indices: [Symbol] { symbols.filter { Symbol.isIndex($0.id) } }
  var securities: [Symbol] { symbols.filter { !Symbol.isIndex($0.id) } }
  var indexColumns: Int { compact ? 2 : 3 }
  var indexHeight: CGFloat { indices.isEmpty ? 0 : (compact ? 3.0 : 5.0) * size + 14 }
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
      let prior = Set(oldValue.symbols.map(\.id))
      let current = Set(prefs.symbols.map(\.id))
      if prior != current { symbolsChanged(from: prior, to: current) }
    }
  }
  @Published private(set) var flow = MarketFlow()
  private var flowTask: Task<Void, Never>?
  private var recordedSlot: Int?
  private let marketHistory: (String, String) async -> MarketFlow.Days
  let charts: HistoryCache
  let disk: MarketDisk?
  @Published private(set) var quotes = [String: Quote]()
  @Published private(set) var missing = Set<String>()
  @Published private(set) var now = Date()
  @Published private(set) var failures = 0
  @Published private(set) var loading = true
  private var received = false
  @Published private var repairGeneration = 0
  var changed: (() -> Void)?
  let provider: QuoteProvider
  let defaults: UserDefaults
  private var loop: Task<Void, Never>?
  private var additions: [String: Task<Void, Never>] = [:]
  private let clock: () -> Date
  private var quiet: Bool { session == .closed || session == .off || session == .early }

  var session: Market { Market.session(now) }
  var width: CGFloat { (prefs.compact ? 180 : 350) * prefs.size / 13 }
  var height: CGFloat {
    let rows = prefs.symbols.isEmpty ? 1 : min(10, prefs.securities.count)
    return CGFloat(rows) * rowHeight + prefs.indexHeight + (prefs.compact ? 67 : 103)
  }
  var rowHeight: CGFloat { prefs.size + (prefs.compact ? 12 : 21) }

  init(
    provider: QuoteProvider? = nil, defaults: UserDefaults = .standard,
    clock: @escaping () -> Date = Date.init,
    cache: MarketDisk? = nil, marketHistory: ((String, String) async -> MarketFlow.Days)? = nil
  ) {
    self.clock = clock
    let disk = cache ?? (defaults === UserDefaults.standard ? MarketDisk.standard() : nil)
    self.disk = disk
    flow = disk?.read("market.flow.v1") ?? MarketFlow()
    self.charts = HistoryCache(disk: disk)
    let chosen = provider ?? Router(disk: disk, clock: clock)
    self.provider = chosen
    self.marketHistory =
      marketHistory ?? { id, day in await (chosen as? Router)?.marketHistory(id, day: day) ?? [:] }
    self.defaults = defaults
    prefs =
      (try? JSONDecoder().decode(
        Preferences.self, from: defaults.data(forKey: "preferences") ?? Data())) ?? Preferences()
    now = clock()
    for symbol in prefs.symbols {
      if let q: Quote = disk?.read("quote." + symbol.id) {
        quotes[symbol.id] = q
        charts.record(q)
      }
    }
    charts.onUpdate = { [weak self] in self?.objectWillChange.send() }
  }
  func delayed(_ id: String) -> Bool {
    missing.contains(id) || quotes[id]?.stale(now) == true
  }
  var warning: Bool { !prefs.symbols.isEmpty && prefs.symbols.allSatisfy { delayed($0.id) } }
  var status: String {
    if quiet && !loading && failures > 0 { return "数据未齐" }
    if failures >= 3 { return "连接异常" }
    if failures > 0 { return "重试中" }
    if loading && !quotes.isEmpty && !received { return "本地缓存" }
    if warning { return "行情延迟" }
    if loading && quotes.isEmpty && !prefs.symbols.isEmpty { return "连接中" }
    return session.rawValue
  }

  var trendKey: String {
    guard !prefs.compact && !quiet else { return "" }
    // Checking the in-memory deadline does not trigger a download on a cache hit.
    let bucket =
      session.active ? Int(now.timeIntervalSince1970 / 60) : Int(now.timeIntervalSince1970 / 300)
    return prefs.symbols.map(\.id).joined(separator: ",") + session.rawValue + String(bucket) + "-"
      + String(repairGeneration)
  }

  func trend(_ id: String, period: Period = .minute) -> History? {
    charts.cached(id, period, quote: quotes[id])
  }

  func refreshChart(_ id: String, period: Period, force: Bool = false, preview: Quote? = nil)
    async throws
  {
    guard let source = provider as? HistoryProvider else { throw URLError(.unsupportedURL) }
    try await charts.refresh(
      id, period, source: source, now: clock(), quote: quotes[id] ?? preview, force: force)
  }

  func loadTrends() async {
    guard !prefs.compact, Market.session(clock()).allowsTrends else { return }
    await downloadMinutes(prefs.symbols.map(\.id), automatic: true)
  }

  private func downloadMinutes(_ ids: [String], automatic: Bool = false) async {
    await withTaskGroup(of: Void.self) { group in
      var active = 0
      for id in ids {
        if active == 3 {
          await group.next()
          active -= 1
        }
        guard !Task.isCancelled, !automatic || Market.session(clock()).allowsTrends else { return }
        group.addTask { try? await self.refreshChart(id, period: .minute, force: !automatic) }
        active += 1
      }
    }
  }

  private func hasClosingPrice(_ id: String, on day: Date) -> Bool {
    guard let q = quotes[id] else { return false }
    return Market.calendar.isDate(q.date, inSameDayAs: day) && Market.session(q.date) == .closed
  }

  // Persist a per-symbol budget for the closing pass. Neither wake notifications
  // nor relaunches should reset it when a service cannot provide a final bar.
  func settleClose(_ ids: [String]) async -> TimeInterval? {
    let day = clock()
    guard Market.session(day) == .closed else { return nil }
    let sinceClose = day.timeIntervalSince(Market.calendar.startOfDay(for: day)) - 15 * 3600
    if sinceClose < 15 { return 15 - sinceClose }
    let stamp = History.tradingDay.string(from: day)
    var counts = closingBudget(day: stamp)
    let needed = ids.filter {
      counts[$0, default: 0] < 2
        && (!hasClosingPrice($0, on: day) || !charts.hasClosingChart($0, on: day))
    }
    guard !needed.isEmpty else { return nil }
    let health = await (provider as? Router)?.health ?? [:]
    func resume(_ channel: Channel) -> Date {
      let dates = channel.order.map {
        health[Route(feed: $0, channel: channel)]?.until ?? .distantPast
      }
      return dates.min() ?? .distantPast
    }
    // Do not charge a chart attempt to an existing symbol just because
    // another symbol can fetch a quote while both chart feeds are paused.
    func available(_ id: String) -> Date {
      if !hasClosingPrice(id, on: day) { return resume(.quotes) }
      return resume(.minute)
    }
    let ready = needed.filter { available($0) <= day }
    if ready.isEmpty { return (needed.map(available).min() ?? day).timeIntervalSince(day) + 10 }
    let wait = defaults.double(forKey: "nextCloseAttempt") - day.timeIntervalSince1970
    if wait > 0 && wait <= 60 { return wait }
    for id in ready { counts[id, default: 0] += 1 }
    defaults.set(counts, forKey: "closingBudget")
    defaults.set(stamp, forKey: "closeDay")
    defaults.set(day.addingTimeInterval(60).timeIntervalSince1970, forKey: "nextCloseAttempt")
    let prices = ready.filter { !hasClosingPrice($0, on: day) }
    if !prices.isEmpty { await update(prices) }
    guard !Task.isCancelled, Market.session(clock()) == .closed else { return nil }
    await downloadMinutes(ready.filter { !charts.hasClosingChart($0, on: day) })
    disk?.flush()
    return needed.contains {
      counts[$0, default: 0] < 2
        && (!hasClosingPrice($0, on: day) || !charts.hasClosingChart($0, on: day))
    } ? 60 : nil
  }

  private func closingBudget(day: String) -> [String: Int] {
    guard defaults.string(forKey: "closeDay") == day else { return [:] }
    if let counts = defaults.dictionary(forKey: "closingBudget") as? [String: Int] { return counts }
    // Earlier builds counted skipped requests while feeds were blocked.
    return (defaults.dictionary(forKey: "closeAttempts") as? [String: Int] ?? [:]).mapValues {
      min(1, $0)
    }
  }

  private func symbolsChanged(from previous: Set<String>, to current: Set<String>) {
    for id in previous.subtracting(current) {
      additions.removeValue(forKey: id)?.cancel()
      missing.remove(id)
      quotes.removeValue(forKey: id)
    }
    let instant = clock()
    if Market.session(instant).allowsTrends {
      restart()
      return
    }
    // A user addition is independent of the market timer. Don't wake other
    // symbols or start another closing retry cycle, even on a failed fetch.
    for id in current.subtracting(previous) {
      if Market.session(instant) == .closed {
        let day = History.tradingDay.string(from: instant)
        var counts = closingBudget(day: day)
        counts[id] = 2
        defaults.set(counts, forKey: "closingBudget")
        defaults.set(day, forKey: "closeDay")
      }
      if let saved: Quote = disk?.read("quote." + id) { quotes[id] = saved }
      additions[id] = Task { [weak self] in
        guard let self, !Task.isCancelled else { return }
        let fresh = (try? await self.provider.fetch([id])) ?? [:]
        guard !Task.isCancelled else { return }
        self.merge(fresh, for: [id])
        try? await self.refreshChart(id, period: .minute, force: true)
        if !Task.isCancelled { self.additions[id] = nil }
      }
    }
  }

  func restart(manual: Bool = false) {
    loop?.cancel()
    flowTask?.cancel()
    if provider is Router {
      flowTask = Task { [weak self] in
        var force = manual
        while !Task.isCancelled {
          guard let delay = await self?.refreshFlow(force: force) else { return }
          force = false
          try? await Task.sleep(for: .seconds(delay))
        }
      }
    }
    let ids = prefs.symbols.map(\.id)
    quotes = quotes.filter { ids.contains($0.key) }
    missing.formIntersection(ids)
    now = clock()
    failures = 0
    loading = false
    repairGeneration += 1
    loop = Task { [weak self] in
      var due = Date.distantPast
      var previous: Market?
      var manualPending = manual
      var lunchCheck = false
      while !Task.isCancelled {
        guard let self else { return }
        let ids = self.prefs.symbols.map(\.id)
        let start = self.clock()
        self.now = start
        let phase = self.session
        if (!ids.isEmpty || (self.provider is Router && phase.active))
          && (phase != previous || start >= due)
        {
          due = .distantFuture
          if manualPending {
            manualPending = false
            await self.update(ids)
            guard !Task.isCancelled else { return }
            if self.quiet {
              await self.downloadMinutes(ids)
            } else {
              due = start.addingTimeInterval(3)
            }
          } else if self.quiet {
            if phase == .closed, let delay = await self.settleClose(ids) {
              due = self.clock().addingTimeInterval(delay)
            }
          } else {
            if phase != previous { lunchCheck = false }
            await self.update(ids)
            guard !Task.isCancelled else { return }
            if self.failures > 0 && (phase.active || self.failures <= 3) {
              let delay = min(60, 3 << min(self.failures - 1, 5))
              due = self.clock().addingTimeInterval(TimeInterval(delay))
            } else if phase == .lunch && !lunchCheck && (self.warning || previous?.active == true) {
              lunchCheck = true
              due = self.clock().addingTimeInterval(15)
            } else if phase.active {
              due = start.addingTimeInterval(3)
            }
          }
        }
        previous = phase
        let current = self.clock()
        if Market.session(current) != phase { continue }
        // Local wakeups only. Never schedule a download at midnight or on holidays.
        let nextMinute = 60 - current.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        let wait = min(nextMinute, max(0.15, due.timeIntervalSince(current)))
        try? await Task.sleep(
          for: .seconds(ids.isEmpty && !(self.provider is Router) ? nextMinute : wait))
      }
    }
  }

  // The comparison history has its own cadence and never delays quote polling.
  func refreshFlow(force: Bool = false) async -> TimeInterval {
    let instant = clock()
    let phase = Market.session(instant)
    let day = History.tradingDay.string(from: instant)
    let next = 60 - instant.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
    let closed = phase == .closed
    let age = instant.timeIntervalSince(flow.fetched ?? .distantPast)
    if !force {
      if phase == .off || phase == .early
        || (phase == .auction && Market.calendar.component(.hour, from: instant) == 9)
      {
        return next
      }
      if closed {
        let elapsed = instant.timeIntervalSince(Market.calendar.startOfDay(for: instant)) - 54000
        if elapsed < 15 { return 15 - elapsed }
        if flow.closeDay == day && flow.attempts >= 2 { return next }
        if let fetched = flow.fetched, Market.calendar.isDate(fetched, inSameDayAs: instant),
          Market.session(fetched) == .closed, flow.complete(on: day)
        {
          return next
        }
        if flow.closeDay == day && age < 60 { return 60 - age }
      } else if phase == .lunch {
        if let fetched = flow.fetched, Market.calendar.isDate(fetched, inSameDayAs: instant),
          Market.session(fetched) == .lunch
        {
          return next
        }
      } else if age < (flow.day == day && flow.total(flow.prior, 240) != nil ? 1800 : 300) {
        return next
      }
    }
    if closed && !force {
      if flow.closeDay != day {
        flow.closeDay = day
        flow.attempts = 0
      }
      flow.attempts += 1
      disk?.save("market.flow.v1", flow)
    }
    async let left = marketHistory(MarketFlow.ids[0], day)
    async let right = marketHistory(MarketFlow.ids[1], day)
    let pair = await (left, right)
    guard !Task.isCancelled else { return next }
    var snapshot = flow
    snapshot.merge(pair.0, pair.1)
    snapshot.fetched = instant
    flow = snapshot
    disk?.save("market.flow.v1", snapshot)
    return closed ? 61 : next
  }

  func update(_ ids: [String]) async {
    loading = true
    let includeFlow = provider is Router && session.active
    let batch = includeFlow ? ids + MarketFlow.ids.filter { !ids.contains($0) } : ids
    var fresh = (try? await provider.fetch(batch)) ?? [:]
    guard !Task.isCancelled else { return }
    if includeFlow {
      flow.sample(fresh)
      if recordedSlot != flow.latest {
        recordedSlot = flow.latest
        disk?.save("market.flow.v1", flow)
      }
      fresh = fresh.filter { ids.contains($0.key) }
    }
    merge(fresh, for: ids)
    failures = !ids.isEmpty && fresh.isEmpty ? failures + 1 : 0
    loading = false
  }

  private func merge(_ batch: [String: Quote], for requested: [String]) {
    let ids = Set(requested).intersection(prefs.symbols.map(\.id))
    let fresh = batch.filter { ids.contains($0.key) }
    now = clock()
    received = true
    missing.subtract(ids)
    missing.formUnion(Set(ids).subtracting(fresh.keys))
    var gap = false
    for (id, q) in fresh where q.date > (quotes[id]?.date ?? .distantPast) {
      if let prior = quotes[id], let before = prior.slot, let after = q.slot,
        after > before + 1 || !Market.calendar.isDate(q.date, inSameDayAs: prior.date)
      {
        gap = true
      }
      charts.record(q)
      disk?.save("quote." + id, q)
    }
    if gap { repairGeneration += 1 }
    quotes.merge(fresh) { old, new in old.date >= new.date ? old : new }
  }
}
