import SwiftUI

struct PanelView: View {
  @ObservedObject var store: Store
  let settings: () -> Void
  let hide: () -> Void
  var hover: ((Symbol, Bool) -> Void)? = nil
  private var p: Preferences { store.prefs }
  private var accent: Color {
    store.warning
      ? .orange : store.session.active ? Color(red: 0.16, green: 0.79, blue: 0.68) : .secondary
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 5) {
        if !p.compact {
          Image(systemName: "waveform.path.ecg").foregroundStyle(accent).font(
            .system(size: 15, weight: .bold))
        }
        Text(store.status).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
        Spacer()
        if !p.compact, let date = store.quotes.values.map(\.date).max() {
          Text(
            (Market.calendar.isDate(date, inSameDayAs: store.now) ? Market.clock : Market.detail)
              .string(from: date)
          ).monospacedDigit().foregroundStyle(.secondary)
            .help(Market.detail.string(from: date) + " 上海时间")
        }
        HStack(spacing: 0) {
          modeButton(false)
          modeButton(true)
        }.padding(2).background(.primary.opacity(0.075), in: Capsule())
      }.frame(height: p.compact ? 28 : 36)
      Divider().frame(height: 1)
      if !p.indices.isEmpty {
        IndexStrip(store: store, hover: hover).frame(height: p.indexHeight)
      }
      FlowStrip(store: store)
        .frame(height: p.compact ? 22 : 26)
        .contentShape(Rectangle())
        .background { if let hover { RowTracking { hover(MarketFlow.symbol, $0) } } }
      if p.symbols.isEmpty {
        Button("＋ 添加自选", action: settings).frame(height: store.rowHeight)
      } else if p.securities.count > 10 {
        ScrollView { rows }.frame(height: 10 * store.rowHeight)
      } else {
        rows
      }
      if !p.compact {
        Divider().frame(height: 1)
        HStack {
          Button(action: settings) { Label("自选", systemImage: "plus") }
          Spacer()
          Button {
            store.restart(manual: true)
          } label: {
            Image(systemName: "arrow.clockwise")
          }.help("刷新行情")
          Button(action: settings) { Image(systemName: "gearshape") }.help("管理自选和外观")
          Button(action: hide) { Image(systemName: "eye.slash") }.help("隐藏浮窗")
        }.foregroundStyle(.secondary).frame(height: 31)
      }
    }
    .padding(.horizontal, 12)
    .frame(width: store.width, height: store.height)
    .font(.system(size: 11)).buttonStyle(.plain)
    .background {
      ZStack {
        Rectangle().fill(.ultraThinMaterial).opacity(p.opacity)
        (p.dark ? Color(red: 0.045, green: 0.07, blue: 0.10) : Color.white).opacity(
          p.opacity * 0.73)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.12)))
    .contextMenu {
      Button(p.compact ? "常规模式" : "极简模式") { store.prefs.compact.toggle() }
      Button("管理自选与设置…", action: settings)
      Button("隐藏浮窗", action: hide)
    }
    .environment(\.colorScheme, p.dark ? .dark : .light)
    .task(id: store.trendKey) { await store.loadTrends() }
  }

  private func modeButton(_ compact: Bool) -> some View {
    let selected = compact == p.compact
    return Button {
      store.prefs.compact = compact
    } label: {
      Text(compact ? "极简" : "常规")
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(selected ? (p.dark ? Color.mint : Color.teal) : Color.secondary)
        .frame(width: 36, height: 19)
        .background(selected ? Color.mint.opacity(0.18) : .clear, in: Capsule())
        .contentShape(Rectangle())
    }.accessibilityAddTraits(selected ? .isSelected : [])
  }

  var rows: some View {
    VStack(spacing: 0) {
      ForEach(p.securities) { symbol in
        TickerRow(
          symbol: symbol, quote: store.quotes[symbol.id], delayed: store.delayed(symbol.id),
          history: p.compact ? nil : store.trend(symbol.id), prefs: p
        )
        .frame(height: store.rowHeight)
        .contentShape(Rectangle())
        .background { if let hover { RowTracking { hover(symbol, $0) } } }
      }
    }
  }
}

struct TickerRow: View {
  let symbol: Symbol
  let quote: Quote?
  let delayed: Bool
  let history: History?
  let prefs: Preferences
  @State private var flash = false
  private var tint: Color {
    prefs.movement(quote?.percent ?? 0)
  }
  var body: some View {
    HStack(spacing: 4) {
      if delayed {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption2)
      }
      Text(symbol.name).lineLimit(1).truncationMode(.tail).frame(
        maxWidth: .infinity, alignment: .leading)
      if !prefs.compact {
        Sparkline(history: history, tint: tint)
          .frame(width: prefs.size * 6.3, height: prefs.size * 1.8)
        Text(quote.map { symbol.price($0.price) } ?? "—").monospacedDigit()
          .fontWeight(.medium).foregroundStyle(tint)
          .frame(width: prefs.size * 5.3, alignment: .trailing)
      }
      Text(quote.map { String(format: "%+.2f%%", $0.percent) } ?? "—")
        .monospacedDigit().fontWeight(.semibold).foregroundStyle(tint)
        .frame(width: prefs.size * 5.5, height: prefs.size + 10)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }
    .font(.system(size: prefs.size))
    .opacity(delayed ? 0.65 : 1)
    .background(tint.opacity(flash ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 6))
    .onChange(of: quote?.price) { old, _ in
      guard old != nil else { return }
      flash = true
      withAnimation(.easeOut(duration: 0.7)) { flash = false }
    }
  }
}

private struct IndexStrip: View {
  @ObservedObject var store: Store
  let hover: ((Symbol, Bool) -> Void)?
  private var p: Preferences { store.prefs }
  var body: some View {
    let symbols = p.indices
    let columns = max(1, min(p.indexColumns, symbols.count))
    let width = (store.width - 24 - CGFloat(columns - 1) * 5) / CGFloat(columns)
    ScrollView(.horizontal) {
      HStack(spacing: 5) {
        ForEach(symbols) { symbol in
          tile(symbol).frame(width: width)
            .background { if let hover { RowTracking { hover(symbol, $0) } } }
        }
      }.scrollTargetLayout()
    }
    .scrollIndicators(.hidden)
    .scrollTargetBehavior(.viewAligned)
    .scrollDisabled(symbols.count <= columns)
    .frame(height: p.indexHeight - 10)
  }
  private func tile(_ symbol: Symbol) -> some View {
    let quote = store.quotes[symbol.id]
    let color = p.movement(quote?.percent ?? 0)
    let delayed = store.delayed(symbol.id)
    return VStack(spacing: 1) {
      Text(symbol.name).font(.system(size: p.size * 0.85, weight: .medium))
        .foregroundStyle(delayed ? Color.orange : Color.primary)
      if !p.compact {
        Text(quote.map { symbol.price($0.price) } ?? "—")
          .font(.system(size: p.size, weight: .semibold)).foregroundStyle(color)
        Sparkline(history: store.trend(symbol.id), tint: color).frame(height: p.size * 1.24)
      }
      Text(quote.map { String(format: "%+.2f%%", $0.percent) } ?? "—")
        .font(.system(size: p.size * 0.9, weight: .semibold)).foregroundStyle(color)
    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
      .padding(.horizontal, 4).frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
      .accessibilityElement(children: .combine)
  }
}
