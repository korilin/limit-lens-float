import XCTest

@testable import Lens

final class VolumeTests: XCTestCase {
  func testMinuteDeltasAndMissingIntervals() throws {
    let raw =
      #"{"data":{"sh562590":{"data":{"date":"20261229","data":["0930 1 100 10000","0931 1 140 14000","0933 1 180 18000","0934 1 170 17000","0935 1 170 17000"]}}}}"#
    let h = try History.parse(raw, id: "sh562590", period: .minute)
    XCTAssertEqual(h.bars.map(\.volume), [10000, 4000, nil, nil, 0])
    XCTAssertEqual(h.bars.map(\.amount), [10000, 4000, nil, nil, 0])
    let q = Quote(
      symbol: Symbol(id: "sh562590", name: "ETF"), price: 1, percent: 0,
      date: Market.stamp.date(from: "20261229093508")!, amount: 19000, volume: 19000)
    let live = h.updating(with: q).updating(with: q)
    XCTAssertEqual(live.bars.last?.volume, 2000)
    XCTAssertEqual(live.bars.last?.minute, 6)
  }

  func testCandleLotsAndAverages() throws {
    let data =
      #"{"data":{"sh562590":{"day":[["2026-12-28","1","1","1","1","12"],["2026-12-29","1","1","1","1","22"]]}}}"#
    let h = try History.parse(data, id: "sh562590", period: .day)
    XCTAssertEqual(h.meanVolume(2, at: 1), 1700)
    XCTAssertNil(h.meanVolume(5, at: 1))
    let raw =
      #"{"data":{"code":"562590","market":1,"trends":["2026-12-29 09:31,1,1,1,1,25,2500,1"]}}"#
    let m = try EastMoney.parseHistory(raw, id: "sh562590", period: .minute)
    XCTAssertEqual(m.bars.first?.volume, 2500)
    XCTAssertEqual(m.bars.first?.amount, 2500)
  }

  func testComparisonRequiresBothMarketsAndExactPreviousSession() throws {
    let raw =
      #"{"data":{"sh000001":{"data":[{"date":"20261228","data":["1130 3550 20 100","1300 3550 20 100","1301 3550 30 300"]},{"date":"20261225","data":["1130 3540 18 80"]}]}}}"#
    let days = try MarketFlow.parse(raw, id: "sh000001")
    var f = MarketFlow()
    f.merge(days, ["20261228": [120: 150], "20261225": [120: 120]])
    XCTAssertEqual(f.latest, 120)
    XCTAssertEqual(f.change(120), 25)
    XCTAssertNil(f.change(121))
    XCTAssertNil(f.total(f.day, 121))
    XCTAssertEqual(MarketFlow.label(121), "13:01")
    XCTAssertEqual(MarketFlow.previous("20261008"), "20260930")
    f.merge(["20261230": [120: 120]], ["20261230": [120: 180]])
    XCTAssertNil(f.change(120))
    XCTAssertThrowsError(try MarketFlow.parse(raw, id: "sz399106"))
  }

  func testPairedSnapshotsAndLunch() throws {
    var f = MarketFlow()
    func pair(_ first: String, _ second: String) -> [String: Quote] {
      Dictionary(
        uniqueKeysWithValues: zip(MarketFlow.ids, [first, second]).map { id, time in
          (
            id,
            Quote(
              symbol: Symbol(id: id, name: id), price: 100, percent: 1,
              date: Market.stamp.date(from: time)!, amount: 1200)
          )
        })
    }
    f.sample(pair("20261228113000", "20261229113000"))
    XCTAssertNil(f.day)
    f.sample(pair("20261229113001", "20261229113003"))
    XCTAssertEqual(f.latest, 120)
    f.sample(pair("20261229130003", "20261229130005"))
    XCTAssertEqual(f.latest, 121)
    XCTAssertEqual(f.comparisonSlot(at: Market.stamp.date(from: "20261229130030")!), 120)
    XCTAssertEqual(f.comparisonSlot(at: Market.stamp.date(from: "20261229130100")!), 121)
    f.sample(pair("20261229150000", "20261229150005"))
    XCTAssertEqual(f.total(f.day, 240), 2400)
  }

  @MainActor func testMarketClosePersistsAndStaysQuiet() async throws {
    let disk = try XCTUnwrap(MarketDisk(path: ":memory:"))
    let key = UUID().uuidString
    let defaults = UserDefaults(suiteName: key)!
    defer { defaults.removePersistentDomain(forName: key) }
    let curve = Dictionary(uniqueKeysWithValues: (0...240).map { ($0, Double($0 + 1)) })
    let time = Market.stamp.date(from: "20261229150100")!
    let store = Store(
      defaults: defaults, clock: { time }, cache: disk,
      marketHistory: { _, _ in ["20261228": curve, "20261229": curve] })
    _ = await store.refreshFlow()
    disk.flush()
    for stamp in ["20261229160100", "20261230090000", "20270102103000"] {
      let restored = Store(
        defaults: defaults, clock: { Market.stamp.date(from: stamp)! }, cache: disk,
        marketHistory: { _, _ in
          XCTFail("unexpected request")
          return [:]
        })
      _ = await restored.refreshFlow()
      XCTAssertEqual(restored.flow.latest, 240)
      XCTAssertEqual(restored.flow.change(240), 0)
    }
  }
}
