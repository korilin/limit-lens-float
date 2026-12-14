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
    for offset in [0.0, 30.0, 61.0] {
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
      try await cache.refresh(id, .minute, source: source, now: now.addingTimeInterval(16))
      XCTFail("Expired chart should refresh")
    } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
    XCTAssertNotNil(cache.cached(id, .minute, quote: nil))
    let tomorrow = Quote(
      symbol: Symbol(id: id, name: "襄阳轴承"), price: 16, percent: 0,
      date: now.addingTimeInterval(86400))
    XCTAssertNil(cache.cached(id, .minute, quote: tomorrow))
  }
}
