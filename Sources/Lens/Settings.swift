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
    }.padding(16).frame(width: 460, height: 510)
  }
  var watchlist: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("搜索名称、拼音或代码，如 SH000001", text: $query)
        .textFieldStyle(.roundedBorder)
      if !query.isEmpty {
        if !message.isEmpty {
          Text(message).foregroundStyle(.secondary)
        } else {
          List(results) { item in
            HStack {
              label(item)
              Spacer()
              let added = store.prefs.symbols.contains { $0.id == item.id }
              Button(added ? "已添加" : "添加") {
                store.prefs.symbols.append(item)
                query = ""
              }.disabled(added)
            }
          }.frame(maxHeight: 142)
        }
        Button("清空搜索") { query = "" }
      }
      HStack {
        Text("我的自选  \(store.prefs.symbols.count)").fontWeight(.semibold)
        Spacer()
        Text("拖动调整顺序").foregroundStyle(.secondary)
      }
      List {
        ForEach(store.prefs.symbols) { item in
          HStack {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
            label(item)
            Spacer()
            Button {
              store.prefs.symbols.removeAll { $0.id == item.id }
            } label: {
              Image(systemName: "minus.circle")
            }.buttonStyle(.borderless).help("移除" + item.name)
          }.padding(.vertical, 3)
        }.onMove { store.prefs.symbols.move(fromOffsets: $0, toOffset: $1) }
      }
      Text("多源行情 · 盘中每 3 秒批量查询，报价可能延迟。").font(.caption).foregroundStyle(.secondary)
    }.padding(16)
      .task(id: query) {
        results = []
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
  func label(_ item: Symbol) -> some View {
    HStack {
      Text(item.name).lineLimit(1)
      Text(item.id.uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary)
    }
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
