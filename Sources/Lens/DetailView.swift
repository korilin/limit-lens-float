import SwiftUI

extension Preferences {
  func movement(_ delta: Double) -> Color {
    guard delta != 0, palette != 2 else { return .primary }
    let red =
      dark ? Color(red: 1, green: 0.43, blue: 0.43) : Color(red: 0.78, green: 0.1, blue: 0.17)
    let green =
      dark ? Color(red: 0.24, green: 0.84, blue: 0.62) : Color(red: 0.02, green: 0.48, blue: 0.29)
    return (delta > 0) == (palette == 0) ? red : green
  }
}

struct DetailView: View {
  @ObservedObject var store: Store
  let symbol: Symbol
  @State private var period = Period.minute
  @State private var failed = false
  @State private var retry = 0
  var preview: Quote? = nil
  private var quote: Quote? { store.quotes[symbol.id] ?? preview }
  private var chart: History? { store.charts.cached(symbol.id, period, quote: quote) }
  private var quoteDay: String { quote.map { History.tradingDay.string(from: $0.date) } ?? "" }
  var body: some View {
    DetailCard(
      symbol: symbol, quote: quote, prefs: store.prefs,
      delayed: store.delayed(symbol.id) || preview?.stale(store.now) == true,
      period: $period,
      history: chart,
      failed: failed, retry: { retry += 1 }
    )
    .task(id: "\(symbol.id)-\(period.rawValue)-\(retry)-\(quoteDay)") {
      let target = period
      failed = false
      var opening = true
      while !Task.isCancelled {
        if !Market.session(Date()).active {
          guard opening else { break }
          let session = Market.session(Date())
          let current =
            target != .minute || (session != .lunch && session != .closed)
            || chart?.date == History.tradingDay.string(from: Date())
          if current && store.charts.hasDetail(symbol.id, period: target, quote: quote) { return }
        }
        opening = false
        do {
          try await store.refreshChart(symbol.id, period: target, preview: preview)
          try Task.checkCancellation()
          guard let value = store.charts.cached(symbol.id, target, quote: quote),
            target != .minute || value.bars.count > 1
          else {
            throw URLError(.dataNotAllowed)
          }
          failed = false
        } catch {
          if Task.isCancelled { return }
          failed = true
        }
        if !Market.session(Date()).active { break }
        try? await Task.sleep(for: .seconds(60))
      }
    }
  }
}

struct ChartReading {
  let price: Double
  let label: String
  let baseline: Double?
  var change: Double? { baseline.map { price - $0 } }
  var percent: Double? {
    guard let baseline, baseline > 0 else { return nil }
    return (price - baseline) / baseline * 100
  }
}

extension History {
  func fraction(_ index: Int) -> Double {
    if let slot = bars[index].minute { return Double(slot) / 240 }
    return (Double(index) + 0.5) / Double(bars.count)
  }
  func nearest(_ pointer: CGFloat?) -> Int? {
    guard let pointer, (0...1).contains(pointer) else { return nil }
    return bars.indices.min { abs(fraction($0) - pointer) < abs(fraction($1) - pointer) }
  }
  func reading(_ pointer: CGFloat?) -> ChartReading? {
    guard let index = nearest(pointer) else { return nil }
    let bar = bars[index]
    if period == .minute {
      let label = String(date.suffix(4).prefix(2)) + "-" + String(date.suffix(2)) + " " + bar.label
      return ChartReading(price: bar.close, label: label, baseline: previous)
    }
    return ChartReading(
      price: bar.close, label: bar.label, baseline: index > 0 ? bars[index - 1].close : candleBase)
  }
}

struct DetailCard: View {
  @State var pointer: CGFloat? = nil
  static let size = CGSize(width: 384, height: 432)
  let symbol: Symbol
  let quote: Quote?
  let prefs: Preferences
  let delayed: Bool
  @Binding var period: Period
  let history: History?
  let failed: Bool
  let retry: () -> Void
  private var accent: Color { prefs.dark ? .mint : .teal }
  private func price(_ value: Double?) -> String { value.map(symbol.price) ?? "—" }
  private func amount(_ value: Double) -> String {
    value >= 1e8 ? String(format: "%.2f亿", value / 1e8) : String(format: "%.1f万", value / 1e4)
  }
  private func metric(_ title: String, _ value: String) -> some View {
    HStack(spacing: 3) {
      Text(title).foregroundStyle(.secondary)
      Spacer(minLength: 1)
      Text(value).fontWeight(.medium).minimumScaleFactor(0.7)
    }.frame(maxWidth: .infinity).lineLimit(1)
  }
  var body: some View {
    let reading = history?.reading(pointer)
    let percent = reading == nil ? quote?.percent : reading?.percent
    let change =
      reading == nil ? quote.flatMap { q in q.previous.map { q.price - $0 } } : reading?.change
    VStack(spacing: 9) {
      HStack {
        Text(quote?.symbol.name ?? symbol.name).font(.system(size: 15, weight: .semibold))
          .lineLimit(1)
        Text(symbol.id.uppercased()).foregroundStyle(.secondary)
        Spacer()
        if delayed {
          Text("报价延迟").foregroundStyle(.orange)
        }
        if let reading {
          Text(reading.label).foregroundStyle(accent)
        } else if let quote {
          Text(Market.detail.string(from: quote.date)).foregroundStyle(.secondary)
        }
      }
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(price(reading?.price ?? quote?.price)).font(.system(size: 24, weight: .semibold))
        if let change { Text(String(format: symbol.isETF ? "%+.3f" : "%+.2f", change)) }
        if let percent {
          Text(String(format: "%+.2f%%", percent)).bold()
        } else if reading != nil {
          Text("—").help("缺少上一周期收盘价")
        }
        Spacer()
        if failed && history != nil {
          Text(period == .minute ? "本地分时" : "缓存数据").foregroundStyle(.orange)
        }
      }.foregroundStyle(prefs.movement(percent ?? 0))
      HStack(spacing: 4) {
        ForEach(Period.allCases, id: \.self) { option in
          Button {
            pointer = nil
            period = option
          } label: {
            Text(option.title).fontWeight(.medium).frame(maxWidth: .infinity).frame(height: 24)
              .foregroundStyle(period == option ? accent : Color.secondary)
              .background(
                period == option ? accent.opacity(0.15) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
              )
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
      }.padding(2).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
      Group {
        if let history, history.period != .minute || history.bars.count > 1 {
          PricePlot(history: history, symbol: symbol, prefs: prefs, pointer: $pointer).id(period)
        } else if failed {
          VStack {
            Text("暂无图表数据").foregroundStyle(.secondary)
            Button("重新加载", action: retry)
          }
        } else {
          ProgressView().controlSize(.small)
        }
      }.frame(maxWidth: .infinity).frame(height: 233)
      Divider()
      HStack(spacing: 16) {
        metric("今开", price(quote?.open))
        metric("最高", price(quote?.high))
        metric("成交额", quote?.amount.map(amount) ?? "—")
      }
      HStack(spacing: 16) {
        metric("昨收", price(quote?.previous))
        metric("最低", price(quote?.low))
        metric("换手率", quote?.turnover.map { String(format: "%.2f%%", $0) } ?? "—")
      }
    }
    .font(.system(size: 11)).monospacedDigit().padding(16)
    .frame(width: Self.size.width, height: Self.size.height)
    .background(prefs.dark ? Color(red: 0.082, green: 0.099, blue: 0.123) : Color.white)
    .clipShape(RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.15)))
    .environment(\.colorScheme, prefs.dark ? .dark : .light)
  }
}

struct PricePlot: View {
  let history: History
  let symbol: Symbol
  let prefs: Preferences
  @Binding var pointer: CGFloat?
  private var intraday: Bool { history.period == .minute }
  private var bars: [Bar] { history.bars }
  private var blue: Color { prefs.dark ? .cyan : .blue }
  private var gold: Color { prefs.dark ? .yellow : .orange }
  private var selected: Int { history.nearest(pointer) ?? bars.count - 1 }
  var body: some View {
    let bar = bars[selected]
    VStack(spacing: 5) {
      HStack(spacing: 7) {
        if intraday {
          Text(verbatim: minuteLabel(bar))
          Text("价格 " + symbol.price(bar.close)).foregroundStyle(blue)
          if let avg = bar.average { Text("均价 " + symbol.price(avg)).foregroundStyle(gold) }
          if let prev = history.previous {
            Text("昨收 " + symbol.price(prev)).foregroundStyle(.secondary)
          }
        } else {
          Text(bar.label)
          Text("开 " + symbol.price(bar.open))
          Text("高 " + symbol.price(bar.high))
          Text("低 " + symbol.price(bar.low))
          Text("收 " + symbol.price(bar.close))
        }
        Spacer(minLength: 0)
      }.lineLimit(1).minimumScaleFactor(0.75)
      GeometryReader { proxy in
        VStack(spacing: 4) {
          Canvas { context, size in
            draw(&context, size: size)
          }
          Divider()
          VolumePlot(history: history, prefs: prefs, index: selected, tracking: pointer != nil)
            .frame(height: 61)
        }.contentShape(Rectangle()).onContinuousHover { phase in
          switch phase {
          case .active(let location):
            let value = (location.x - 52) / max(1, proxy.size.width - 55)
            pointer = (0...1).contains(value) ? value : nil
          case .ended: pointer = nil
          }
        }
      }
      HStack {
        Text(intraday ? "09:30" : bars[0].label)
        Spacer()
        Text(intraday ? "11:30 / 13:00" : "不复权")
        Spacer()
        Text(intraday ? "15:00" : history.date)
      }.padding(.leading, 52).foregroundStyle(.secondary)
    }.font(.system(size: 10).monospacedDigit())
  }

  private func minuteLabel(_ bar: Bar) -> String {
    let month = history.date.suffix(4).prefix(2)
    let day = history.date.suffix(2)
    return "\(month)/\(day) \(bar.label)"
  }

  private func draw(_ context: inout GraphicsContext, size: CGSize) {
    var low = bars.map { min($0.low, $0.average ?? $0.low) }.min()!
    var high = bars.map { max($0.high, $0.average ?? $0.high) }.max()!
    if let prev = history.previous {
      let radius = max(high - prev, prev - low)
      high = prev + radius
      low = prev - radius
    }
    let padding = max((high - low) * 0.06, high * 0.0005)
    low -= padding
    high += padding
    let width = size.width - 55
    func x(_ i: Int) -> CGFloat { 52 + width * history.fraction(i) }
    func y(_ value: Double) -> CGFloat { 7 + (size.height - 14) * (high - value) / (high - low) }
    func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, dashed: Bool = false) {
      var path = Path()
      path.move(to: a)
      path.addLine(to: b)
      context.stroke(
        path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: dashed ? [3, 3] : []))
    }
    for i in 0...4 {
      let value = low + (high - low) * Double(i) / 4
      let reference = i == 2 && history.previous != nil
      line(
        CGPoint(x: 52, y: y(value)), CGPoint(x: 52 + width, y: y(value)),
        .primary.opacity(reference ? 0.45 : 0.10), dashed: reference)
      context.draw(
        Text(symbol.price(value)).foregroundColor(.secondary), at: CGPoint(x: 46, y: y(value)),
        anchor: .trailing)
    }
    if intraday {
      func curve(_ field: KeyPath<Bar, Double?>, _ color: Color) {
        var path = Path()
        var previousMinute: Int?
        for i in bars.indices {
          guard let value = bars[i][keyPath: field] else { continue }
          let point = CGPoint(x: x(i), y: y(value))
          if path.isEmpty || (bars[i].minute ?? 0) > (previousMinute ?? 0) + 1 {
            path.move(to: point)
          } else {
            path.addLine(to: point)
          }
          previousMinute = bars[i].minute
        }
        context.stroke(path, with: .color(color), lineWidth: 1.4)
      }
      curve(\.average, gold)
      curve(\.plotClose, blue)
    } else {
      let w = max(1, min(9, width / Double(bars.count) * 0.7))
      for (i, bar) in bars.enumerated() {
        let color = prefs.movement(bar.close - bar.open)
        line(CGPoint(x: x(i), y: y(bar.high)), CGPoint(x: x(i), y: y(bar.low)), color)
        let rect = CGRect(
          x: x(i) - w / 2, y: y(max(bar.open, bar.close)), width: w,
          height: max(1, abs(y(bar.open) - y(bar.close))))
        context.fill(Path(rect), with: .color(color))
      }
    }
    let index = selected
    if pointer != nil {
      line(
        CGPoint(x: x(index), y: 5), CGPoint(x: x(index), y: size.height - 5), .primary.opacity(0.5),
        dashed: true)
    }
    if intraday || pointer != nil {
      context.fill(
        Path(ellipseIn: CGRect(x: x(index) - 3, y: y(bars[index].close) - 3, width: 6, height: 6)),
        with: .color(blue))
    }
  }
}
extension Bar { fileprivate var plotClose: Double? { close } }
