import Foundation

enum Period: String, CaseIterable, Codable {
  case minute, day, week, month
  var title: String {
    switch self {
    case .minute: return "分时"
    case .day: return "日 K"
    case .week: return "周 K"
    case .month: return "月 K"
    }
  }
}

struct Bar: Codable {
  let label: String
  let open, close, high, low: Double
  var minute: Int?
  var average: Double?
  // Shares and CNY for the interval, plus cumulative values for live tick deltas.
  var volume: Double?
  var amount: Double?
  var totalVolume: Double?
  var totalAmount: Double?

  static func delta(_ current: Double?, _ previous: Double?) -> Double? {
    guard let current, let previous, current >= previous else { return nil }
    return current - previous
  }

  static func slot(_ hhmm: String) -> Int? {
    guard hhmm.count == 4, let h = Int(hhmm.prefix(2)), let m = Int(hhmm.suffix(2)),
      (0..<60).contains(m)
    else { return nil }
    switch h * 60 + m {
    case 570...690: return h * 60 + m - 570
    case 780...900: return h * 60 + m - 660
    default: return nil
    }
  }
}

struct History: Codable {
  let period: Period
  let bars: [Bar]
  let date: String
  let previous: Double?
  var candleBase: Double?
  static func candles(_ bars: [Bar], period: Period, base: Double? = nil) -> History {
    let prior = bars.count > 60 ? bars[bars.count - 61].close : base
    return History(
      period: period, bars: Array(bars.suffix(60)), date: bars.last!.label, previous: nil,
      candleBase: prior)
  }
  static let tradingDay = Market.formatter("yyyyMMdd")

  static func parse(_ body: String, id: String, period: Period) throws -> History {
    let error = URLError(.cannotParseResponse)
    guard let root = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
      let data = root["data"] as? [String: Any], let item = data[id] as? [String: Any]
    else { throw error }
    func price(_ value: Any) -> Double? {
      guard let n = Double(String(describing: value)), n.isFinite, n > 0 else { return nil }
      return n
    }
    if period == .minute {
      guard let day = item["data"] as? [String: Any], let date = day["date"] as? String,
        date.count == 8, let rows = day["data"] as? [String]
      else { throw error }
      let quote = (item["qt"] as? [String: Any])?[id] as? [Any]
      let previous = quote.flatMap { $0.count > 4 ? price($0[4]) : nil }
      let index = Symbol.isIndex(id)
      var points = [Int: Bar]()
      for row in rows {
        let fields = row.split(separator: " ").map(String.init)
        guard fields.count >= 2, let slot = Bar.slot(fields[0]), let close = price(fields[1]) else {
          continue
        }
        var average: Double?
        if !index, fields.count >= 4, let lots = price(fields[2]), let amount = price(fields[3]) {
          average = amount / (lots * 100)
        }
        let label = fields[0].prefix(2) + ":" + fields[0].suffix(2)
        let lots = fields.count > 2 ? Bar.quantity(fields[2]) : nil
        let total = fields.count > 3 ? Bar.quantity(fields[3]) : nil
        let shares = lots.map { $0 * 100 }
        let prior = points[slot - 1]
        points[slot] = Bar(
          label: String(label), open: close, close: close, high: close, low: close, minute: slot,
          average: average, volume: Bar.delta(shares, slot == 0 ? 0 : prior?.totalVolume),
          amount: Bar.delta(total, slot == 0 ? 0 : prior?.totalAmount), totalVolume: shares,
          totalAmount: total)
      }
      guard !points.isEmpty else { throw error }
      return History(
        period: period, bars: points.sorted { $0.key < $1.key }.map(\.value), date: date,
        previous: previous)
    }
    guard let rows = item[period.rawValue] as? [[Any]] else { throw error }
    let bars = rows.compactMap { row -> Bar? in
      guard row.count >= 5, let date = row[0] as? String, date.count == 10,
        let o = price(row[1]), let c = price(row[2]), let h = price(row[3]), let l = price(row[4]),
        h >= max(o, c), l <= min(o, c)
      else { return nil }
      return Bar(
        label: date, open: o, close: c, high: h, low: l,
        volume: row.count > 5 ? Bar.quantity(String(describing: row[5])).map { $0 * 100 } : nil)
    }
    guard !bars.isEmpty else { throw error }
    return Self.candles(bars, period: period)
  }

  func updating(with quote: Quote?) -> History {
    guard let quote else { return self }
    if period != .minute { return updateCandle(quote) }
    guard Self.tradingDay.string(from: quote.date) == date,
      let last = bars.last, let minute = last.minute
    else { return self }
    let time = quote.minuteTime
    // Tencent labels the in-progress interval by its ending minute.
    guard let current = Bar.slot(time), current + 1 >= minute else { return self }
    // Keep incoming samples aligned to the feed's interval end.
    let clock = Market.clock.string(from: quote.date)
    let inProgress =
      bars.first?.minute == 0 && bars.count > 1 && last.totalVolume != nil && current < 240
      && !clock.hasSuffix(":00")
      && !(clock >= "11:30:00" && clock < "13:00:00")
    let slot = max(inProgress ? current + 1 : current, minute)
    var updated = bars
    // Some minute feeds start after the opening auction.
    if slot > 0, updated.first?.minute == 0, let open = quote.open, open > 0,
      updated[0].close != open
    {
      updated[0] = Bar(
        label: "09:30", open: open, close: open, high: open, low: open, minute: 0,
        average: updated[0].average, volume: updated[0].volume, amount: updated[0].amount,
        totalVolume: updated[0].totalVolume, totalAmount: updated[0].totalAmount)
    }
    if slot == minute { updated.removeLast() }
    let value = quote.price
    updated.append(
      Bar(
        label: slot == minute ? last.label : MarketFlow.label(slot),
        open: value, close: value,
        high: value, low: value, minute: slot,
        average: quote.average ?? (slot == minute ? last.average : nil)))
    let prior = updated.dropLast().last
    let adjacent = prior?.minute == slot - 1
    let v = quote.volume ?? (slot == minute ? last.totalVolume : nil)
    let a = quote.amount ?? (slot == minute ? last.totalAmount : nil)
    let i = updated.count - 1
    updated[i].totalVolume = v
    updated[i].totalAmount = a
    updated[i].volume =
      Bar.delta(v, slot == 0 ? 0 : adjacent ? prior?.totalVolume : nil)
      ?? (slot == minute ? last.volume : nil)
    updated[i].amount =
      Bar.delta(a, slot == 0 ? 0 : adjacent ? prior?.totalAmount : nil)
      ?? (slot == minute ? last.amount : nil)
    return History(period: period, bars: updated, date: date, previous: quote.previous ?? previous)
  }
}

extension Tencent {
  func history(_ id: String, period: Period) async throws -> History {
    let path =
      period == .minute
      ? "minute/query?code=\(id)" : "fqkline/get?param=\(id),\(period.rawValue),,,61,"
    guard let url = URL(string: "https://web.ifzq.gtimg.cn/appstock/app/" + path) else {
      throw URLError(.badURL)
    }
    return try History.parse(try await get(url), id: id, period: period)
  }
}

extension Quote {
  var minuteTime: String {
    let time = String(Market.stamp.string(from: date).dropFirst(8).prefix(4))
    if time > "1500" { return "1500" }
    if time > "1130" && time < "1300" { return "1130" }
    return time
  }
  var slot: Int? { Bar.slot(minuteTime) }
  var minuteLabel: String { String(minuteTime.prefix(2)) + ":" + String(minuteTime.suffix(2)) }
}

extension History {
  // Merge today's OHLC into the matching unadjusted daily, weekly or monthly candle.
  func updateCandle(_ quote: Quote) -> History {
    let format = Self.candleDay
    guard let last = bars.last, let end = format.date(from: last.label),
      let open = quote.open, let high = quote.high, let low = quote.low, low > 0,
      quote.date >= end
    else { return self }
    let unit: Calendar.Component = period == .day ? .day : period == .week ? .weekOfYear : .month
    var calendar = Market.calendar
    calendar.firstWeekday = 2
    let same = calendar.isDate(end, equalTo: quote.date, toGranularity: unit)
    let label = format.string(from: quote.date)
    let aggregate = same && period != .day
    let bar = Bar(
      label: label, open: aggregate ? last.open : open, close: quote.price,
      high: max(quote.price, high, aggregate ? last.high : high),
      low: min(quote.price, low, aggregate ? last.low : low),
      volume: aggregate ? last.volume : quote.volume ?? (same ? last.volume : nil),
      amount: aggregate ? last.amount : quote.amount ?? (same ? last.amount : nil))
    var result = bars
    if same { result.removeLast() }
    result.append(bar)
    return Self.candles(result, period: period, base: candleBase)
  }
  static let candleDay = Market.formatter("yyyy-MM-dd")
}

extension Bar {
  static func quantity(_ text: String) -> Double? {
    guard let value = Double(text), value.isFinite, value >= 0 else { return nil }
    return value
  }
}
