import XCTest

@testable import Lens

private actor ClosingFeed: QuoteProvider, HistoryProvider {
  var fetchedIDs = [String]()
  var chartIDs = [String]()
  var fetches = 0
  var charts = 0
  var offline = false
  func disconnect() { offline = true }
  func fetch(_ ids: [String]) async throws -> [String: Quote] {
    fetchedIDs += ids
    fetches += 1
    if offline { throw URLError(.notConnectedToInternet) }
    return Dictionary(
      uniqueKeysWithValues: ids.map {
        (
          $0,
          Quote(
            symbol: Symbol(id: $0, name: $0), price: 15, percent: 0,
            date: Market.stamp.date(from: "20261214150005")!)
        )
      })
  }
  func history(_ id: String, period: Period) async throws -> History {
    chartIDs.append(id)
    charts += 1
    if offline { throw URLError(.timedOut) }
    let bars = (0...240).map { Bar(label: "", open: 15, close: 15, high: 15, low: 15, minute: $0) }
    return History(period: period, bars: bars, date: "20261214", previous: 15)
  }
  func search(_ query: String) async throws -> [Symbol] { [] }
  func counts() -> [Int] { [fetches, charts] }
}

@MainActor
final class QuietTests: XCTestCase {
  private final class Clock {
    var time = Market.stamp.date(from: "20261214150000")!
  }
  func testCloseThenRelaunchAndResume() async throws {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let disk = try XCTUnwrap(MarketDisk(path: ":memory:"))
    let clock = Clock()
    let feed = ClosingFeed()
    let first = Store(provider: feed, defaults: defaults, clock: { clock.time }, cache: disk)
    let ids = first.prefs.symbols.map(\.id)
    let delay = await first.settleClose(ids)
    XCTAssertEqual(delay, 15)
    clock.time.addTimeInterval(15)
    let finished = await first.settleClose(ids)
    XCTAssertNil(finished)
    for id in ids { XCTAssertTrue(first.charts.hasClosingChart(id, on: clock.time)) }
    clock.time.addTimeInterval(600)
    let restored = Store(provider: feed, defaults: defaults, clock: { clock.time }, cache: disk)
    for time in [
      "20261214151800", "20261214235959", "20261215010000", "20261215091459", "20261219100000",
      "20261005120000",
    ] {
      clock.time = Market.stamp.date(from: time)!
      restored.restart()
      await restored.loadTrends()
      try await Task.sleep(for: .milliseconds(15))
      XCTAssertTrue(restored.trendKey.isEmpty)
    }
    let quiet = await feed.counts()
    XCTAssertEqual(quiet, [1, ids.count])
    clock.time = Market.stamp.date(from: "20261215091500")!
    restored.restart()
    try await Task.sleep(for: .milliseconds(35))
    let reopened = await feed.counts()
    XCTAssertEqual(reopened, [2, ids.count])
    XCTAssertFalse(restored.trendKey.isEmpty)
  }

  func testQuietAdditionIsolatedAndNoRetry() async throws {
    for time in ["20261214170000", "20261215080000", "20261219100000"] {
      let suite = UUID().uuidString
      let defaults = UserDefaults(suiteName: suite)!
      defer { defaults.removePersistentDomain(forName: suite) }
      let clock = Clock()
      clock.time = Market.stamp.date(from: time)!
      let feed = ClosingFeed()
      let store = Store(provider: feed, defaults: defaults, clock: { clock.time })
      store.prefs.compact = true
      store.prefs.symbols.append(Symbol(id: "sz000678", name: "襄阳轴承"))
      try await Task.sleep(for: .milliseconds(50))
      XCTAssertEqual(store.quotes["sz000678"]?.price, 15)
      XCTAssertEqual(store.trend("sz000678")?.bars.count, 241)
      store.prefs.symbols.swapAt(0, 1)
      store.prefs.symbols.removeFirst()
      await feed.disconnect()
      store.prefs.symbols.append(Symbol(id: "sh600519", name: "贵州茅台"))
      try await Task.sleep(for: .milliseconds(50))
      clock.time.addTimeInterval(120)
      _ = await store.settleClose(["sh600519"])
      let fetched = await feed.fetchedIDs
      let charts = await feed.chartIDs
      XCTAssertEqual(fetched, ["sz000678", "sh600519"])
      XCTAssertEqual(charts, fetched)
      XCTAssertEqual(store.failures, 0)
      XCTAssertTrue(store.delayed("sh600519"))
    }
  }

  func testOfflineBudgetSurvivesRestart() async throws {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let clock = Clock()
    let feed = ClosingFeed()
    await feed.disconnect()
    for _ in 0..<5 {
      clock.time.addTimeInterval(90)
      let store = Store(provider: feed, defaults: defaults, clock: { clock.time })
      _ = await store.settleClose(["sh000001"])
    }
    let calls = await feed.counts()
    XCTAssertEqual(calls, [2, 2])
  }
}
