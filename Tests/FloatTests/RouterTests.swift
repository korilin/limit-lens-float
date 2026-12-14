import XCTest

@testable import Lens

private final class TimeBox {
  var now = Market.stamp.date(from: "20261214101000")!
  func quote(_ id: String, _ ago: Double = 0) -> Quote {
    Quote(
      symbol: Symbol(id: id, name: id), price: 10, percent: 0, date: now.addingTimeInterval(-ago),
      previous: 10, open: 9, high: 11, low: 8, amount: 1000, volume: 100)
  }
}

final class RouterTests: XCTestCase {
  func testPartialAndStaleFallback() async throws {
    let time = TimeBox()
    let ids = ["sh000001", "sz000001", "sz000678"]
    let router = Router(
      clock: { time.now },
      sources: [
        .tencent: { _ in [ids[0]: time.quote(ids[0]), ids[1]: time.quote(ids[1], 42)] },
        .sina: { missing in
          XCTAssertEqual(missing, Array(ids.suffix(2)))
          return [ids[1]: time.quote(ids[1], 2)]
        },
        .east: { missing in
          XCTAssertEqual(missing, [ids[2]])
          return [ids[2]: time.quote(ids[2])]
        },
      ])
    let fresh = try await router.fetch(ids)
    XCTAssertEqual(fresh.count, 3)
    XCTAssertEqual(fresh[ids[1]]?.date, time.now.addingTimeInterval(-2))
  }

  func testCircuitRecovery() async throws {
    let time = TimeBox()
    var attempts = 0
    let router = Router(
      clock: { time.now },
      sources: [
        .tencent: { ids in
          attempts += 1
          if attempts <= 3 { throw URLError(.timedOut) }
          return [ids[0]: time.quote(ids[0])]
        },
        .sina: { _ in throw HTTPFailure(code: 429, retry: 600) },
        .east: { ids in [ids[0]: time.quote(ids[0])] },
      ])
    for _ in 0..<4 {
      let result = try await router.fetch(["sz000678"])
      XCTAssertEqual(result.count, 1)
    }
    XCTAssertEqual(attempts, 3)
    let state = await router.health
    XCTAssertEqual(
      state[Route(feed: .sina, channel: .quotes)]?.until, time.now.addingTimeInterval(600))
    XCTAssertNil(state[Route(feed: .tencent, channel: .minute)])
    time.now.addTimeInterval(301)
    _ = try await router.fetch(["sz000678"])
    XCTAssertEqual(attempts, 4)
  }

  func testFeedFormats() throws {
    let sample =
      #"{"data":{"diff":[{"f2":17.23,"f3":-2.98,"f5":692768,"f6":1214848192.41,"f8":15.07,"f12":"000678","f13":0,"f14":"襄阳轴承","f15":18.35,"f16":17.1,"f17":18,"f18":17.76,"f124":1797231582}]}}"#
    let q = try XCTUnwrap(EastMoney.parseQuotes(sample)["sz000678"])
    XCTAssertEqual(q.volume, 69_276_800)
    XCTAssertEqual(q.average!, 17.536, accuracy: 0.001)
    let body =
      #"{"data":{"code":"000678","market":0,"preClose":17.76,"trends":["2026-12-14 09:30,18,18,18,18,7279,13102200,18.000"],"klines":["2026-12-14,18,17.23,18.35,17.10"]}}"#
    XCTAssertEqual(
      try EastMoney.parseHistory(body, id: "sz000678", period: .minute).bars.first?.average, 18)
    XCTAssertEqual(
      try EastMoney.parseHistory(body, id: "sz000678", period: .day).bars.first?.close, 17.23)
    XCTAssertThrowsError(try EastMoney.parseHistory(body, id: "sh000678", period: .minute))
    let fields =
      ["襄阳轴承", "18", "17.76", "17.23", "18.35", "17.10", "0", "0", "69276800", "1214848192.41"]
      + Array(repeating: "", count: 20) + ["2026-12-14", "15:02:00", "00"]
    let sampleSina = "var hq_str_sz000678=\"" + fields.joined(separator: ",") + "\";"
    let sina = try XCTUnwrap(Sina.parse(sampleSina)["sz000678"])
    XCTAssertEqual(sina.volume, q.volume)
    XCTAssertEqual(sina.slot, 240)
    XCTAssertEqual(sina.minuteLabel, "15:00")
  }

  @MainActor func testDiskAndLocalMinutes() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: path) }
    let time = TimeBox()
    let id = "sz000678"
    do {
      let disk = try XCTUnwrap(MarketDisk(path: path))
      let cache = HistoryCache(disk: disk)
      for offset in [0.0, 3, 6, 60, 63, 120, 300] { cache.record(time.quote(id, -offset)) }
      disk.save("quote." + id, time.quote(id))
      disk.save("search.襄阳", [time.quote(id).symbol])
      disk.flush()
    }
    let disk = try XCTUnwrap(MarketDisk(path: path))
    let cache = HistoryCache(disk: disk)
    defer { disk.flush() }
    let stored: Quote? = disk.read("quote." + id)
    XCTAssertEqual(stored?.price, 10)
    let result: [Symbol]? = disk.read("search.襄阳")
    XCTAssertEqual(result?.first?.id, id)
    let chart = try XCTUnwrap(cache.cached(id, .minute, quote: nil))
    XCTAssertEqual(chart.bars.map(\.minute), [40, 41, 42, 45])
    XCTAssertEqual(chart.bars.last?.average, 10)
    time.now.addTimeInterval(86400)
    cache.record(time.quote(id))
    XCTAssertEqual(cache.cached(id, .minute, quote: nil)?.bars.count, 1)
  }
}

private struct TestCharts: HistoryProvider {
  var blocked: Bool
  func history(_ id: String, period: Period) async throws -> History {
    if blocked && period == .minute { throw HTTPFailure(code: 501) }
    let b = Bar(label: "10:10", open: 10, close: 10, high: 10, low: 10, minute: 40)
    return History(period: period, bars: [b], date: "20261214", previous: 10)
  }
}

extension RouterTests {
  func testChartPauseSeparateFromCandlesAndQuotes() async throws {
    let time = TimeBox()
    let disk = try XCTUnwrap(MarketDisk(path: ":memory:"))
    let router = Router(
      disk: disk, clock: { time.now }, sources: [.east: { ids in [ids[0]: time.quote(ids[0])] }],
      histories: [.east: TestCharts(blocked: true), .tencent: TestCharts(blocked: false)])
    let minute = try await router.history("sz000678", period: .minute)
    XCTAssertEqual(minute.bars.last?.close, 10)
    _ = try await router.history("sz000678", period: .day)
    _ = try await router.fetch(["sz000678"])
    let state = await router.health
    XCTAssertEqual(state[Route(feed: .east, channel: .minute)]?.issue, "HTTP 501")
    XCTAssertNotNil(state[Route(feed: .tencent, channel: .minute)]?.lastSuccess)
    XCTAssertNotNil(state[Route(feed: .east, channel: .candles)]?.lastSuccess)
    XCTAssertNotNil(state[Route(feed: .east, channel: .quotes)]?.lastSuccess)
    let restored = Router(disk: disk, clock: { time.now })
    let paused = await restored.health
    XCTAssertEqual(
      paused[Route(feed: .east, channel: .minute)]?.until, time.now.addingTimeInterval(300))
  }

  @MainActor func testPerRowAndGlobalWarning() async {
    let time = TimeBox()
    var online = true
    let router = Router(
      clock: { time.now },
      sources: [
        .tencent: { ids in
          if !online { throw URLError(.notConnectedToInternet) }
          return [ids[0]: Quote(symbol: Symbol.examples[0], price: 123, percent: 0, date: time.now)]
        }
      ])
    let key = UUID().uuidString
    let defaults = UserDefaults(suiteName: key)!
    defer { defaults.removePersistentDomain(forName: key) }
    let store = Store(provider: router, defaults: defaults, clock: { time.now })
    let ids = store.prefs.symbols.map(\.id)
    await store.update(ids)
    XCTAssertTrue(store.delayed(ids[1]))
    XCTAssertFalse(store.warning)
    online = false
    await store.update(ids)
    XCTAssertEqual(store.status, "重试中")
    await store.update(ids)
    await store.update(ids)
    XCTAssertEqual(store.status, "连接异常")
    XCTAssertEqual(store.quotes[ids[0]]?.price, 123)
  }

  func testCandleRollsIntoNewDayAndWeek() throws {
    let time = TimeBox()
    let bar = Bar(label: "2026-12-11", open: 7, close: 8, high: 8, low: 6)
    let quote = time.quote("sz000678")
    for period in [Period.day, .week, .month] {
      let history = History(period: period, bars: [bar], date: bar.label, previous: nil)
      let updated = history.updating(with: quote).updating(with: quote)
      XCTAssertEqual(updated.bars.count, period == .month ? 1 : 2)
      XCTAssertEqual(updated.bars.last?.open, period == .month ? 7 : 9)
      XCTAssertEqual(updated.bars.last?.high, 11)
      XCTAssertEqual(updated.bars.last?.low, period == .month ? 6 : 8)
    }
  }
}

private struct UnavailableCharts: HistoryProvider {
  func history(_ id: String, period: Period) async throws -> History {
    throw URLError(.timedOut)
  }
}

extension RouterTests {
  @MainActor func testBothChartSourcesFailWithoutLosingSamples() async throws {
    let time = TimeBox()
    let source = Router(
      clock: { time.now }, histories: [.east: UnavailableCharts(), .tencent: UnavailableCharts()])
    let id = "sz000678"
    let cache = HistoryCache()
    cache.record(time.quote(id))
    do {
      try await cache.refresh(id, .minute, source: source, now: time.now)
      XCTFail("Expected an offline response")
    } catch {
      XCTAssertEqual((error as? URLError)?.code, .resourceUnavailable)
    }
    time.now.addTimeInterval(60)
    cache.record(time.quote(id))
    XCTAssertEqual(cache.cached(id, .minute, quote: nil)?.bars.map(\.minute), [40, 41])
    let state = await source.health
    XCTAssertEqual(state[Route(feed: .east, channel: .minute)]?.failures, 1)
    XCTAssertEqual(state[Route(feed: .tencent, channel: .minute)]?.failures, 1)
    XCTAssertNil(state[Route(feed: .tencent, channel: .quotes)])
  }

  @MainActor func testCloseSamplingUsesFinalSlotAndIgnoresOlderQuotes() throws {
    let time = TimeBox()
    let id = "sz000678"
    let cache = HistoryCache()
    time.now = Market.stamp.date(from: "20261214145955")!
    cache.record(time.quote(id))
    time.now.addTimeInterval(90)
    cache.record(time.quote(id))
    cache.record(time.quote(id, 60 * 10))
    let history = try XCTUnwrap(cache.cached(id, .minute, quote: nil))
    XCTAssertEqual(history.bars.map(\.minute), [239, 240])
    XCTAssertEqual(history.bars.last?.label, "15:00")
  }
}
