import Foundation

struct Symbol: Identifiable, Codable, Equatable {
  let id: String
  let name: String
  static func isIndex(_ id: String) -> Bool {
    id.hasPrefix("sh000") || id.hasPrefix("sz399") || id.hasPrefix("bj899")
  }
  var isETF: Bool {
    id.hasPrefix("sh5") || id.hasPrefix("sz15") || name.uppercased().contains("ETF")
  }
  func price(_ value: Double) -> String { String(format: isETF ? "%.3f" : "%.2f", value) }
  static let examples = [
    Symbol(id: "sh000001", name: "上证指数"), Symbol(id: "sz399006", name: "创业板指"),
    Symbol(id: "sh510300", name: "沪深300ETF"), Symbol(id: "sz159915", name: "创业板ETF"),
  ]
}

struct Quote: Codable {
  let symbol: Symbol
  let price: Double
  let percent: Double
  let date: Date
  var previous: Double?
  var open: Double?
  var high: Double?
  var low: Double?
  var amount: Double?
  var turnover: Double?
  var volume: Double?
  var average: Double? {
    guard !Symbol.isIndex(symbol.id), let volume, volume > 0, let amount, amount > 0 else {
      return nil
    }
    return amount / volume
  }
  func stale(_ now: Date) -> Bool {
    let age = now.timeIntervalSince(date)
    if age < -60 { return true }
    switch Market.session(now) {
    case .auction, .trading: return age > 30
    case .lunch:
      return date < Market.calendar.startOfDay(for: now).addingTimeInterval(11 * 3600 + 29 * 60)
    case .closed:
      return date < Market.calendar.startOfDay(for: now).addingTimeInterval(14 * 3600 + 59 * 60)
    case .off, .early: return false
    }
  }
}

enum Market: String {
  case auction = "集合竞价"
  case trading = "交易中"
  case lunch = "午间休市"
  case closed = "已收盘"
  case off = "休市"
  case early = "盘前"
  var allowsTrends: Bool { active || self == .lunch }
  var active: Bool { self == .auction || self == .trading }
  static let zone = TimeZone(identifier: "Asia/Shanghai")!
  static let calendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = zone
    return c
  }()
  static func formatter(_ pattern: String) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = pattern
    return f
  }
  static let stamp = formatter("yyyyMMddHHmmss")
  static let clock = formatter("HH:mm:ss")
  static let detail = formatter("MM-dd HH:mm:ss")
  // https://www.sse.com.cn/disclosure/dealinstruc/closed/c/c_20251222_10802510.shtml
  static let closures = [
    101...103, 215...223, 404...406, 501...505, 619...621, 925...927, 1001...1007,
  ]
  static func session(_ now: Date) -> Market {
    let c = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: now)
    let md = c.month! * 100 + c.day!
    if c.weekday == 1 || c.weekday == 7 || (c.year == 2026 && closures.contains { $0.contains(md) })
    {
      return .off
    }
    switch c.hour! * 60 + c.minute! {
    case ..<555: return .early
    case 555..<570, 897..<900: return .auction
    case 570..<690, 780..<897: return .trading
    case 690..<780: return .lunch
    default: return .closed
    }
  }
}

protocol QuoteProvider {
  func fetch(_ ids: [String]) async throws -> [String: Quote]
  func search(_ query: String) async throws -> [Symbol]
}

struct Tencent: QuoteProvider {
  static func decode(_ data: Data) throws -> String {
    let gb = CFStringConvertEncodingToNSStringEncoding(
      CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
    guard
      let value = String(data: data, encoding: .utf8)
        ?? String(data: data, encoding: .init(rawValue: gb))
    else { throw URLError(.cannotDecodeContentData) }
    return value
  }

  func get(_ url: URL) async throws -> String {
    try await HTTP.get(url.absoluteString)
  }

  static func parse(_ text: String) -> [String: Quote] {
    var result = [String: Quote]()
    for part in text.components(separatedBy: ";") {
      let pair = part.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "=\"")
      guard pair.count == 2, pair[0].hasPrefix("v_") else { continue }
      let id = String(pair[0].dropFirst(2))
      let f = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")).components(
        separatedBy: "~")
      guard f.count > 32, id.count == 8, String(id.dropFirst(2)) == f[2],
        let price = Double(f[3]), price.isFinite, price > 0,
        let change = Double(f[32]), change.isFinite,
        f[30].count == 14, let date = Market.stamp.date(from: f[30])
      else { continue }
      func number(_ index: Int, allowZero: Bool = false) -> Double? {
        guard f.indices.contains(index), let n = Double(f[index]), n.isFinite,
          n > 0 || (allowZero && n == 0)
        else { return nil }
        return n
      }
      func positiveAmount(_ trade: String) -> Double? {
        let fields = trade.split(separator: "/")
        guard fields.count == 3, let amount = Double(fields[2]), amount.isFinite, amount > 0 else {
          return nil
        }
        return amount
      }
      result[id] = Quote(
        symbol: Symbol(id: id, name: f[1]), price: price, percent: change, date: date,
        previous: number(4), open: number(5), high: number(33), low: number(34),
        amount: (f.indices.contains(35) ? positiveAmount(f[35]) : nil)
          ?? number(37, allowZero: true).map { $0 * 10000 },
        turnover: number(38, allowZero: true), volume: number(36).map { $0 * 100 })
    }
    return result
  }

  func fetch(_ ids: [String]) async throws -> [String: Quote] {
    guard !ids.isEmpty, let url = URL(string: "https://qt.gtimg.cn/q=" + ids.joined(separator: ","))
    else { return [:] }
    let body = try await get(url)
    return Self.parse(body).filter { ids.contains($0.key) }
  }

  static func hints(_ text: String) -> [Symbol] {
    guard let content = text.split(separator: "\"").dropFirst().first else { return [] }
    var seen = Set<String>()
    return content.split(separator: "^").compactMap { part in
      let f = part.components(separatedBy: "~")
      guard f.count >= 3, ["sh", "sz", "bj"].contains(f[0]), f[1].count == 6,
        f[1].allSatisfy(\.isNumber), seen.insert(f[0] + f[1]).inserted
      else { return nil }
      let name = try? JSONDecoder().decode(String.self, from: Data(("\"" + f[2] + "\"").utf8))
      return Symbol(id: f[0] + f[1], name: name ?? f[2])
    }
  }

  func search(_ query: String) async throws -> [Symbol] {
    let q = query.lowercased().replacingOccurrences(of: ".", with: "")
    var url = URLComponents(string: "https://smartbox.gtimg.cn/s3/")!
    url.queryItems = [
      URLQueryItem(name: "v", value: "2"), URLQueryItem(name: "q", value: q),
      URLQueryItem(name: "t", value: "all"),
    ]
    return Self.hints(try await get(url.url!))
  }
}
