import Foundation

// Cumulative CNY, indexed by trading day and minute, with lunch folded at slot 120.
struct MarketFlow: Codable {
  typealias Curve = [Int: Double]
  typealias Days = [String: Curve]
  static let ids = ["sh000001", "sz399106"]
  static let symbol = Symbol(id: "market.flow", name: "沪深成交额")
  var sh: Days = [:]
  var sz: Days = [:]
  var fetched: Date?
  var closeDay = ""
  var attempts = 0
  var day: String? { Set(sh.keys).intersection(sz.keys).max() }
  var prior: String? { day.flatMap(Self.previous) }
  static func previous(_ day: String) -> String? {
    guard var date = History.tradingDay.date(from: day) else { return nil }
    repeat {
      date = Market.calendar.date(byAdding: .day, value: -1, to: date)!
    } while Market.session(date) == .off
    return History.tradingDay.string(from: date)
  }
  func total(_ day: String?, _ slot: Int) -> Double? {
    guard let day, let a = sh[day]?[slot], let b = sz[day]?[slot] else { return nil }
    return a + b
  }
  func complete(on day: String) -> Bool {
    guard let prior = Self.previous(day) else { return false }
    return [day, prior].allSatisfy { date in
      (1...240).allSatisfy { $0 == 239 || total(date, $0) != nil }
    }
  }
  var latest: Int? {
    guard let day, let a = sh[day], let b = sz[day] else { return nil }
    return a.keys.filter { b[$0] != nil }.max()
  }
  // Compare completed intervals only, so a new minute does not look like a sudden contraction.
  func comparisonSlot(at now: Date) -> Int? {
    guard day == History.tradingDay.string(from: now) else { return latest }
    let time = String(Market.stamp.string(from: now).dropFirst(8).prefix(4))
    guard time >= "0930" else { return nil }
    let end = time >= "1500" ? 240 : Bar.slot(time) ?? 120
    guard let day, let a = sh[day], let b = sz[day] else { return nil }
    return a.keys.filter { $0 <= end && b[$0] != nil }.max()
  }

  static func label(_ slot: Int) -> String {
    let time = slot + (slot > 120 ? 660 : 570)
    return String(format: "%02d:%02d", time / 60, time % 60)
  }
  mutating func merge(_ left: Days, _ right: Days) {
    for (date, curve) in left { sh[date, default: [:]].merge(curve) { _, new in new } }
    for (date, curve) in right { sz[date, default: [:]].merge(curve) { _, new in new } }
    for key in Set(sh.keys).union(sz.keys).sorted().dropLast(20) {
      sh[key] = nil
      sz[key] = nil
    }
  }
  mutating func sample(_ quotes: [String: Quote]) {
    guard let a = quotes[Self.ids[0]], let b = quotes[Self.ids[1]], let x = a.amount,
      let y = b.amount,
      x > 0, y > 0, Market.calendar.isDate(a.date, inSameDayAs: b.date),
      abs(a.date.timeIntervalSince(b.date)) <= 30,
      let slot = a.slot, slot == b.slot
    else { return }
    let date = History.tradingDay.string(from: a.date)
    guard date >= (day ?? "") else { return }
    // The current interval is labelled by its end, just like the minute feed.
    let time = Market.clock.string(from: min(a.date, b.date))
    let i =
      slot == 240 || (time >= "11:30:00" && time < "13:00:00") || time.hasSuffix(":00")
      ? slot : slot + 1
    guard x >= (sh[date]?[i] ?? 0), y >= (sz[date]?[i] ?? 0) else { return }
    merge([date: [i: x]], [date: [i: y]])
  }

  static func parse(_ body: String, id: String) throws -> Days {
    let root = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
    guard let data = root?["data"] as? [String: [String: Any]],
      let days = data[id]?["data"] as? [[String: Any]]
    else { throw URLError(.cannotParseResponse) }
    var result = Days()
    for row in days {
      guard let date = row["date"] as? String, date.count == 8,
        History.tradingDay.date(from: date) != nil,
        let lines = row["data"] as? [String]
      else { continue }
      var curve = Curve()
      for line in lines {
        let f = line.split(separator: " ")
        guard f.count >= 4, let slot = Bar.slot(String(f[0])), let amount = Double(f[3]),
          amount.isFinite, amount > 0
        else { continue }
        curve[slot] = amount
      }
      if !curve.isEmpty { result[date] = curve }
    }
    guard !result.isEmpty else { throw URLError(.cannotParseResponse) }
    return result
  }

  static func fetch(_ id: String, feed: Feed) async throws -> Days {
    if feed == .tencent {
      return try parse(
        try await HTTP.get("https://web.ifzq.gtimg.cn/appstock/app/day/query?code=" + id), id: id)
    }
    let raw = try await HTTP.get(
      "https://quotes.sina.cn/cn/api/json_v2.php/CN_MarketDataService.getKLineData?symbol=\(id)&scale=1&ma=no&datalen=510"
    )
    guard let rows = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]]
    else { throw URLError(.cannotParseResponse) }
    var result = Days()
    for (_, items) in Dictionary(
      grouping: rows, by: { String(($0["day"] as? String ?? "").prefix(10)) })
    {
      guard let bytes = try? JSONSerialization.data(withJSONObject: items),
        let h = try? MinuteK.sina.parse(String(decoding: bytes, as: UTF8.self), id: id),
        h.bars.first?.minute == 0
      else { continue }
      var sum = 0.0
      for (i, bar) in h.bars.enumerated() where i > 0 {
        guard let slot = bar.minute, slot == i || (i == 239 && slot == 240), let amount = bar.amount
        else { break }
        sum += amount
        result[h.date, default: [:]][slot] = sum
      }
    }
    return result
  }
}
