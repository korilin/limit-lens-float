import SwiftUI
import XCTest

@testable import Lens

final class ReadingTests: XCTestCase {
  func testMinuteUsesCloseAndResetsOnExit() throws {
    let bars = [
      Bar(label: "09:30", open: 10, close: 10, high: 10, low: 10, minute: 0),
      Bar(label: "11:30", open: 9, close: 9, high: 9, low: 9, minute: 120),
      Bar(label: "15:00", open: 12, close: 12, high: 12, low: 12, minute: 240),
    ]
    let history = History(period: .minute, bars: bars, date: "20261214", previous: 10)
    let current = try XCTUnwrap(history.reading(0.49))
    XCTAssertEqual(current.label, "12-14 11:30")
    XCTAssertEqual(current.price, 9)
    XCTAssertEqual(current.change, -1)
    XCTAssertEqual(current.percent, -10)
    XCTAssertNil(history.reading(nil))
    XCTAssertNil(history.reading(-0.1))
    XCTAssertEqual(history.reading(1)?.percent, 20)
  }
  func testKLinesUsePreviousBar() throws {
    let bars = (0...60).map { i in
      Bar(label: String(i), open: 100, close: Double(100 + i), high: 160, low: 100)
    }
    for period in [Period.day, .week, .month] {
      let h = History.candles(bars, period: period)
      XCTAssertEqual(h.bars.count, 60)
      XCTAssertEqual(h.reading(0)?.percent, 1)
      XCTAssertEqual(h.reading(1)?.baseline, 159)
      XCTAssertEqual(h.reading(1)?.price, 160)
      XCTAssertNil(History.candles([bars[0]], period: period).reading(0)?.percent)
    }
  }

  @MainActor func testDailyCacheAndHeader() async throws {
    let disk = try XCTUnwrap(MarketDisk(path: ":memory:"))
    let symbol = Symbol(id: "sh562590", name: "半导体设备ETF华夏")
    let first = HistoryCache(disk: disk)
    try await first.refresh(symbol.id, .day, source: DailyFixture())
    disk.flush()
    let cache = HistoryCache(disk: disk)
    let h = try XCTUnwrap(cache.cached(symbol.id, .day, quote: nil))
    XCTAssertTrue(cache.hasDetail(symbol.id, period: .day, quote: nil))
    let quote = Quote(
      symbol: symbol, price: 0.798, percent: -1.72,
      date: Market.stamp.date(from: "20261214150100")!, previous: 0.812)
    cache.record(quote)
    XCTAssertFalse(cache.hasDetail(symbol.id, period: .minute, quote: quote))
    let card = DetailCard(
      pointer: 0.5, symbol: symbol, quote: quote, prefs: Preferences(), delayed: false,
      period: .constant(.day), history: h, failed: false, retry: {})
    let renderer = ImageRenderer(content: card)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage)
    if let dir = ProcessInfo.processInfo.environment["RENDER_DIR"] {
      try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: dir).appendingPathComponent("selected.png"))
    }
  }
}

private struct DailyFixture: HistoryProvider {
  func history(_ id: String, period: Period) async throws -> History {
    History.candles(
      [
        Bar(label: "2026-12-10", open: 0.80, close: 0.8, high: 0.83, low: 0.79),
        Bar(label: "2026-12-11", open: 0.805, close: 0.812, high: 0.82, low: 0.8),
        Bar(label: "2026-12-14", open: 0.809, close: 0.798, high: 0.815, low: 0.788),
      ], period: period)
  }
}
