import Foundation
import AVFoundation

enum HGCategory: String, CaseIterable, Identifiable, Hashable {
    case recommend, rank, favorites, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recommend: return "推荐"
        case .rank: return "榜单"
        case .favorites: return "收藏"
        case .about: return "关于"
        }
    }
}

/// UI state: catalogue, episodes, favourites, watch progress and the player session.
@MainActor
final class HGStore: ObservableObject {
    static let shared = HGStore()

    private let client = HGClient.shared
    private let defaults = UserDefaults.standard

    @Published private(set) var cards: [HGSeries] = []
    @Published private(set) var episodes: [HGEpisode] = []
    @Published private(set) var loading = false
    @Published private(set) var playLoading = false
    @Published var notice: String?
    @Published var selectedSeries: HGSeries?
    @Published var session: HGPlayerSession?
    @Published private(set) var favorites: [HGSeries] = []
    @Published private(set) var progress: [String: Int] = [:]
    @Published var category: HGCategory = .recommend
    @Published var query = ""

    private init() {
        if let data = defaults.data(forKey: "hg.favorites"),
           let saved = try? JSONDecoder().decode([HGSeries].self, from: data) {
            favorites = saved
        }
        progress = defaults.dictionary(forKey: "hg.progress") as? [String: Int] ?? [:]
    }

    // MARK: - catalogue

    func load(_ cat: HGCategory = .recommend) async {
        category = cat
        notice = nil
        switch cat {
        case .favorites:
            cards = favorites
            if cards.isEmpty { notice = "还没有收藏，可在作品详情页按「收藏」加入" }
            return
        case .about:
            return
        case .recommend, .rank:
            break
        }
        loading = true
        defer { loading = false }
        do {
            let data: Any
            if cat == .recommend {
                data = try await officialWithFallback(
                    path: "/reading/bookapi/bookmall/tab/v",
                    params: [
                        "tab_type": 16, "tab_index": 0, "offset": 0,
                        "bottom_tab_type": 7, "client_req_type": 3,
                        "client_template": 7, "user_is_login": 0,
                        "need_personal_recommend": 0,
                    ])
            } else {
                data = try await officialWithFallback(
                    path: "/reading/bookapi/bookmall/cell/change/v",
                    params: [
                        "tab_type": 26, "cell_id": "7470092475068071998",
                        "cell_sub_id": 0, "client_template": 2, "client_req_type": 2,
                        "limit": 0, "offset": 0, "category_id": 0, "genre_type": 0,
                        "inner_algo": 0, "rank_sub_info_id": 0,
                        "selected_items": "all", "sub_selected_items": "",
                        "panel_selected_items": "", "background_selected_items": "",
                        "unlimited_selector_change_type": 2, "session_id": "",
                        "rank_version": "", "filter_ids": "",
                    ])
            }
            var raw: [[String: Any]] = []
            hgCollectVideoData(data, into: &raw)
            var seen = Set<String>()
            var parsed: [HGSeries] = []
            for v in raw {
                if !(v["disable_play"] as? Bool ?? false), let s = hgParseSeries(v), !seen.contains(s.id) {
                    seen.insert(s.id)
                    parsed.append(s)
                }
            }
            cards = parsed
            if parsed.isEmpty { notice = "上游暂时没有返回内容，稍后下拉重试" }
        } catch {
            notice = "加载失败：\(error.localizedDescription)"
        }
    }

    /// The upstream client tries more than one official API origin; mirror that.
    private func officialWithFallback(path: String, params: [String: Any]) async throws -> Any {
        do {
            return try await client.official(origin: HGConfig.readingOrigin, path: path, params: params)
        } catch {
            return try await client.official(origin: HGConfig.officialAPIOrigin, path: path, params: params)
        }
    }

    // MARK: - detail

    func open(_ series: HGSeries) async {
        selectedSeries = series
        episodes = []
        notice = nil
        loading = true
        defer { loading = false }
        let params: [String: Any] = [
            "video_series_id": series.id, "vs_id_type": 1, "source": 7,
            "screen_width_px": 1280, "is_horizontal_screen": true,
        ]
        do {
            let data = try await officialWithFallback(
                path: "/reading/bookapi/video_tab/video_detail/v1/", params: params)
            let list = hgParseEpisodes(data)
            episodes = list.isEmpty ? fallbackEpisodes(series) : list
        } catch {
            episodes = fallbackEpisodes(series)
            notice = "剧集列表获取失败，已尝试用作品自带片源播放"
        }
    }

    private func fallbackEpisodes(_ s: HGSeries) -> [HGEpisode] {
        guard let vid = s.videoId else { return [] }
        return [HGEpisode(id: vid, index: 1, title: "第 1 集", cover: s.cover, duration: 0)]
    }

    // MARK: - playback

    func play(episode: HGEpisode, series: HGSeries? = nil) async {
        guard let s = series ?? selectedSeries else { return }
        playLoading = true
        defer { playLoading = false }
        do {
            let items = try await HGPlayback.shared.load(videoId: episode.id)
            guard let pick = items.first, let raw = pick.urls.first, let url = URL(string: raw) else {
                throw HGError.content("本集没有可播放片源")
            }
            let ua = HGJSBridge.shared.videoUA.isEmpty ? HGJSBridge.shared.appUA : HGJSBridge.shared.videoUA
            var headers: [String: String] = ["Referer": "https://hongguoduanju.com/"]
            if !ua.isEmpty { headers["User-Agent"] = ua }
            // Undocumented but long-standing AVFoundation key, used by the
            // upstream web client's native bridges for signed CDN requests.
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            let idx = episodes.firstIndex { $0.id == episode.id } ?? max(0, episode.index - 1)
            progress[s.id] = idx
            defaults.set(progress, forKey: "hg.progress")
            session = HGPlayerSession(
                player: player, series: s, episodes: episodes,
                index: idx, quality: pick.quality
            )
        } catch {
            notice = "播放失败：\(error.localizedDescription)"
        }
    }

    func playNext() async {
        guard let s = session else { return }
        let next = s.index + 1
        guard next < s.episodes.count else {
            session = nil
            return
        }
        await play(episode: s.episodes[next], series: s.series)
    }

    func closePlayer() {
        session?.player.pause()
        session = nil
    }

    // MARK: - favourites & progress

    func isFavorite(_ s: HGSeries) -> Bool { favorites.contains { $0.id == s.id } }

    func toggleFavorite(_ s: HGSeries) {
        if let i = favorites.firstIndex(where: { $0.id == s.id }) {
            favorites.remove(at: i)
        } else {
            favorites.insert(s, at: 0)
        }
        if let data = try? JSONEncoder().encode(favorites) {
            defaults.set(data, forKey: "hg.favorites")
        }
        if category == .favorites { cards = favorites }
    }

    func lastIndex(_ s: HGSeries) -> Int? { progress[s.id] }
}
