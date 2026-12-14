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
  }
  private struct Entry {
    let history: History
    let fetched: Date
  }
  private var entries: [Key: Entry] = [:]
  private var requests: [Key: Task<History, Error>] = [:]
  var onUpdate: (() -> Void)?

  func cached(_ id: String, _ period: Period, quote: Quote?) -> History? {
    guard let value = entries[Key(id: id, period: period)]?.history else { return nil }
    if period == .minute, let quote, value.date < History.tradingDay.string(from: quote.date) {
      return nil
    }
    return value.updating(with: quote)
  }

  // A request belongs to the cache, not the transient view that first asked for it.
  func refresh(
    _ id: String, _ period: Period, source: HistoryProvider, now: Date = Date(), quote: Quote? = nil
  ) async throws {
    let key = Key(id: id, period: period)
    let session = Market.session(now)
    let ttl: TimeInterval = session.active ? (period == .minute ? 15 : 60) : 1800
    if let entry = entries[key], Market.calendar.isDate(entry.fetched, inSameDayAs: now),
      session == Market.session(entry.fetched), now.timeIntervalSince(entry.fetched) < ttl,
      cached(id, period, quote: quote) != nil
    {
      return
    }
    if let existing = requests[key] {
      _ = try await existing.value
      return
    }
    let task = Task {
      defer { requests[key] = nil }
      let history = try await source.history(id, period: period)
      try Task.checkCancellation()
      if entries.count >= 160, entries[key] == nil,
        let oldest = entries.min(by: { $0.value.fetched < $1.value.fetched })?.key
      {
        entries.removeValue(forKey: oldest)
      }
      entries[key] = Entry(history: history, fetched: now)
      onUpdate?()
      return history
    }
    requests[key] = task
    _ = try await task.value
  }
}
