import SwiftUI

extension MarketFlow {
  static func money(_ n: Double?, signed: Bool = false) -> String {
    guard let n else { return "—" }
    let sign = signed && n > 0 ? "+" : ""
    return sign + String(format: "%.0f亿", n / 1e8)
  }
  func change(_ i: Int) -> Double? {
    guard let current = total(day, i), let old = total(prior, i), old > 0 else { return nil }
    return 100 * (current / old - 1)
  }
  func percent(_ i: Int) -> String { change(i).map { String(format: "%+.1f%%", $0) } ?? "—" }
  func shortDate(_ d: String?) -> String {
    guard let d else { return "—" }
    return "\(d.dropFirst(4).prefix(2))/\(d.suffix(2))"
  }
}

struct FlowStrip: View {
  @ObservedObject var store: Store
  var body: some View {
    let f = store.flow
    let p = store.prefs
    let i = f.comparisonSlot(at: store.now) ?? 0
    let otherDay = f.day != nil && f.day != History.tradingDay.string(from: store.now)
    let time = String(Market.stamp.string(from: store.now).dropFirst(8).prefix(4))
    let expected =
      store.session == .closed ? 240 : store.session == .lunch ? 120 : Bar.slot(time) ?? 0
    let lag = f.day != nil && expected > i + (store.session.active ? 1 : 0)
    HStack(spacing: 4) {
      if !p.compact {
        Image(systemName: "chart.bar.fill").foregroundStyle(p.dark ? Color.mint : .teal)
      }
      Text(otherDay ? f.shortDate(f.day) : "两市").foregroundStyle(.secondary)
      Text(MarketFlow.money(f.total(f.day, i))).fontWeight(.semibold)
      if lag && !otherDay { Image(systemName: "clock").foregroundStyle(.orange) }
      Spacer(minLength: 1)
      if !p.compact { Text("较上日同期").foregroundStyle(.secondary) }
      Text(f.percent(i)).foregroundStyle(p.movement(f.change(i) ?? 0)).fontWeight(.semibold)
    }.font(.system(size: p.size * 0.87)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
      .padding(.horizontal, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
      .accessibilityLabel("沪深两市成交额 \(MarketFlow.money(f.total(f.day,i)))，较上日同期 \(f.percent(i))")
  }
}

struct FlowDetail: View {
  @ObservedObject var store: Store
  @State private var pointer: Int?
  var body: some View {
    let f = store.flow
    let i = pointer ?? f.comparisonSlot(at: store.now) ?? 0
    let p = store.prefs
    let current = f.total(f.day, i)
    let prior = f.total(f.prior, i)
    let delta = current.flatMap { n in prior.map { n - $0 } }
    let accent: Color = p.dark ? .mint : .teal
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("沪深两市成交额").font(.headline)
        Spacer()
        Text(f.shortDate(f.day) + "  " + MarketFlow.label(i)).foregroundStyle(.secondary)
      }
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(MarketFlow.money(current)).font(.system(size: 24, weight: .semibold))
        Text(MarketFlow.money(delta, signed: true))
        Text(f.percent(i)).fontWeight(.semibold)
      }.foregroundStyle(p.movement(f.change(i) ?? 0))
      HStack {
        Text("━  " + f.shortDate(f.day)).foregroundStyle(accent)
        Text("┄  " + f.shortDate(f.prior)).foregroundStyle(.secondary)
        Spacer()
        Text("上日同期  " + MarketFlow.money(prior))
      }
      if f.latest != nil {
        FlowChart(
          flow: f, accent: accent, end: f.comparisonSlot(at: store.now) ?? 0, pointer: $pointer
        ).frame(height: 158)
      } else {
        Text("暂无两市成交额").foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 158)
      }
      Divider()
      HStack {
        Text("沪市  " + MarketFlow.money(f.sh[f.day ?? ""]?[i]))
        Spacer()
        Text("深市  " + MarketFlow.money(f.sz[f.day ?? ""]?[i]))
        Spacer()
        Text("上日全天  " + MarketFlow.money(f.total(f.prior, 240)))
      }
      Text("按上证指数与深证综指的累计成交额合计，按交易分钟对齐。").foregroundStyle(.secondary)
    }.font(.system(size: 11)).monospacedDigit().padding(16)
      .frame(width: DetailCard.size.width, height: DetailCard.size.height)
      .background(p.dark ? Color(red: 0.082, green: 0.099, blue: 0.123) : Color.white)
      .clipShape(RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.15)))
      .environment(\.colorScheme, p.dark ? .dark : .light)
  }
}

private struct FlowChart: View {
  let flow: MarketFlow
  let accent: Color
  let end: Int
  @Binding var pointer: Int?
  var body: some View {
    let dates = [flow.prior, flow.day]
    let curves = dates.enumerated().map { index, date in
      (0...240).map { index == 1 && $0 > end ? nil : flow.total(date, $0) }
    }
    let peak = max(1, curves.flatMap { $0 }.compactMap { $0 }.max() ?? 0) * 1.04
    GeometryReader { proxy in
      Canvas { ctx, size in
        let width = size.width - 54
        let h = size.height - 25
        func x(_ i: Int) -> CGFloat { 48 + width * Double(i) / 240 }
        func y(_ n: Double) -> CGFloat { 6 + h * (1 - n / peak) }
        for j in 0...3 {
          let n = Double(j) * peak / 3
          ctx.draw(
            Text(MarketFlow.money(n)).foregroundColor(.secondary), at: CGPoint(x: 43, y: y(n)),
            anchor: .trailing)
          var line = Path()
          line.move(to: CGPoint(x: x(0), y: y(n)))
          line.addLine(to: CGPoint(x: x(240), y: y(n)))
          ctx.stroke(line, with: .color(.secondary.opacity(0.2)))
        }
        for (j, curve) in curves.enumerated() {
          let color: Color = j == 0 ? .secondary : accent
          var path = Path()
          var connected = false
          for (i, value) in curve.enumerated() {
            guard let value else {
              connected = false
              continue
            }
            let point = CGPoint(x: x(i), y: y(value))
            if connected { path.addLine(to: point) } else { path.move(to: point) }
            connected = true
            if i == (pointer ?? end) {
              ctx.fill(
                Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)),
                with: .color(color))
            }
          }
          ctx.stroke(
            path, with: .color(color),
            style: StrokeStyle(lineWidth: j == 0 ? 1.3 : 1.8, dash: j == 0 ? [4, 3] : []))
        }
        if let pointer {
          var cross = Path()
          cross.move(to: CGPoint(x: x(pointer), y: 0))
          cross.addLine(to: CGPoint(x: x(pointer), y: h + 6))
          ctx.stroke(cross, with: .color(.secondary))
        }
        for i in [0, 120, 240] {
          ctx.draw(
            Text(i == 120 ? "11:30 / 13:00" : MarketFlow.label(i)).foregroundColor(.secondary),
            at: CGPoint(x: x(i), y: size.height - 6),
            anchor: i == 0 ? .leading : i == 240 ? .trailing : .center)
        }
      }.onContinuousHover { phase in
        switch phase {
        case .active(let loc):
          pointer = max(
            0, min(end, Int(((loc.x - 48) * 240 / max(1, proxy.size.width - 54)).rounded())))
        case .ended: pointer = nil
        }
      }
    }
  }
}
