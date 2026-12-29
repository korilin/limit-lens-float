import SwiftUI

extension History {
  func meanVolume(_ count: Int, at i: Int) -> Double? {
    guard count > 0, i >= count - 1, bars.indices.contains(i) else { return nil }
    let values = bars[(i - count + 1)...i].compactMap(\.volume)
    return values.count == count ? values.reduce(0, +) / Double(count) : nil
  }
}

struct VolumePlot: View {
  let history: History
  let prefs: Preferences
  let index: Int
  let tracking: Bool
  @State private var amount = false
  private var candles: Bool { history.period != .minute }
  private func format(_ value: Double?, money: Bool = false) -> String {
    guard let value else { return "—" }
    let n = money ? value : value / 100
    let unit = money ? "元" : "手"
    if n >= 1e8 { return String(format: "%.2f亿", n / 1e8) + unit }
    if n >= 1e4 { return String(format: "%.2f万", n / 1e4) + unit }
    return String(format: "%.0f", n) + unit
  }
  var body: some View {
    let bars = history.bars
    let selected = bars[index]
    let field: KeyPath<Bar, Double?> = amount ? \.amount : \.volume
    let peak = bars.compactMap { $0[keyPath: field] }.max()
    VStack(spacing: 2) {
      HStack(spacing: 6) {
        Button {
          amount.toggle()
        } label: {
          HStack(spacing: 3) {
            Text(amount ? "成交额" : "成交量")
            if !candles { Image(systemName: "arrow.left.arrow.right").font(.system(size: 8)) }
          }.foregroundStyle(prefs.dark ? Color.mint : Color.teal)
        }.buttonStyle(.plain).disabled(
          !bars.contains { $0.amount != nil && $0.volume != nil } || candles
        )
        .help("切换成交量和成交额")
        Text(format(selected[keyPath: field], money: amount))
        if candles {
          Text("MA5 " + format(history.meanVolume(5, at: index))).foregroundStyle(.orange)
          Text("MA10 " + format(history.meanVolume(10, at: index))).foregroundStyle(.purple)
        } else {
          Text(
            (amount ? "量 " : "额 ")
              + format(amount ? selected.volume : selected.amount, money: !amount)
          ).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }.lineLimit(1).minimumScaleFactor(0.72)
      Canvas { ctx, size in
        guard let peak, peak > 0 else {
          ctx.draw(
            Text("暂无量能数据").foregroundColor(.secondary),
            at: CGPoint(x: size.width / 2, y: size.height / 2))
          return
        }
        let width = size.width - 55
        let w = max(1, width / Double(candles ? bars.count : 240) * 0.72)
        func x(_ i: Int) -> Double { 52 + width * history.fraction(i) }
        func y(_ v: Double) -> Double { size.height * (1 - v / peak) }
        ctx.draw(
          Text(format(peak, money: amount)).font(.system(size: 8)).foregroundColor(.secondary),
          at: CGPoint(x: 46, y: 6), anchor: .trailing)
        for (i, b) in bars.enumerated() {
          guard let v = b[keyPath: field], v > 0 else { continue }
          let base = candles ? b.open : i > 0 ? bars[i - 1].close : history.previous ?? b.open
          let color = prefs.movement(b.close - base)
          let height = max(1, size.height - y(v))
          let rect = CGRect(x: x(i) - w / 2, y: size.height - height, width: w, height: height)
          ctx.fill(Path(rect), with: .color(color.opacity(tracking && index == i ? 1 : 0.74)))
        }
        if candles {
          for n in [5, 10] {
            var line = Path()
            var connected = false
            for i in bars.indices {
              guard let v = history.meanVolume(n, at: i) else {
                connected = false
                continue
              }
              let point = CGPoint(x: x(i), y: y(v))
              if connected { line.addLine(to: point) } else { line.move(to: point) }
              connected = true
            }
            ctx.stroke(line, with: .color(n == 5 ? .orange : .purple), lineWidth: 1.1)
          }
        }
        if tracking {
          var line = Path()
          line.move(to: CGPoint(x: x(index), y: 0))
          line.addLine(to: CGPoint(x: x(index), y: size.height))
          ctx.stroke(
            line, with: .color(.primary.opacity(0.65)),
            style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
      }
    }
  }
}
