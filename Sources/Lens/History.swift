import Foundation

enum Period: String, CaseIterable {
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

struct Bar {
  let label: String
  let open, close, high, low: Double
  var minute: Int?
  var average: Double?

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

struct History {
  let period: Period
  let bars: [Bar]
  let date: String
  let previous: Double?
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
      let index = id.hasPrefix("sh000") || id.hasPrefix("sz399") || id.hasPrefix("bj899")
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
        points[slot] = Bar(
          label: String(label), open: close, close: close, high: close, low: close, minute: slot,
          average: average)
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
      return Bar(label: date, open: o, close: c, high: h, low: l)
    }
    guard let last = bars.last else { throw error }
    return History(period: period, bars: bars, date: last.label, previous: nil)
  }

  func updating(with quote: Quote?) -> History {
    guard period == .minute, let quote, Self.tradingDay.string(from: quote.date) == date,
      let last = bars.last, let minute = last.minute
    else { return self }
    let time = String(Market.stamp.string(from: quote.date).dropFirst(8).prefix(4))
    // Tencent labels the in-progress interval by its ending minute.
    guard let current = Bar.slot(time), current + 1 >= minute else { return self }
    let slot = max(current, minute)
    var updated = bars
    if slot == minute { updated.removeLast() }
    let value = quote.price
    updated.append(
      Bar(
        label: slot == minute ? last.label : String(time.prefix(2)) + ":" + String(time.suffix(2)),
        open: value, close: value,
        high: value, low: value, minute: slot, average: last.average))
    return History(period: period, bars: updated, date: date, previous: previous ?? quote.previous)
  }
}

extension Tencent {
  func history(_ id: String, period: Period) async throws -> History {
    let path =
      period == .minute
      ? "minute/query?code=\(id)" : "fqkline/get?param=\(id),\(period.rawValue),,,60,"
    guard let url = URL(string: "https://web.ifzq.gtimg.cn/appstock/app/" + path) else {
      throw URLError(.badURL)
    }
    return try History.parse(try await get(url), id: id, period: period)
  }
}
