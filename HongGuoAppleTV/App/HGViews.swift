import SwiftUI

struct HGRootView: View {
    @StateObject private var store = HGStore.shared

    private var tabBinding: Binding<HGCategory> {
        Binding(get: { store.category }, set: { store.category = $0 })
    }

    var body: some View {
        TabView(selection: tabBinding) {
            ForEach(HGCategory.allCases) { cat in
                Group {
                    if cat == .about { HGAboutView() } else { HGShelfView(category: cat) }
                }
                .tabItem { Text(cat.title) }
                .tag(cat)
            }
        }
        .environmentObject(store)
        .fullScreenCover(item: $store.session) { s in
            HGPlayerView(session: s).environmentObject(store)
        }
    }
}

// MARK: - card button style (focus grows the card like tvOS native UI)

struct HGCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HGCardBody(configuration: configuration)
    }
}

private struct HGCardBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .shadow(color: .black.opacity(isFocused ? 0.55 : 0.2),
                    radius: isFocused ? 24 : 8, y: isFocused ? 12 : 4)
            .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}

struct HGCover: View {
    let url: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18).fill(Color.gray.opacity(0.22))
            if url.hasPrefix("https://"), let u = URL(string: url) {
                AsyncImage(url: u) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Image(systemName: "film").font(.largeTitle).foregroundColor(.secondary)
                }
            } else {
                Image(systemName: "film").font(.largeTitle).foregroundColor(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

// MARK: - shelf

struct HGShelfView: View {
    @EnvironmentObject var store: HGStore
    let category: HGCategory

    private let columns = Array(repeating: GridItem(.flexible(minimum: 220), spacing: 44), count: 5)

    private var queryBinding: Binding<String> {
        Binding(get: { store.query }, set: { store.query = $0 })
    }

    private var filtered: [HGSeries] {
        let q = store.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.cards }
        return store.cards.filter { $0.title.contains(q) || $0.intro.contains(q) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack(spacing: 28) {
                    Text(category.title).font(.largeTitle).bold()
                    TextField("筛选本页剧名", text: queryBinding)
                        .frame(width: 480)
                    Button("重新加载") { Task { await store.load(category) } }
                    if store.loading { ProgressView().scaleEffect(0.8) }
                    if store.playLoading { ProgressView().scaleEffect(0.8) }
                }

                if let notice = store.notice {
                    Text(notice).font(.headline).foregroundStyle(.orange)
                }

                LazyVGrid(columns: columns, spacing: 56) {
                    ForEach(filtered) { s in
                        Button {
                            Task { await store.open(s) }
                        } label: {
                            HGSeriesCard(series: s)
                        }
                        .buttonStyle(HGCardButtonStyle())
                    }
                }

                if !store.loading && filtered.isEmpty && store.notice == nil {
                    Text("暂无内容，点「重新加载」试试").foregroundStyle(.secondary)
                }
            }
            .padding(EdgeInsets(top: 60, leading: 80, bottom: 100, trailing: 80))
        }
        .task { await store.load(category) }
        .fullScreenCover(isPresented: Binding(
            get: { store.selectedSeries != nil },
            set: { if !$0 { store.selectedSeries = nil } }
        )) {
            if let s = store.selectedSeries {
                HGDetailView(series: s).environmentObject(store)
            }
        }
    }
}

struct HGSeriesCard: View {
    let series: HGSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HGCover(url: series.cover)
                .frame(height: 320)
            Text(series.title)
                .font(.headline)
                .lineLimit(1)
            Text(series.badge.isEmpty ? "短剧" : series.badge)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - detail

struct HGDetailView: View {
    @EnvironmentObject var store: HGStore
    let series: HGSeries

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 22), count: 8)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                HStack(alignment: .top, spacing: 56) {
                    HGCover(url: series.cover)
                        .frame(width: 320, height: 450)

                    VStack(alignment: .leading, spacing: 20) {
                        Text(series.title).font(.title).bold()
                        Text(series.badge.isEmpty ? (series.episodeCount.map { "全 \($0) 集" } ?? "") : series.badge)
                            .font(.headline).foregroundStyle(.secondary)
                        Text(series.intro.isEmpty ? "暂无简介" : series.intro)
                            .font(.body).lineLimit(6)

                        HStack(spacing: 30) {
                            Button(store.isFavorite(series) ? "取消收藏" : "收藏") {
                                store.toggleFavorite(series)
                            }
                            if let idx = store.lastIndex(series),
                               idx < store.episodes.count {
                                Button("继续观看 · 第 \(store.episodes[idx].index) 集") {
                                    Task { await store.play(episode: store.episodes[idx], series: series) }
                                }
                            }
                        }
                        if let n = store.notice {
                            Text(n).font(.footnote).foregroundStyle(.orange)
                        }
                        if store.loading { ProgressView().scaleEffect(0.8) }
                        if store.playLoading { Text("正在取源…").font(.footnote) }
                    }
                }

                if !store.episodes.isEmpty {
                    VStack(alignment: .leading, spacing: 24) {
                        Text("选集（共 \(store.episodes.count) 集）").font(.title3).bold()
                        LazyVGrid(columns: columns, spacing: 24) {
                            ForEach(store.episodes) { ep in
                                Button("\(ep.index)") {
                                    Task { await store.play(episode: ep, series: series) }
                                }
                            }
                        }
                    }
                } else if !store.loading {
                    Text("没有拿到剧集列表，可返回重试").foregroundStyle(.secondary)
                }
            }
            .padding(EdgeInsets(top: 70, leading: 90, bottom: 120, trailing: 90))
        }
    }
}

// MARK: - about

struct HGAboutView: View {
    @EnvironmentObject var store: HGStore

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }

    private var upstream: [String: Any] {
        guard let url = Bundle.main.url(forResource: "upstream", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text("红果短剧 · Apple TV 客户端").font(.largeTitle).bold()
                Group {
                    Text("App 版本：\(appVersion)")
                    Text("上游版本：\(upstream.hgString("versionName") ?? "未知")")
                    Text("播放算法：\(HGJSBridge.shared.algorithmVersion)")
                    Text("签名库：\(HGJSBridge.shared.isReady ? "已加载" : "未加载")")
                }
                .font(.headline)

                Divider().padding(.vertical, 10)

                Text("说明")
                    .font(.title3).bold()
                VStack(alignment: .leading, spacing: 14) {
                    Text("· 本 App 是第三方非官方客户端，复用上游开源项目公开的后端与算法资产，不提供、不托管、不分发任何影视内容。")
                    Text("· 依赖上游后端服务可用性；接口、签名或算法变更时，请更新到本仓库自动同步后的新版本。")
                    Text("· 通过 Xcode 免费 Apple ID 签名侧载安装，签名有效期 7 天，建议配合 ATVLoadly 自动续签。")
                    Text("· 收藏与观看进度仅保存在本机，不上传任何账号信息。")
                }
                .font(.body)
                .foregroundStyle(.secondary)

                Button("检查上游连接") {
                    Task {
                        do {
                            _ = try await HGClient.shared.applicationSettings()
                            store.notice = "后端连接正常"
                        } catch {
                            store.notice = "后端连接失败：\(error.localizedDescription)"
                        }
                    }
                }
                if let n = store.notice { Text(n).font(.footnote).foregroundStyle(.orange) }
            }
            .padding(EdgeInsets(top: 70, leading: 110, bottom: 120, trailing: 110))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
