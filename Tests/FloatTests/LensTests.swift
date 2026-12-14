import SwiftUI
import XCTest

@testable import Lens

final class LensTests: XCTestCase {
  @MainActor func testPanelDragRegions() {
    @MainActor func draggable(
      _ x: CGFloat, _ y: CGFloat, compact: Bool = false,
      empty: Bool = false, scrollable: Bool = false
    ) -> Bool {
      FloatingPanel.canDrag(
        at: NSPoint(x: x, y: y),
        size: compact ? NSSize(width: 180, height: 145) : NSSize(width: 350, height: 213),
        compact: compact, empty: empty, scrollable: scrollable)
    }
    XCTAssertTrue(draggable(138, 105))
    XCTAssertTrue(draggable(70, 193))
    XCTAssertTrue(draggable(90, 54, compact: true))
    XCTAssertTrue(draggable(130, 105, scrollable: true))
    XCTAssertFalse(draggable(286, 193))
    XCTAssertFalse(draggable(105, 125, compact: true))
    XCTAssertFalse(draggable(155, 125, compact: true))
    XCTAssertTrue(draggable(40, 125, compact: true))
    XCTAssertFalse(draggable(40, 19))
    XCTAssertFalse(draggable(142, 100, empty: true))
    XCTAssertFalse(draggable(335, 100, scrollable: true))
  }

  func stamp(_ text: String) -> Date { Market.stamp.date(from: text)! }

  func testCalendar() {
    for (time, phase) in [
      ("091459", Market.early), ("091500", .auction), ("093000", .trading),
      ("113000", .lunch), ("130000", .trading), ("145700", .auction), ("150000", .closed),
    ] {
      XCTAssertEqual(Market.session(stamp("20261214" + time)), phase)
    }
    for day in ["20260217", "20261005", "20261213"] {
      XCTAssertEqual(Market.session(stamp(day + "100000")), .off)
    }
  }

  func testSymbols() {
    let hints = Tencent.hints(
      #"v_hint="sh~000001~\u4e0a\u8bc1~szzs~ZS^sz~000001~平安银行~payh~GP-A^jj~000001~场外""#)
    XCTAssertEqual(hints.map(\.id), ["sh000001", "sz000001"])
    XCTAssertEqual(hints.first?.name, "上证")
    XCTAssertEqual(Symbol.examples[2].price(4.07), "4.070")
    XCTAssertEqual(Symbol.examples[3].price(2.336), "2.336")
    XCTAssertEqual(hints.last?.price(10.1), "10.10")
  }

  func testParsing() {
    var fields = Array(repeating: "", count: 33)
    fields[1] = "创业板ETF"
    fields[2] = "159915"
    fields[3] = "2.336"
    fields[30] = "20261214140200"
    fields[32] = "-0.09"
    let payload = fields.joined(separator: "~")
    let q = Tencent.parse("v_sz159915=\"\(payload)\";v_sh600519=\"\(payload)\";v_bad=\"1~\";")
    XCTAssertEqual(q.count, 1)
    XCTAssertEqual(q["sz159915"]?.percent, -0.09)
    XCTAssertEqual(q["sz159915"]?.stale(stamp("20261214140231")), true)
    XCTAssertEqual(q["sz159915"]?.stale(stamp("20261214140203")), false)
  }

  @MainActor func testFailureAndPersistence() async {
    let key = "LensTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: key)!
    defer { defaults.removePersistentDomain(forName: key) }
    let stub = Stub()
    let store = Store(provider: stub, defaults: defaults)
    let id = "sh000001"
    stub.data[id] = Quote(symbol: Symbol.examples[0], price: 3210, percent: 1, date: Date())
    await store.update([id, "sz399006"])
    XCTAssertEqual(store.missing, ["sz399006"])
    stub.data = [:]
    await store.update([id])
    XCTAssertEqual(store.quotes[id]?.price, 3210)
    XCTAssertTrue(store.delayed(id))
    XCTAssertEqual(store.failures, 1)
    store.prefs.compact = true
    store.prefs.symbols.swapAt(0, 1)
    let restored = Store(provider: stub, defaults: defaults)
    XCTAssertTrue(restored.prefs.compact)
    XCTAssertEqual(restored.prefs.symbols.first?.id, "sz399006")
  }

  @MainActor func testPanelLayouts() async throws {
    let key = "LensRender." + UUID().uuidString
    let defaults = UserDefaults(suiteName: key)!
    defer { defaults.removePersistentDomain(forName: key) }
    let stub = Stub()
    let store = Store(provider: stub, defaults: defaults)
    for (index, symbol) in store.prefs.symbols.enumerated() {
      stub.data[symbol.id] = Quote(
        symbol: symbol, price: [3637.57, 2321.97, 4.073, 2.338][index],
        percent: [0.23, 0.22, 0.15, -0.09][index], date: Date())
    }
    await store.update(store.prefs.symbols.map(\.id))
    for compact in [false, true] {
      store.prefs.compact = compact
      let view = PanelView(store: store, settings: {}, hide: {})
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      let image = try XCTUnwrap(renderer.cgImage)
      XCTAssertEqual(image.width, Int(store.width * 2))
      XCTAssertEqual(image.height, Int(store.height * 2))
      if let folder = ProcessInfo.processInfo.environment["RENDER_DIR"] {
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try png?.write(
          to: URL(fileURLWithPath: folder).appendingPathComponent(
            compact ? "compact.png" : "regular.png"))
      }
    }
  }

  func testNetwork() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1")
    let provider = Tencent()
    let ids = ["sh000001", "sz000001", "sh510300", "sz159915", "bj920001"]
    let quotes = try await provider.fetch(ids)
    XCTAssertEqual(Set(quotes.keys), Set(ids))
    XCTAssertEqual(quotes["sz000001"]?.symbol.name, "平安银行")
    let results = try await provider.search("茅台")
    XCTAssertTrue(results.contains { $0.id == "sh600519" })
  }
}

private final class Stub: QuoteProvider {
  var data = [String: Quote]()
  func fetch(_ ids: [String]) async throws -> [String: Quote] { data }
  func search(_ query: String) async throws -> [Symbol] { [] }
}
