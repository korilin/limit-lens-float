import Foundation

enum Feed: String, CaseIterable {
  case tencent = "腾讯财经"
  case sina = "新浪财经"
  case east = "东方财富"
  case sinaMinute = "新浪财经 · 1 分钟 K"
  case wallstreetMinute = "华尔街见闻 · 1 分钟 K"
}
enum Channel: String, CaseIterable {
  case flow = "两市量能"
  case quotes = "实时报价"
  case minute = "分时"
  case candles = "K 线"
  case search = "搜索"
  var order: [Feed] {
    switch self {
    case .flow: return [.tencent, .sinaMinute]
    case .quotes: return [.tencent, .sina, .east]
    case .minute: return [.east, .tencent, .sinaMinute, .wallstreetMinute]
    case .candles: return [.east, .tencent]
    case .search: return [.tencent, .east]
    }
  }
}
struct Route: Hashable {
  let feed: Feed
  let channel: Channel
  var key: String { "pause." + feed.rawValue + "." + channel.rawValue }
}
struct Health: Codable {
  var failures = 0
  var until = Date.distantPast
  var latency: Int?
  var issue: String?
  var quality: String?
  var lastSuccess: Date?
}

actor Router: QuoteProvider, HistoryProvider {
  typealias Quotes = ([String]) async throws -> [String: Quote]
  private let sources: [Feed: Quotes]
  private let histories: [Feed: HistoryProvider]
  private let disk: MarketDisk?
  private(set) var health: [Route: Health] = [:]
  private let clock: () -> Date
  init(
    disk: MarketDisk? = nil, clock: @escaping () -> Date = Date.init,
    sources: [Feed: Quotes] = [
      .tencent: Tencent().fetch, .sina: Sina().fetch, .east: EastMoney().fetch,
    ],
    histories: [Feed: HistoryProvider] = [
      .east: EastMoney(), .tencent: Tencent(), .sinaMinute: MinuteK.sina,
      .wallstreetMinute: MinuteK.wallstreet,
    ]
  ) {
    self.sources = sources
    self.histories = histories
    self.disk = disk
    self.clock = clock
    for channel in Channel.allCases {
      for feed in channel.order {
        let route = Route(feed: feed, channel: channel)
        if let state: Health = disk?.read(route.key), state.until > clock() {
          health[route] = state
        }
      }
    }
  }

  private func attempt<T>(_ feed: Feed, _ channel: Channel, _ run: () async throws -> T)
    async throws -> T?
  {
    try Task.checkCancellation()
    let key = Route(feed: feed, channel: channel)
    let start = clock()
    guard (health[key]?.until ?? .distantPast) <= start else { return nil }
    do {
      let output = try await run()
      try Task.checkCancellation()
      let end = clock()
      if (health[key]?.until ?? .distantPast) <= end {
        health[key] = Health(
          latency: max(0, Int(end.timeIntervalSince(start) * 1000)), lastSuccess: end)
      }
      return output
    } catch {
      try Task.checkCancellation()
      if error is CancellationError || (error as? URLError)?.code == .cancelled {
        throw CancellationError()
      }
      var state = health[key] ?? Health()
      if state.until <= clock() { state.until = .distantPast }
      state.failures += 1
      let http = error as? HTTPFailure
      if let http {
        state.issue = "HTTP \(http.code)"
      } else if let e = error as? URLError {
        switch e.code {
        case .timedOut: state.issue = "超时"
        case .cannotParseResponse, .cannotDecodeContentData: state.issue = "数据格式异常"
        case .zeroByteResource: state.issue = "无报价"
        default: state.issue = "网络错误 \(e.errorCode)"
        }
      } else {
        state.issue = "解析失败"
      }
      let retry = http?.retry ?? 0
      if state.failures >= 3 || [403, 429, 501].contains(http?.code ?? 0) || retry > 0 {
        state.until = max(state.until, clock().addingTimeInterval(max(300, retry)))
        state.failures = 0
        disk?.save(key.key, state)
      }
      health[key] = state
      return nil
    }
  }

  func fetch(_ ids: [String]) async throws -> [String: Quote] {
    var output = [String: Quote]()
    for feed in Channel.quotes.order {
      let now = clock()
      let needed = ids.filter { output[$0]?.stale(now) != false }
      guard !needed.isEmpty else { break }
      guard let source = sources[feed] else { continue }
      let result = try await attempt(feed, .quotes) {
        let data = try await source(needed).filter { id, q in
          needed.contains(id) && id == q.symbol.id && q.date.timeIntervalSince(self.clock()) <= 60
        }
        guard !data.isEmpty else { throw URLError(.zeroByteResource) }
        return data
      }
      if let result {
        let count = result.values.filter { $0.stale(clock()) }.count
        let key = Route(feed: feed, channel: .quotes)
        if result.count < needed.count {
          health[key]?.quality = "缺少 \(needed.count-result.count) 项"
        } else if count > 0 {
          health[key]?.quality = "\(count) 项延迟"
        }
        output.merge(result) { $0.date >= $1.date ? $0 : $1 }
      }
    }
    return output
  }

  func history(_ id: String, period: Period) async throws -> History {
    let channel: Channel = period == .minute ? .minute : .candles
    var partial: History?
    for feed in channel.order {
      if feed == .wallstreetMinute && id.hasPrefix("bj") { continue }
      guard let source = histories[feed] else { continue }
      if let value = try await attempt(
        feed, channel,
        {
          let value = try await source.history(id, period: period)
          let now = self.clock()
          let phase = Market.session(now)
          guard value.period == period, !value.bars.isEmpty else {
            throw URLError(.cannotParseResponse)
          }
          let closingAuction =
            phase == .auction && Market.calendar.component(.hour, from: now) == 14
          if period == .minute
            && (phase == .trading || phase == .lunch || phase == .closed || closingAuction),
            value.date != History.tradingDay.string(from: now)
          {
            throw URLError(.cannotParseResponse)
          }
          return value
        })
      {
        guard period == .minute else { return value }
        let merged: History
        if let partial, partial.date >= value.date {
          merged = partial.fillingGaps(from: value)
        } else {
          merged = value
        }
        let now = clock()
        let phase = Market.session(now)
        let time = String(Market.stamp.string(from: now).dropFirst(8).prefix(4))
        let end = phase == .closed ? 240 : phase == .lunch ? 120 : Bar.slot(time) ?? 0
        let last = merged.bars.last?.minute ?? -1
        if last >= end && merged.bars.count == last + 1 { return merged }
        health[Route(feed: feed, channel: channel)]?.quality = "分时不完整"
        partial = merged
      }
    }
    if let partial { return partial }
    throw URLError(.resourceUnavailable)
  }

  func marketHistory(_ id: String, day: String) async -> MarketFlow.Days {
    var result = MarketFlow.Days()
    let previous = MarketFlow.previous(day)
    for feed in Channel.flow.order {
      guard
        let days = try? await attempt(
          feed, .flow,
          {
            let days = try await MarketFlow.fetch(id, feed: feed)
            guard !days.isEmpty else { throw URLError(.cannotParseResponse) }
            return days
          })
      else { continue }
      for (key, curve) in days where key <= day {
        result[key, default: [:]].merge(curve) { old, _ in old }
      }
      if let previous, result[previous]?[240] != nil, let current = result[day],
        Market.session(clock()) != .closed || current[240] != nil
      {
        break
      }
    }
    return result
  }

  func search(_ query: String) async throws -> [Symbol] {
    let key = "search." + query.lowercased()
    let local: [Symbol]? = disk?.read(key)
    if let local, !local.isEmpty { return local }
    let normalized = query.lowercased().replacingOccurrences(of: ".", with: "")
    let prefixed = normalized.range(of: "^(sh|sz|bj)[0-9]{6}$", options: .regularExpression) != nil
    if prefixed {
      let batch = try await fetch([normalized])
      if let match = batch[normalized] {
        disk?.save(key, [match.symbol])
        return [match.symbol]
      }
    }
    let term = prefixed ? String(normalized.suffix(6)) : query
    var answered = false
    for feed in Channel.search.order {
      let source: QuoteProvider = feed == .tencent ? Tencent() : EastMoney()
      if let rows = try await attempt(
        feed, .search, { try await source.search(term).filter { !prefixed || $0.id == normalized } }
      ) {
        answered = true
        if !rows.isEmpty {
          disk?.save(key, rows)
          return rows
        }
      }
    }
    if !answered { throw URLError(.resourceUnavailable) }
    return []
  }
}
