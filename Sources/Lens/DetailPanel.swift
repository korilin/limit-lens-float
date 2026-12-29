import SwiftUI

@MainActor
final class DetailPanel {
  private let window = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  private var pending: Task<Void, Never>?
  private var closing: Task<Void, Never>?
  private var hovered: String?
  private var showing: String?

  init() {
    window.isReleasedWhenClosed = false
    window.hidesOnDeactivate = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.level = .floating
    window.hasShadow = true
    window.acceptsMouseMovedEvents = true
    window.title = "行情详情"
  }

  static func frame(panel: CGRect, screen: CGRect, y: CGFloat) -> CGRect {
    let size = DetailCard.size
    let right = panel.maxX + 6
    let left = panel.minX - size.width - 6
    let x =
      right + size.width <= screen.maxX
        || (left < screen.minX && screen.maxX - panel.maxX > panel.minX - screen.minX)
      ? right : left
    return CGRect(
      x: max(screen.minX, min(x, screen.maxX - size.width)),
      y: max(screen.minY, min(y - size.height / 2, screen.maxY - size.height)), width: size.width,
      height: size.height)
  }

  func hover(_ symbol: Symbol, entered: Bool, panel: NSPanel, store: Store) {
    if !entered {
      guard hovered == symbol.id else { return }
      hovered = nil
      pending?.cancel()
      scheduleClose()
      return
    }
    guard panel.isVisible, !panel.ignoresMouseEvents else { return }
    closing?.cancel()
    pending?.cancel()
    hovered = symbol.id
    guard showing != symbol.id else { return }
    pending = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
      guard let self, panel.isVisible, !panel.ignoresMouseEvents,
        panel.frame.contains(NSEvent.mouseLocation), NSEvent.pressedMouseButtons == 0,
        let screen = panel.screen
      else { return }
      self.showing = symbol.id
      let view = Group {
        if symbol.id == MarketFlow.symbol.id {
          FlowDetail(store: store)
        } else {
          DetailView(store: store, symbol: symbol)
        }
      }.id(symbol.id)
        .onHover { [weak self] inside in
          if inside {
            self?.closing?.cancel()
          } else if self?.hovered == nil {
            self?.scheduleClose()
          }
        }
      let host = NSHostingView(rootView: view)
      host.sizingOptions = []
      self.window.contentView = host
      self.window.collectionBehavior = panel.collectionBehavior
      self.window.setFrame(
        Self.frame(panel: panel.frame, screen: screen.visibleFrame, y: NSEvent.mouseLocation.y),
        display: true)
      if self.window.parent == nil { panel.addChildWindow(self.window, ordered: .above) }
      self.window.orderFrontRegardless()
    }
  }

  private func scheduleClose() {
    closing?.cancel()
    closing = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
      guard let self, self.hovered == nil else { return }
      if self.window.isVisible && self.window.frame.contains(NSEvent.mouseLocation) {
        self.scheduleClose()
      } else {
        self.dismiss()
      }
    }
  }

  func dismiss() {
    pending?.cancel()
    closing?.cancel()
    hovered = nil
    showing = nil
    window.parent?.removeChildWindow(window)
    window.orderOut(nil)
    window.contentView = nil
  }
}

// A non-activating panel must receive hover while another application has focus.
// Let the underlying row handle scrolling, window dragging and contextual menus.
struct RowTracking: NSViewRepresentable {
  let change: (Bool) -> Void
  final class Area: NSView {
    var change: ((Bool) -> Void)?
    override init(frame: NSRect) {
      super.init(frame: frame)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
          owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { change?(true) }
    override func mouseExited(with event: NSEvent) { change?(false) }
  }
  func makeNSView(context: Context) -> Area { Area(frame: .zero) }
  func updateNSView(_ view: Area, context: Context) { view.change = change }
}
