import ServiceManagement
import SwiftUI

struct SettingsView: View {
  @ObservedObject var store: Store
  @State private var query = ""
  @State private var results = [Symbol]()
  @State private var message = ""
  @State private var login = SMAppService.mainApp.status
  @State private var error = ""
  var body: some View {
    TabView {
      watchlist.tabItem { Label("自选", systemImage: "star") }
      FeedStatus(store: store).tabItem { Label("数据源", systemImage: "network") }
      appearance.tabItem { Label("外观与行为", systemImage: "slider.horizontal.3") }
    }.padding(16).frame(width: 500, height: 582)
  }
  @State private var selected: Symbol?
  @FocusState private var focused: Bool
  @State private var retry = 0
  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  var watchlist: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索名称、拼音或证券代码", text: $query)
          .textFieldStyle(.plain).focused($focused)
          .onSubmit { if let first = results.first { selected = first } }
        if !query.isEmpty {
          Button {
            query = ""
            focused = true
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
          }.buttonStyle(.plain).accessibilityLabel("清空搜索")
        }
      }.padding(.horizontal, 12).frame(height: 38)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10).strokeBorder(
            focused ? Color.accentColor : .secondary.opacity(0.22), lineWidth: focused ? 1.5 : 1)
        )
        .contentShape(Rectangle()).onTapGesture { focused = true }
      HStack {
        Text(term.isEmpty ? "我的自选" : "搜索结果").font(.headline)
        Text(String(term.isEmpty ? store.prefs.symbols.count : results.count))
          .font(.caption.monospacedDigit()).padding(.horizontal, 7).padding(.vertical, 2)
          .background(.secondary.opacity(0.12), in: Capsule())
        Spacer()
        Text(term.isEmpty ? "拖动排序 · 指数在浮窗置顶" : "点击查看行情").font(.caption).foregroundStyle(.secondary)
      }
      Group {
        if !term.isEmpty && !message.isEmpty {
          VStack(spacing: 12) {
            if message == "搜索中…" {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "magnifyingglass").font(.title).foregroundStyle(.tertiary)
            }
            Text(message).foregroundStyle(.secondary)
            if message.hasPrefix("搜索失败") { Button("重试") { retry += 1 } }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if term.isEmpty && store.prefs.symbols.isEmpty {
          ContentUnavailableView("还没有自选", systemImage: "star", description: Text("在上方搜索股票、指数或 ETF"))
        } else {
          List {
            if term.isEmpty {
              ForEach(store.prefs.symbols) { item in
                HStack {
                  Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                  security(item)
                  Button {
                    store.prefs.symbols.removeAll { $0.id == item.id }
                  } label: {
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                  }.buttonStyle(.borderless).help("移除" + item.name)
                }.padding(.vertical, 4)
              }.onMove { store.prefs.symbols.move(fromOffsets: $0, toOffset: $1) }
            } else {
              ForEach(results) { item in
                HStack(spacing: 14) {
                  security(item)
                  add(item)
                }.padding(.vertical, 5)
              }
            }
          }.listStyle(.inset).scrollContentBackground(.hidden)
        }
      }.background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
      Text("多源行情 · 盘中每 3 秒批量查询，报价可能延迟。").font(.caption).foregroundStyle(.secondary)
    }.padding(16)
      .onExitCommand { if !query.isEmpty { query = "" } }
      .sheet(item: $selected) { item in
        VStack(spacing: 12) {
          HStack {
            Button("返回") { selected = nil }.keyboardShortcut(.cancelAction)
            Spacer()
            add(item)
          }
          SearchDetail(store: store, symbol: item)
        }.padding(16)
      }
      .task(id: "\(retry)-\(term)") {
        results = []
        let q = term
        guard !q.isEmpty else {
          message = ""
          return
        }
        message = "搜索中…"
        do {
          try await Task.sleep(for: .milliseconds(300))
          let found = try await store.provider.search(q)
          try Task.checkCancellation()
          results = found
          message = found.isEmpty ? "未找到结果，请尝试完整证券代码" : ""
        } catch { if !Task.isCancelled { message = "搜索失败，请检查网络并重试" } }
      }
  }

  private func security(_ item: Symbol) -> some View {
    let index = Symbol.isIndex(item.id)
    let color: Color = index ? .indigo : item.isETF ? .teal : .blue
    return Button {
      selected = item
    } label: {
      HStack(spacing: 10) {
        Text(index ? "指数" : item.isETF ? "ETF" : "股票")
          .font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
          .frame(width: 36, height: 23).background(
            color.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
        VStack(alignment: .leading, spacing: 2) {
          Text(item.name).fontWeight(.medium).lineLimit(1)
          Text(item.id.uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityHint("查看行情详情")
  }

  private func add(_ item: Symbol) -> some View {
    let added = store.prefs.symbols.contains { $0.id == item.id }
    return Button {
      if !added { store.prefs.symbols.append(item) }
    } label: {
      Label(added ? "已自选" : "加自选", systemImage: added ? "checkmark" : "plus")
        .font(.callout.weight(.medium)).frame(width: 78, height: 27)
        .foregroundStyle(added ? Color.secondary : .accentColor)
        .background((added ? Color.secondary : .accentColor).opacity(0.11), in: Capsule())
    }.buttonStyle(.plain).disabled(added)
  }
  var appearance: some View {
    Form {
      Section("显示") {
        Toggle("极简模式", isOn: $store.prefs.compact)
        Toggle("深色背景", isOn: $store.prefs.dark)
        Slider(value: $store.prefs.opacity, in: 0...1) { Text("背景不透明度") }
        Slider(value: $store.prefs.size, in: 11...19, step: 1) {
          Text("字号 \(Int(store.prefs.size))")
        }
        Picker("涨跌配色", selection: $store.prefs.palette) {
          Text("红涨绿跌").tag(0)
          Text("绿涨红跌").tag(1)
          Text("单色").tag(2)
        }
      }
      Section("窗口") {
        Toggle("靠近屏幕边缘时吸附", isOn: $store.prefs.snap)
        Toggle("跨桌面和全屏显示", isOn: $store.prefs.allSpaces)
        Toggle("鼠标穿透（可从菜单栏关闭）", isOn: $store.prefs.passthrough)
      }
      Section("启动") {
        Toggle(
          "登录时启动",
          isOn: Binding(
            get: { login == .enabled || login == .requiresApproval },
            set: { enabled in
              do {
                if enabled {
                  try SMAppService.mainApp.register()
                } else {
                  try SMAppService.mainApp.unregister()
                }
                error = ""
              } catch { self.error = error.localizedDescription }
              login = SMAppService.mainApp.status
            }))
        if login == .requiresApproval {
          Button("在系统设置中允许登录项") { SMAppService.openSystemSettingsLoginItems() }
        }
        if !error.isEmpty { Text(error).foregroundStyle(.orange) }
      }
    }.formStyle(.grouped).onAppear { login = SMAppService.mainApp.status }
  }
}

struct FeedStatus: View {
  @ObservedObject var store: Store
  @State private var health: [Route: Health] = [:]
  @State private var clock = Date()
  private func description(_ state: Health) -> String {
    if state.until > clock {
      return "\(state.issue ?? "暂停") · 暂停 \(Int(ceil(state.until.timeIntervalSince(clock)))) 秒"
    }
    if state.until != .distantPast { return "待重试" }
    if let issue = state.issue { return "\(issue) · 连续 \(state.failures) 次" }
    if let ms = state.latency, let date = state.lastSuccess {
      return (state.quality ?? "成功") + "  \(ms) ms   " + Market.clock.string(from: date)
    }
    return "尚未请求"
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 9) {
        ForEach(Channel.allCases, id: \.self) { channel in
          Text(channel.rawValue).font(.headline)
          ForEach(channel.order, id: \.self) { feed in
            let state = health[Route(feed: feed, channel: channel)] ?? Health()
            HStack {
              Circle().fill(
                state.issue != nil || state.quality != nil
                  ? Color.orange : state.lastSuccess != nil ? .green : .gray
              ).frame(width: 7, height: 7)
              Text(feed.rawValue)
              Spacer()
              Text(description(state)).foregroundStyle(.secondary).monospacedDigit()
            }
          }
          Divider()
        }
        Text("最近报价   " + (store.quotes.values.map(\.date).max().map(Market.detail.string) ?? "—"))
        Text("最近分时校准   " + (store.charts.lastCalibration.map(Market.detail.string) ?? "—"))
        Text(store.disk == nil ? "磁盘缓存不可用，仅使用内存" : "SQLite 本地缓存已开启")
        Text("按优先级排列。状态来自最近一次实际请求，时间为上海时间。").font(.caption).foregroundStyle(.secondary)
      }.padding()
    }.task {
      guard let router = store.provider as? Router else { return }
      while !Task.isCancelled {
        health = await router.health
        clock = Date()
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }
}

// Keep preview quotes outside the watchlist and its polling/closing budgets.
private struct SearchDetail: View {
  @ObservedObject var store: Store
  let symbol: Symbol
  @State private var snapshot: Quote?
  @State private var failed = false
  @State private var retry = 0
  private var watched: Bool { store.prefs.symbols.contains { $0.id == symbol.id } }
  var body: some View {
    VStack(spacing: 8) {
      DetailView(store: store, symbol: symbol, preview: snapshot)
      if failed && !watched {
        HStack {
          Text("最新报价暂不可用").foregroundStyle(.secondary)
          Button("重试") { retry += 1 }
        }
      }
    }.task(id: "\(watched)-\(retry)") {
      guard !watched else { return }
      if snapshot == nil { snapshot = store.disk?.read("quote." + symbol.id) }
      failed = false
      repeat {
        let fresh = try? await store.provider.fetch([symbol.id])[symbol.id]
        guard !Task.isCancelled else { return }
        failed = fresh == nil
        if let fresh, fresh.date >= (snapshot?.date ?? .distantPast) {
          snapshot = fresh
          store.disk?.save("quote." + symbol.id, fresh)
        }
        guard Market.session(Date()).active else { return }
        try? await Task.sleep(for: .seconds(failed ? 30 : 3))
      } while !Task.isCancelled && Market.session(Date()).active
    }
  }
}
