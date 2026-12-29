import SwiftUI
import XCTest

@testable import Lens

final class HistoryTests: XCTestCase {
  func testMinutes() throws {
    let body =
      #"{"data":{"sz000678":{"data":{"date":"20261214","data":["0930 18 7279 13102200","1200 8 2 2","1301 17.18 0 0","bad"]},"qt":{"sz000678":["","","","17.18","17.76"]}}}}"#
    let history = try History.parse(body, id: "sz000678", period: .minute)
    XCTAssertEqual(history.bars.map(\.minute), [0, 121])
    XCTAssertEqual(history.bars.first?.average, 18)
    XCTAssertNil(history.bars.last?.average)
    XCTAssertEqual(history.previous, 17.76)
    XCTAssertEqual(Bar.slot("1130"), 120)
    XCTAssertEqual(Bar.slot("1300"), 120)
    XCTAssertEqual(Bar.slot("1500"), 240)
    let quote = Quote(
      symbol: Symbol(id: "sz000678", name: "襄阳轴承"), price: 17.3, percent: -2,
      date: Market.stamp.date(from: "20261214130215")!)
    XCTAssertEqual(history.updating(with: quote).bars.last?.close, 17.3)
    let current = Quote(
      symbol: quote.symbol, price: 17.26, percent: -2,
      date: Market.stamp.date(from: "20261214130035")!)
    let live = history.updating(with: current)
    XCTAssertEqual(live.bars.count, 2)
    XCTAssertEqual(live.bars.last?.close, 17.26)
    XCTAssertEqual(live.bars.last?.label, "13:01")
    XCTAssertThrowsError(try History.parse(body, id: "sh510300", period: .minute))
    let index = try History.parse(
      body.replacingOccurrences(of: "sz000678", with: "sh000001"), id: "sh000001", period: .minute)
    XCTAssertNil(index.bars.first?.average)
  }

  func testCandleFields() throws {
    let body =
      #"{"data":{"sh510300":{"week":[["2026-12-04","4.1","4.2","4.3","4.0","100",{}],["broken"]]}}}"#
    let history = try History.parse(body, id: "sh510300", period: .week)
    XCTAssertEqual(history.bars.count, 1)
    let bar = try XCTUnwrap(history.bars.first)
    XCTAssertEqual([bar.open, bar.high, bar.low, bar.close], [4.1, 4.3, 4.0, 4.2])
    XCTAssertThrowsError(try History.parse(body, id: "sh510300", period: .month))
  }

  @MainActor func testPlacement() {
    let screen = CGRect(x: -1440, y: 25, width: 1440, height: 850)
    for origin in [-1430.0, -300.0] {
      let panel = CGRect(x: origin, y: 600, width: 282, height: 245)
      for y in [30.0, 500, 860] {
        let detail = DetailPanel.frame(panel: panel, screen: screen, y: y)
        XCTAssertTrue(screen.contains(detail))
        XCTAssertFalse(panel.intersects(detail))
      }
    }
  }

  @MainActor func testRegularAndCompactTrends() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1")
    let key = "SparklineTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: key)!
    defer { defaults.removePersistentDomain(forName: key) }
    let ids = ["sh000001", "sz399001", "sz399006", "sh000300", "sh000905", "sh000688", "sz000678"]
    var prefs = Preferences()
    let quotes = try await Router().fetch(ids)
    prefs.symbols = ids.compactMap { quotes[$0]?.symbol }
    defaults.set(try JSONEncoder().encode(prefs), forKey: "preferences")
    let store = Store(defaults: defaults)
    await store.update(ids)
    if store.session == .closed {
      _ = await store.settleClose(ids)
    } else {
      await store.loadTrends()
    }
    for id in ids { XCTAssertNotNil(store.trend(id), id) }
    for compact in [false, true] {
      store.prefs.compact = compact
      XCTAssertEqual(store.trendKey.isEmpty, compact || !store.session.allowsTrends)
      let view = PanelView(store: store, settings: {}, hide: {})
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      let image = try XCTUnwrap(renderer.cgImage)
      XCTAssertEqual(image.width, compact ? 360 : 700)
      if let folder = ProcessInfo.processInfo.environment["RENDER_DIR"] {
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try png?.write(
          to: URL(fileURLWithPath: folder).appendingPathComponent(
            compact ? "indices-compact.png" : "indices.png"))
      }
    }
  }

  @MainActor func testLiveCharts() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1")
    let provider = Router()
    let id = "sz000678"
    let quotes = try await provider.fetch([id])
    let quote = try XCTUnwrap(quotes[id])
    XCTAssertNotNil(quote.amount)
    XCTAssertNotNil(quote.turnover)
    XCTAssertNotNil(quote.high)
    XCTAssertNotNil(quote.low)
    XCTAssertNotNil(quote.open)
    XCTAssertNotNil(quote.previous)
    for period in Period.allCases {
      let history = try await provider.history(id, period: period)
      XCTAssertFalse(history.bars.isEmpty)
      let view = DetailCard(
        symbol: quote.symbol, quote: quote, prefs: Preferences(), delayed: false,
        period: .constant(period), history: history.updating(with: quote), failed: false, retry: {})
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      let image = try XCTUnwrap(renderer.cgImage)
      XCTAssertEqual(image.height, Int(DetailCard.size.height*2))
      if let folder = ProcessInfo.processInfo.environment["RENDER_DIR"] {
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try png?.write(
          to: URL(fileURLWithPath: folder).appendingPathComponent(period.rawValue + ".png"))
      }
    }
    for code in ["sh510300", "sh000001", "sz159915", "sz399006"] {
      let chart = try await provider.history(code, period: .minute)
      XCTAssertFalse(chart.bars.isEmpty)
    }
  }
}
