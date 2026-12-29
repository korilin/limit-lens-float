import Foundation

enum MinuteK: HistoryProvider {
  case sina, wallstreet

  static func code(_ id: String) throws -> String {
    let suffix: String
    switch id.prefix(2) {
    case "sh": suffix = ".SS"
    case "sz": suffix = ".SZ"
    default: throw URLError(.unsupportedURL)
    }
    return String(id.dropFirst(2)) + suffix
  }

  func history(_ id: String, period: Period) async throws -> History {
    guard period == .minute else { throw URLError(.unsupportedURL) }
    let url: String
    switch self {
    case .sina:
      url =
        "https://quotes.sina.cn/cn/api/json_v2.php/CN_MarketDataService.getKLineData?symbol=\(id)&scale=1&ma=no&datalen=241"
    case .wallstreet:
      url =
        "https://api-ddc-wscn.awtmt.com/market/kline?prod_code=\(try Self.code(id))&tick_count=241&period_type=60&fields=tick_at,open_px,close_px,high_px,low_px"
    }
    return try parse(try await HTTP.get(url), id: id)
  }

  private struct Row {
    let stamp: String
    let open, close: Double
    var volume: Double?
    var amount: Double?
  }

  func parse(_ body: String, id: String) throws -> History {
    let root = try JSONSerialization.jsonObject(with: Data(body.utf8))
    let error = URLError(.cannotParseResponse)
    let rows: [Row]
    switch self {
    case .sina:
      guard let list = root as? [[String: Any]] else { throw error }
      rows = list.compactMap { item in
        func number(_ key: String) -> Double? {
          guard let raw = item[key], let n = Double(String(describing: raw)), n.isFinite, n >= 0
          else { return nil }
          return n
        }
        guard let day = item["day"] as? String, day.count == 19,
          let open = number("open"), let close = number("close")
        else { return nil }
        return Row(
          stamp: day.filter(\.isNumber), open: open, close: close,
          volume: number("volume"), amount: number("amount"))
      }
    case .wallstreet:
      let code = try Self.code(id)
      guard let data = (root as? [String: Any])?["data"] as? [String: Any],
        let fields = data["fields"] as? [String], let t = fields.firstIndex(of: "tick_at"),
        let o = fields.firstIndex(of: "open_px"), let c = fields.firstIndex(of: "close_px"),
        let candles = data["candle"] as? [String: [String: Any]],
        let lines = candles[code]?["lines"] as? [[Double]]
      else { throw error }
      rows = lines.compactMap { line in
        guard line.count == fields.count else { return nil }
        return Row(
          stamp: Market.stamp.string(from: Date(timeIntervalSince1970: line[t])),
          open: line[o], close: line[c])
      }
    }
    var sessions = [String: [Int: Row]]()
    for row in rows where row.stamp.count == 14 && row.stamp.hasSuffix("00") && row.close > 0 {
      let time = String(row.stamp.dropFirst(8).prefix(4))
      guard let slot = Bar.slot(time), slot > 0, time != "1300" else { continue }
      sessions[String(row.stamp.prefix(8)), default: [:]][slot] = row
    }
    guard let day = sessions.keys.max(), let points = sessions[day],
      points.count == 1 && points[1] != nil
        || points.keys.contains(where: { points[$0 + 1] != nil })
    else { throw error }
    let previous = sessions.keys.filter { $0 < day }.max().flatMap { sessions[$0]?[240]?.close }
    var bars = [Bar]()
    func append(_ label: String, _ slot: Int, _ price: Double, _ average: Double? = nil) {
      bars.append(
        Bar(
          label: label, open: price, close: price, high: price, low: price,
          minute: slot, average: average, volume: points[slot]?.volume, amount: points[slot]?.amount
        ))
    }
    if let first = points[1], first.open > 0 { append("09:30", 0, first.open) }
    var volume = 0.0
    var amount = 0.0
    var canAverage = !Symbol.isIndex(id) && points[1] != nil
    for slot in points.keys.sorted() {
      let row = points[slot]!
      if let v = row.volume, let a = row.amount {
        volume += v
        amount += a
      } else {
        canAverage = false
      }
      let time = row.stamp.dropFirst(8).prefix(4)
      append(
        String(time.prefix(2)) + ":" + time.suffix(2), slot, row.close,
        canAverage && volume > 0 && amount > 0 ? amount / volume : nil)
      if canAverage && bars.count == slot + 1 {
        bars[bars.count - 1].totalVolume = volume
        bars[bars.count - 1].totalAmount = amount
      }
    }
    return History(period: .minute, bars: bars, date: day, previous: previous)
  }
}

extension History {
  func fillingGaps(from other: History) -> History {
    guard period == .minute, other.period == .minute, date == other.date else { return self }
    var points = [Int: Bar]()
    for bar in other.bars + bars {
      if let slot = bar.minute {
        var enriched = bar
        enriched.volume = bar.volume ?? points[slot]?.volume
        enriched.amount = bar.amount ?? points[slot]?.amount
        points[slot] = enriched
      }
    }
    return History(
      period: .minute, bars: points.sorted { $0.key < $1.key }.map(\.value),
      date: date, previous: previous ?? other.previous)
  }
}
