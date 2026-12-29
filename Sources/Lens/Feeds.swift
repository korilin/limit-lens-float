import Foundation

struct HTTPFailure: Error {
  let code: Int
  var retry: TimeInterval = 0
}

enum HTTP {
  static func get(_ address: String) async throws -> String {
    guard let url = URL(string: address) else { throw URLError(.badURL) }
    let request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData,
      timeoutInterval: address.contains("push2his.") || address.contains("web.ifzq.") ? 6 : 3)
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    guard http.statusCode == 200 else {
      let value = http.value(forHTTPHeaderField: "Retry-After") ?? ""
      let formatter = Market.formatter("EEE, dd MMM yyyy HH:mm:ss zzz")
      throw HTTPFailure(
        code: http.statusCode,
        retry: Double(value) ?? formatter.date(from: value)?.timeIntervalSinceNow ?? 0)
    }
    return try Tencent.decode(data)
  }
}

struct Sina {
  func fetch(_ ids: [String]) async throws -> [String: Quote] {
    let body = try await HTTP.get("https://hq.sinajs.cn/list=" + ids.joined(separator: ","))
    return Self.parse(body)
  }
  static func parse(_ body: String) -> [String: Quote] {
    var output = [String: Quote]()
    for line in body.components(separatedBy: ";") {
      let pair = line.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "=\"")
      guard pair.count == 2, pair[0].hasPrefix("var hq_str_") else { continue }
      let id = String(pair[0].dropFirst("var hq_str_".count))
      let f = pair[1].replacingOccurrences(of: "\"", with: "").components(separatedBy: ",")
      guard f.count >= 32, let previous = positive(f[2]), let price = positive(f[3]),
        let date = Market.stamp.date(from: (f[30] + f[31]).filter(\.isNumber))
      else { continue }
      output[id] = Quote(
        symbol: Symbol(id: id, name: f[0]), price: price, percent: 100 * (price / previous - 1),
        date: date,
        previous: previous, open: positive(f[1]), high: positive(f[4]), low: positive(f[5]),
        amount: positive(f[9]), volume: positive(f[8]))
    }
    return output
  }
}

private func positive(_ value: String) -> Double? {
  guard let n = Double(value), n.isFinite, n > 0 else { return nil }
  return n
}

struct EastMoney: QuoteProvider, HistoryProvider {
  static func secid(_ id: String) -> String {
    (id.hasPrefix("sh") ? "1." : "0.") + id.dropFirst(2)
  }
  private static func symbol(_ code: String, market: Int) -> String? {
    guard code.count == 6, code.allSatisfy(\.isNumber), market == 0 || market == 1 else {
      return nil
    }
    if market == 1 { return "sh" + code }
    return (code.hasPrefix("92") || code.hasPrefix("8") || code.hasPrefix("4") ? "bj" : "sz") + code
  }
  private static func json(_ body: String) throws -> [String: Any] {
    guard let root = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
    else { throw URLError(.cannotParseResponse) }
    return root
  }
  func fetch(_ ids: [String]) async throws -> [String: Quote] {
    let query = ids.map(Self.secid).joined(separator: ",")
    return try Self.parseQuotes(
      try await HTTP.get(
        "https://push2.eastmoney.com/api/qt/ulist.np/get?fltt=2&invt=2&fields=f12,f13,f14,f2,f3,f5,f6,f8,f15,f16,f17,f18,f124&secids="
          + query))
  }
  static func parseQuotes(_ body: String) throws -> [String: Quote] {
    guard let data = try json(body)["data"] as? [String: Any],
      let rows = data["diff"] as? [[String: Any]]
    else { throw URLError(.cannotParseResponse) }
    var result = [String: Quote]()
    for row in rows {
      func n(_ key: String) -> Double? { (row[key] as? NSNumber)?.doubleValue }
      guard let code = row["f12"] as? String, let market = row["f13"] as? Int,
        let id = symbol(code, market: market), let name = row["f14"] as? String,
        let price = n("f2"), price > 0, let percent = n("f3"), let time = n("f124"), time > 0
      else { continue }
      result[id] = Quote(
        symbol: Symbol(id: id, name: name), price: price, percent: percent,
        date: Date(timeIntervalSince1970: time),
        previous: n("f18"), open: n("f17"), high: n("f15"), low: n("f16"), amount: n("f6"),
        turnover: n("f8"), volume: n("f5").map { $0 * 100 })
    }
    return result
  }
  func search(_ query: String) async throws -> [Symbol] {
    var url = URLComponents(string: "https://searchapi.eastmoney.com/api/suggest/get")!
    url.queryItems = [
      .init(name: "input", value: query), .init(name: "type", value: "14"),
      .init(name: "count", value: "20"),
    ]
    guard let address = url.string,
      let table = try Self.json(try await HTTP.get(address))["QuotationCodeTable"]
        as? [String: Any], let rows = table["Data"] as? [[String: Any]]
    else { return [] }
    var seen = Set<String>()
    return rows.compactMap { row in
      guard let code = row["Code"] as? String, let name = row["Name"] as? String,
        let market = row["MktNum"] as? String, let m = Int(market),
        let id = Self.symbol(code, market: m), seen.insert(id).inserted
      else { return nil }
      return Symbol(id: id, name: name)
    }
  }
  func history(_ id: String, period: Period) async throws -> History {
    let base = "https://push2his.eastmoney.com/api/qt/stock/"
    let code = Self.secid(id)
    let fields = "&fields2=f51,f52,f53,f54,f55,f56,f57,f58"
    let klt = period == .day ? 101 : period == .week ? 102 : 103
    let path =
      period == .minute
      ? "trends2/get?secid=\(code)&fields1=f1,f2,f3,f4,f5,f6,f7,f8,f9,f10,f11\(fields)&ndays=1&iscr=0"
      : "kline/get?secid=\(code)&fields1=f1,f2,f3,f4,f5,f6\(fields)&klt=\(klt)&fqt=0&end=20500101&lmt=61"
    return try Self.parseHistory(try await HTTP.get(base + path), id: id, period: period)
  }
  static func parseHistory(_ body: String, id: String, period: Period) throws -> History {
    let error = URLError(.cannotParseResponse)
    guard let data = try json(body)["data"] as? [String: Any],
      let code = data["code"] as? String, let market = data["market"] as? Int,
      symbol(code, market: market) == id,
      let rows = data[period == .minute ? "trends" : "klines"] as? [String]
    else { throw error }
    var bars = [Bar]()
    var day = ""
    for row in rows {
      let f = row.components(separatedBy: ",")
      guard f.count >= 5, let close = positive(f[2]) else { continue }
      let volume = f.count > 5 ? Bar.quantity(f[5]).map { $0 * 100 } : nil
      let amount = f.count > 6 ? Bar.quantity(f[6]) : nil
      if period == .minute {
        let date = String(f[0].prefix(10)).filter(\.isNumber)
        let label = String(f[0].suffix(5))
        guard date.count == 8, let minute = Bar.slot(label.filter(\.isNumber)),
          day.isEmpty || day == date
        else { continue }
        day = date
        if bars.last?.minute == minute { bars.removeLast() }
        let average = !Symbol.isIndex(id) && f.count >= 8 ? positive(f[7]) : nil
        bars.append(
          Bar(
            label: label, open: close, close: close, high: close, low: close, minute: minute,
            average: average, volume: volume, amount: amount))
      } else if f[0].count == 10, let open = positive(f[1]), let high = positive(f[3]),
        let low = positive(f[4]), high >= max(open, close), low <= min(open, close)
      {
        day = f[0]
        bars.append(
          Bar(
            label: day, open: open, close: close, high: high, low: low, volume: volume,
            amount: amount))
      }
    }
    guard !bars.isEmpty else { throw error }
    if period != .minute { return History.candles(bars, period: period) }
    return History(
      period: period, bars: bars, date: day,
      previous: period == .minute ? data["preClose"] as? Double : nil)
  }
}
