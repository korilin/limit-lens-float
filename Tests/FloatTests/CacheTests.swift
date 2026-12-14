import XCTest

@testable import Lens

private actor CountingHistory: HistoryProvider {
  private(set) var calls = 0
  var offline = false
  func disconnect() { offline = true }
  func history(_ id: String, period: Period) async throws -> History {
    calls += 1
    try await Task.sleep(for: .milliseconds(30))
    if offline { throw URLError(.notConnectedToInternet) }
    let bar = Bar(label: "10:00", open: 15, close: 16, high: 16, low: 15, minute: 30)
    return History(period: period, bars: [bar], date: "20261214", previous: 15)
  }
}

final class CacheTests: XCTestCase {
  @MainActor func testSharedRequestAndReopen() async throws {
    let cache = HistoryCache()
    let source = CountingHistory()
    let now = Market.stamp.date(from: "20261214100000")!
    let id = "sz000678"
    let first = Task { try await cache.refresh(id, .minute, source: source, now: now) }
    await Task.yield()
    first.cancel()
    try await cache.refresh(id, .minute, source: source, now: now)
    try await first.value
    try await cache.refresh(id, .minute, source: source, now: now.addingTimeInterval(10))
    let requests = await source.calls
    XCTAssertEqual(requests, 1)
    XCTAssertNotNil(cache.cached(id, .minute, quote: nil))
    XCTAssertNil(cache.cached(id, .week, quote: nil))
    XCTAssertNil(cache.cached("sh000001", .minute, quote: nil))
    for offset in [0.0, 30.0, 61.0, 1801.0] {
      try await cache.refresh(id, .week, source: source, now: now.addingTimeInterval(offset))
    }
    let total = await source.calls
    XCTAssertEqual(total, 3)
  }

  @MainActor func testStaleWhileOfflineAndDayChange() async throws {
    let cache = HistoryCache()
    let source = CountingHistory()
    let now = Market.stamp.date(from: "20261214100000")!
    let id = "sz000678"
    try await cache.refresh(id, .minute, source: source, now: now)
    await source.disconnect()
    do {
      try await cache.refresh(id, .minute, source: source, now: now.addingTimeInterval(1801))
      XCTFail("Expired chart should refresh")
    } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
    XCTAssertNotNil(cache.cached(id, .minute, quote: nil))
    let tomorrow = Quote(
      symbol: Symbol(id: id, name: "襄阳轴承"), price: 16, percent: 0,
      date: now.addingTimeInterval(86400))
    XCTAssertNil(cache.cached(id, .minute, quote: tomorrow))
  }
}

extension CacheTests {
  @MainActor func testSessionRequestBudgetAndGapRepair() async throws {
    let cache = HistoryCache()
    let source = CountingHistory()
    let now = Market.stamp.date(from: "20261214100000")!
    let id = "sz000678"
    // Simulate 30 minutes of quotes and repeated hover calls.
    for i in 0..<600 {
      let date = now.addingTimeInterval(Double(i * 3))
      let q = Quote(symbol: Symbol(id: id, name: "襄阳轴承"), price: 16, percent: 0, date: date)
      cache.record(q)
      try await cache.refresh(id, .minute, source: source, now: date, quote: q)
    }
    let count = await source.calls
    XCTAssertEqual(count, 1)
    XCTAssertEqual(cache.cached(id, .minute, quote: nil)?.bars.count, 30)
    try await cache.refresh(id, .minute, source: source, now: now.addingTimeInterval(1800))
    let after = await source.calls
    XCTAssertEqual(after, 2)
    let date = now.addingTimeInterval(2100)
    cache.record(Quote(symbol: Symbol(id: id, name: id), price: 16, percent: 0, date: date))
    try await cache.refresh(id, .minute, source: source, now: date)
    let repaired = await source.calls
    XCTAssertEqual(repaired, 3)
  }
}
