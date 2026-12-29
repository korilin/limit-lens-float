import Foundation

protocol HistoryProvider {
  func history(_ id: String, period: Period) async throws -> History
}
extension Tencent: HistoryProvider {}

@MainActor
final class HistoryCache {
  private struct Key: Hashable {
    let id: String
    let period: Period
    var storage: String { "history.\(id).\(period.rawValue)" }
  }
  private struct Entry: Codable {
    var history: History
    var fetched: Date
    var needsRepair = false
    var volumeSchema: Int? = 1
  }
  private var entries: [Key: Entry] = [:]
  private var requests: [Key: Task<History, Error>] = [:]
  private var retryAfter: [Key: Date] = [:]
  private let disk: MarketDisk?
  private var loaded = Set<Key>()
  private var latest = [String: Quote]()
  private var writtenMinute = [Key: Int]()
  var onUpdate: (() -> Void)?
  private(set) var lastCalibration: Date?
  init(disk: MarketDisk? = nil) { self.disk = disk }

  private func entry(_ key: Key) -> Entry? {
    if loaded.insert(key).inserted, entries[key] == nil, let saved: Entry = disk?.read(key.storage),
      !saved.history.bars.isEmpty
    {
      var migrated = saved
      if saved.volumeSchema == nil { migrated.needsRepair = true }
      entries[key] = migrated
      if key.period == .minute, saved.fetched != .distantPast {
        lastCalibration = max(lastCalibration ?? .distantPast, saved.fetched)
      }
    }
    return entries[key]
  }

  // The latest quote is persisted separately. Only checkpoint the larger
  // chart once per minute, at a boundary, or after remote reconciliation.
  private func save(_ key: Key, _ value: Entry, sample: Quote? = nil) {
    if entries.count >= 160, entries[key] == nil,
      let oldest = entries.filter({ requests[$0.key] == nil }).min(by: {
        $0.value.fetched < $1.value.fetched
      })?.key
    {
      entries.removeValue(forKey: oldest)
      loaded.remove(oldest)
    }
    entries[key] = value
    if let sample {
      let stamp = Int(sample.date.timeIntervalSince1970 / 60)
      if writtenMinute[key] == stamp && Market.session(sample.date).active { return }
      writtenMinute[key] = stamp
    }
    disk?.save(key.storage, value)
  }

  func cached(_ id: String, _ period: Period, quote: Quote?) -> History? {
    guard let value = entry(Key(id: id, period: period))?.history else { return nil }
    if period == .minute, let quote, value.date < History.tradingDay.string(from: quote.date) {
      return nil
    }
    return value.updating(with: quote)
  }

  // Keep all sampled minutes, not just the latest point on top of the last download.
  func record(_ quote: Quote) {
    let id = quote.symbol.id
    if let prior = latest[id], prior.date > quote.date { return }
    latest[id] = quote
    let day = History.tradingDay.string(from: quote.date)
    let key = Key(id: id, period: .minute)
    if let slot = quote.slot {
      var saved = entry(key)
      if (saved?.history.date ?? "") < day {
        let point = Bar(
          label: quote.minuteLabel, open: quote.price, close: quote.price, high: quote.price,
          low: quote.price, minute: slot, average: quote.average, totalVolume: quote.volume,
          totalAmount: quote.amount)
        saved = Entry(
          history: History(period: .minute, bars: [point], date: day, previous: quote.previous),
          fetched: .distantPast, needsRepair: true)
      }
      if var value = saved, value.history.date == day {
        if let last = value.history.bars.last?.minute, slot > last + 1 { value.needsRepair = true }
        value.history = value.history.updating(with: quote)
        save(key, value, sample: quote)
      }
    }
    for period in [Period.day, .week, .month] {
      let key = Key(id: id, period: period)
      if var value = entries[key] {
        value.history = value.history.updating(with: quote)
        save(key, value, sample: quote)
      }
    }
  }

  func hasDetail(_ id: String, period: Period, quote: Quote?) -> Bool {
    guard let history = cached(id, period, quote: quote) else { return false }
    if period != .minute { return entry(Key(id: id, period: period))?.needsRepair == false }
    let key = Key(id: id, period: period)
    return history.bars.count > 1 && entry(key)?.needsRepair == false
  }

  func hasClosingChart(_ id: String, on day: Date) -> Bool {
    guard let saved = entry(Key(id: id, period: .minute)),
      saved.history.date == History.tradingDay.string(from: day),
      saved.history.bars.compactMap(\.minute).elementsEqual(0...240),
      !saved.needsRepair,
      Market.calendar.isDate(saved.fetched, inSameDayAs: day),
      Market.session(saved.fetched) == .closed
    else { return false }
    return true
  }

  func refresh(
    _ id: String, _ period: Period, source: HistoryProvider, now: Date = Date(),
    quote: Quote? = nil, force: Bool = false
  ) async throws {
    let key = Key(id: id, period: period)
    let session = Market.session(now)
    if let existing = requests[key] {
      _ = try await existing.value
      return
    }
    if let until = retryAfter[key], now < until { throw URLError(.resourceUnavailable) }
    if !force, let saved = entry(key), !saved.needsRepair,
      Market.calendar.isDate(saved.fetched, inSameDayAs: now),
      session == Market.session(saved.fetched)
        || session.active && Market.session(saved.fetched).active,
      !session.active || now.timeIntervalSince(saved.fetched) < 1800,
      cached(id, period, quote: quote) != nil
    {
      return
    }

    let task = Task {
      defer { requests[key] = nil }
      do {
        var history = try await source.history(id, period: period)
        try Task.checkCancellation()
        if period == .minute {
          if let quote, history.date < History.tradingDay.string(from: quote.date) {
            throw URLError(.cannotParseResponse)
          }
          if let current = entry(key)?.history {
            guard current.date <= history.date else { throw URLError(.cannotParseResponse) }
            if current.date == history.date {
              if current.bars.count == 241 && history.bars.count < 241 {
                history = current.fillingGaps(from: history)
              } else {
                history = history.fillingGaps(from: current)
              }
            }
          }
          lastCalibration = now
        }
        // The request can overlap a price update. Reapply the most recent tick.
        history = history.updating(with: latest[id] ?? quote)
        save(key, Entry(history: history, fetched: now))
        retryAfter[key] = nil
        onUpdate?()
        return history
      } catch {
        retryAfter[key] = now.addingTimeInterval(60)
        throw error
      }
    }
    requests[key] = task
    _ = try await task.value
  }
}
