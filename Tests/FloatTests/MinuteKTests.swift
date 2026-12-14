import XCTest

@testable import Lens

private struct Fixture: HistoryProvider {
  let result: History?
  func history(_ id: String, period: Period) async throws -> History {
    guard let result else { throw HTTPFailure(code: 501) }
    return result
  }
}

final class MinuteKTests: XCTestCase {
  let id = "sz000678"
  let body = """
    [{"day":"2026-12-11 15:00:00","open":"8","close":"9"},
    {"day":"2026-12-14 09:31:00","open":"10","close":"11","volume":"100","amount":"1050"},
    {"day":"2026-12-14 09:32:00","open":"11","close":"12","volume":"100","amount":"1150"}]
    """
  func testMinutePricesAndAverages() throws {
    let h = try MinuteK.sina.parse(body, id: id)
    XCTAssertEqual(h.date, "20261214")
    XCTAssertEqual(h.previous, 9)
    XCTAssertEqual(h.bars.map(\.close), [10, 11, 12])
    XCTAssertEqual(h.bars.map(\.average), [nil, 10.5, 11])
    XCTAssertNil(try MinuteK.sina.parse(body, id: "sh000001").bars.last?.average)
    XCTAssertThrowsError(
      try MinuteK.sina.parse(body.replacingOccurrences(of: "09:32", with: "09:36"), id: id))
  }
  func testCompleteSinaStopsBeforeLastProvider() async throws {
    let h = try MinuteK.sina.parse(body, id: id)
    let router = Router(
      clock: { Market.stamp.date(from: "20261214093200")! },
      histories: [
        .east: Fixture(result: nil), .tencent: Fixture(result: nil),
        .sinaMinute: Fixture(result: h), .wallstreetMinute: Fixture(result: nil),
      ])
    let result = try await router.history(id, period: .minute)
    XCTAssertEqual(result.bars.count, 3)
    let health = await router.health
    XCTAssertNil(health[Route(feed: .wallstreetMinute, channel: .minute)])
    XCTAssertNotNil(health[Route(feed: .sinaMinute, channel: .minute)]?.lastSuccess)
  }

  func testTimestampAndMarket() throws {
    let raw = """
      {"data":{"fields":["close_px","tick_at","open_px"],"candle":{"000678.SZ":{"lines":[[11,1797211860,10],[12,1797211920,11]]}}}}
      """
    let h = try MinuteK.wallstreet.parse(raw, id: id)
    XCTAssertEqual(h.date, "20261214")
    XCTAssertEqual(h.bars.map(\.label), ["09:30", "09:31", "09:32"])
    XCTAssertThrowsError(try MinuteK.wallstreet.parse(raw, id: "sh000678"))
  }
  func testFallbackFillsOnlyMissingMinutes() async throws {
    let h = try MinuteK.sina.parse(body, id: id)
    let partial = History(
      period: .minute,
      bars: [Bar(label: "09:31", open: 13, close: 13, high: 13, low: 13, minute: 1)], date: h.date,
      previous: nil)
    let router = Router(
      clock: { Market.stamp.date(from: "20261214093200")! },
      histories: [
        .east: Fixture(result: nil), .tencent: Fixture(result: nil),
        .sinaMinute: Fixture(result: partial), .wallstreetMinute: Fixture(result: h),
      ])
    let result = try await router.history(id, period: .minute)
    XCTAssertEqual(result.bars.map(\.close), [10, 13, 12])
    XCTAssertEqual(result.previous, 9)
    let old = History(period: .minute, bars: h.bars, date: "20261211", previous: nil)
    XCTAssertEqual(partial.fillingGaps(from: old).bars.count, 1)
  }
  @MainActor func testPartialCloseSurvivesWithoutClaimingCompletion() async throws {
    let h = try MinuteK.sina.parse(body, id: id)
    let now = Market.stamp.date(from: "20261214151000")!
    let cache = HistoryCache()
    let q = Quote(symbol: Symbol(id: id, name: id), price: 12, percent: 0, date: now)
    try await cache.refresh(id, .minute, source: Fixture(result: h), now: now, quote: q)
    XCTAssertEqual(cache.cached(id, .minute, quote: q)?.bars.last?.minute, 240)
    XCTAssertFalse(cache.hasClosingChart(id, on: now))
  }
}
