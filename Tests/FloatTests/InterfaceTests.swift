import SwiftUI
import XCTest

@testable import Lens

final class InterfaceTests: XCTestCase {
  @MainActor func testIndexGroupingAndHeight() throws {
    let key = UUID().uuidString
    let defaults = UserDefaults(suiteName: key)!
    defer { defaults.removePersistentDomain(forName: key) }
    var p = Preferences()
    p.symbols += [
      Symbol(id: "sz399001", name: "深证成指"), Symbol(id: "sh000300", name: "沪深300"),
      Symbol(id: "sh000905", name: "中证500"), Symbol(id: "sh000688", name: "科创50"),
    ]
    defaults.set(try JSONEncoder().encode(p), forKey: "preferences")
    let store = Store(defaults: defaults)
    XCTAssertEqual(
      p.indices.map(\.id), ["sh000001", "sz399006", "sz399001", "sh000300", "sh000905", "sh000688"])
    XCTAssertEqual(p.securities.map(\.id), ["sh510300", "sz159915"])
    for compact in [false, true] {
      store.prefs.compact = compact
      let size = NSSize(width: store.width, height: store.height)
      XCTAssertEqual(
        size.height, 2 * store.rowHeight + store.prefs.indexHeight + (compact ? 67 : 103))
      let y = size.height - 55
      func drag(_ x: CGFloat) -> Bool {
        FloatingPanel.canDrag(
          at: NSPoint(x: x, y: y), size: size, compact: compact, empty: false, scrollable: false)
      }
      XCTAssertTrue(drag(19))
      XCTAssertTrue(drag(size.width - 19))
      XCTAssertTrue(drag(size.width / 2))
    }
  }
}

private final class CommandEditor: NSTextView {
  var action = ""
  override func copy(_ sender: Any?) { action = "c" }
  override func pasteAsPlainText(_ sender: Any?) { action = "v" }
  override func cut(_ sender: Any?) { action = "x" }
  override func selectAll(_ sender: Any?) { action = "a" }
}

extension InterfaceTests {
  @MainActor func testSettingsEditCommands() throws {
    _ = NSApplication.shared
    let window = SettingsWindow(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 60), styleMask: .titled,
      backing: .buffered, defer: false)
    let editor = CommandEditor(frame: NSRect(x: 0, y: 0, width: 200, height: 32))
    editor.isFieldEditor = true
    window.contentView?.addSubview(editor)
    XCTAssertTrue(window.makeFirstResponder(editor))
    for letter in ["c", "v", "x", "a"] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: letter,
          charactersIgnoringModifiers: letter, isARepeat: false, keyCode: 0))
      XCTAssertTrue(window.performKeyEquivalent(with: event))
      XCTAssertEqual(editor.action, letter)
    }
  }
}
