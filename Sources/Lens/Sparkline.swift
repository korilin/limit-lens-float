import SwiftUI

struct Sparkline: View {
  let history: History?
  let tint: Color
  var body: some View {
    Canvas { context, size in
      guard let history, let last = history.bars.last else {
        context.draw(
          Text("—").foregroundColor(.secondary), at: CGPoint(x: size.width / 2, y: size.height / 2))
        return
      }
      let reference = history.previous ?? last.close
      let prices = history.bars.map(\.close)
      let low = min(reference, prices.min() ?? reference)
      let high = max(reference, prices.max() ?? reference)
      let span = max(high - low, 0.00001)
      func y(_ value: Double) -> CGFloat {
        high == low ? size.height / 2 : 2 + (size.height - 4) * (high - value) / span
      }
      var guide = Path()
      guide.move(to: CGPoint(x: 0, y: y(reference)))
      guide.addLine(to: CGPoint(x: size.width, y: y(reference)))
      context.stroke(
        guide, with: .color(.primary.opacity(0.28)),
        style: StrokeStyle(lineWidth: 0.7, dash: [2, 2]))
      var path = Path()
      var point = CGPoint.zero
      var previousMinute: Int?
      for bar in history.bars {
        guard let minute = bar.minute else { continue }
        point = CGPoint(x: 2 + (size.width - 4) * Double(minute) / 240, y: y(bar.close))
        if path.isEmpty || minute > (previousMinute ?? 0) + 1 {
          path.move(to: point)
        } else {
          path.addLine(to: point)
        }
        previousMinute = minute
      }
      context.stroke(
        path, with: .color(tint), style: StrokeStyle(lineWidth: 1.05, lineJoin: .round))
      context.fill(
        Path(ellipseIn: CGRect(x: point.x - 1.8, y: point.y - 1.8, width: 3.6, height: 3.6)),
        with: .color(tint))
    }
    .accessibilityLabel(history == nil ? "暂无分时数据" : "当日分时走势")
    .allowsHitTesting(false)
  }
}
