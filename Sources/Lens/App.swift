import Carbon.HIToolbox
import SwiftUI

final class FloatingPanel: NSPanel {
  var compact = false
  var empty = false

  // AppKit window coordinates start at the bottom left. Leave the controls
  // and the scroll bar to SwiftUI, even in a non-activating panel.
  static func canDrag(
    at point: NSPoint, size: NSSize, compact: Bool, empty: Bool, scrollable: Bool
  )
    -> Bool
  {
    if point.x < 12 { return true }
    if !compact && point.y < 36 { return false }
    if point.y >= size.height - (compact ? 37 : 41) { return point.x < size.width - 92 }
    if scrollable && point.x >= size.width - 26 { return false }
    return !empty
  }
  var scrollable = false

  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
      Self.canDrag(
        at: event.locationInWindow, size: frame.size, compact: compact,
        empty: empty, scrollable: scrollable)
    {
      performDrag(with: event)
      return
    }
    super.sendEvent(event)
  }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

// Accessory apps have no standard Edit menu to route keyboard equivalents.
final class SettingsWindow: NSWindow {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, let editor = firstResponder as? NSTextView, editor.isFieldEditor,
      event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
    else { return super.performKeyEquivalent(with: event) }
    switch event.charactersIgnoringModifiers?.lowercased() {
    case "c": editor.copy(nil)
    case "v": editor.pasteAsPlainText(nil)
    case "x": editor.cut(nil)
    case "a": editor.selectAll(nil)
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }
}

@main
@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  static func main() {
    let application = NSApplication.shared
    let delegate = App()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { application.run() }
  }
  let store = Store()
  let detail = DetailPanel()
  let panel = FloatingPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  var settings: NSWindow?
  var item: NSStatusItem!
  var shortcut: EventHotKeyRef?
  var settle: Timer?
  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(
      systemSymbolName: "waveform.path.ecg", accessibilityDescription: "LimitLens Float")
    item.button?.toolTip = "LimitLens Float"
    item.menu = NSMenu()
    item.menu?.delegate = self
    panel.title = "LimitLens Float"
    panel.level = .floating
    panel.isFloatingPanel = true
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isMovable = true
    panel.acceptsMouseMovedEvents = true
    panel.isReleasedWhenClosed = false
    let host = NSHostingView(
      rootView: PanelView(
        store: store, settings: { [weak self] in self?.edit() },
        hide: { [weak self] in self?.toggle() },
        hover: { [weak self] symbol, entered in
          guard let self else { return }
          self.detail.hover(symbol, entered: entered, panel: self.panel, store: self.store)
        }))
    host.sizingOptions = []
    panel.contentView = host
    store.changed = { [weak self] in self?.configure() }
    configure()
    panel.delegate = self
    panel.orderFrontRegardless()
    installShortcut()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
    store.restart()
  }

  func configure() {
    detail.dismiss()
    panel.compact = store.prefs.compact
    panel.empty = store.prefs.symbols.isEmpty
    panel.scrollable = store.prefs.securities.count > 10
    panel.ignoresMouseEvents = store.prefs.passthrough
    panel.collectionBehavior =
      store.prefs.allSpaces
      ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle] : [.ignoresCycle]
    let size = NSSize(width: store.width, height: store.height)
    guard panel.frame.size != size || !panel.isVisible else { return }
    let rect = NSScreen.main?.visibleFrame ?? .zero
    var anchor = NSPoint(x: rect.maxX - 12, y: rect.maxY - 12)
    if panel.isVisible {
      anchor = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
    } else if let value = store.defaults.string(forKey: "position") {
      anchor = NSPointFromString(value)
    }
    let frame = NSRect(
      x: anchor.x - size.width, y: anchor.y - size.height, width: size.width, height: size.height)
    panel.setFrame(frame, display: true)
    constrain()
  }
  func windowDidMove(_ notification: Notification) {
    detail.dismiss()
    settle?.invalidate()
    settle = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) { [weak self] _ in
      Task { @MainActor in self?.constrain() }
    }
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) { constrain() }
  func constrain() {
    guard let bounds = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
    var f = panel.frame
    let inset = store.prefs.snap ? 8.0 : 0.0
    let b = bounds.insetBy(dx: inset, dy: inset)
    func fit(_ x: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
      if store.prefs.snap && x < low + 12 { return low }
      if store.prefs.snap && x > high - 12 { return high }
      return max(low, min(x, high))
    }
    f.origin.x = fit(f.minX, b.minX, b.maxX - f.width)
    f.origin.y = fit(f.minY, b.minY, b.maxY - f.height)
    if panel.frame != f { panel.setFrameOrigin(f.origin) }
    store.defaults.set(NSStringFromPoint(NSPoint(x: f.maxX, y: f.maxY)), forKey: "position")
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    func add(_ name: String, _ action: Selector) {
      let entry = menu.addItem(withTitle: name, action: action, keyEquivalent: "")
      entry.target = self
    }
    add(
      (panel.isVisible ? "隐藏浮窗" : "显示浮窗") + (shortcut == nil ? "（快捷键不可用）" : "    ⌃⌥L"),
      #selector(toggle))
    add("自选与设置…", #selector(edit))
    add(store.prefs.compact ? "切换常规模式" : "切换极简模式", #selector(compact))
    add(store.prefs.passthrough ? "关闭鼠标穿透" : "开启鼠标穿透", #selector(pass))
    add("刷新行情", #selector(refresh))
    menu.addItem(.separator())
    add("退出 LimitLens Float", #selector(quit))
  }
  @objc func toggle() {
    detail.dismiss()
    if panel.isVisible {
      panel.orderOut(nil)
    } else {
      constrain()
      panel.orderFrontRegardless()
    }
  }
  @objc func edit() {
    detail.dismiss()
    if settings == nil {
      let w = SettingsWindow(
        contentViewController: NSHostingController(rootView: SettingsView(store: store)))
      w.styleMask = [.titled, .closable, .miniaturizable]
      w.title = "LimitLens Float · 设置"
      w.isReleasedWhenClosed = false
      w.center()
      settings = w
    }
    NSApp.activate(ignoringOtherApps: true)
    settings?.makeKeyAndOrderFront(nil)
  }
  @objc func pass() { store.prefs.passthrough.toggle() }
  @objc func compact() { store.prefs.compact.toggle() }
  @objc func wake() { store.restart() }
  @objc func refresh() { store.restart(manual: true) }
  @objc func quit() { NSApp.terminate(nil) }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    panel.orderFrontRegardless()
    return true
  }
  func applicationWillTerminate(_ notification: Notification) { store.disk?.flush() }
  func installShortcut() {
    var event = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, _ in
        DispatchQueue.main.async { (NSApp.delegate as? App)?.toggle() }
        return noErr
      }, 1, &event, nil, nil)
    guard status == noErr else { return }
    RegisterEventHotKey(
      UInt32(kVK_ANSI_L), UInt32(controlKey | optionKey),
      EventHotKeyID(signature: 0x4C4C_4654, id: 1), GetApplicationEventTarget(), 0, &shortcut)
  }
}
