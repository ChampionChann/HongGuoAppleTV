import Foundation

struct HGSeries: Identifiable, Hashable, Codable {
    let id: String
    var title: String
    var cover: String
    var intro: String
    var badge: String
    var episodeCount: Int?
    var videoId: String?
    var tags: String?
}

struct HGEpisode: Identifiable, Hashable {
    let id: String
    var index: Int
    var title: String
    var cover: String
    var duration: Int
}

struct HGPlaybackItem: Hashable {
    var urls: [String]
    var quality: String
    var codec: String
    var width: Int
    var height: Int
    var key: [Int]
}

/// Cover fields in the upstream API are either strings or {url,url_list,uri}.
func hgCover(_ value: Any?) -> String {
    var s = ""
    if let str = value as? String { s = str }
    else if let d = value as? [String: Any] {
        s = d.hgString("url")
            ?? (d.hgArray("url_list")?.first as? String)
            ?? d.hgString("uri") ?? ""
    }
    guard !s.isEmpty, s.count <= 4096 else { return "" }
    if s.hasPrefix("//") { return "https:" + s }
    return s
}

func hgString(_ value: Any?) -> String {
    if let s = value as? String { return s }
    if let n = value as? NSNumber { return n.stringValue }
    return ""
}

func hgID(_ d: [String: Any], _ keys: [String]) -> String {
    for k in keys {
        let v = hgString(d[k])
        if !v.isEmpty, v != "0" { return v }
    }
    return ""
}

/// Recursive equivalent of upstream `e1()`: collect every `video_data` entry
/// nested inside `cell_data`.
func hgCollectVideoData(_ node: Any?, into out: inout [[String: Any]]) {
    if let arr = node as? [Any] {
        for x in arr { hgCollectVideoData(x, into: &out) }
    } else if let d = node as? [String: Any] {
        if let videos = d.hgArray("video_data") {
            for v in videos { if let v = v as? [String: Any] { out.append(v) } }
        }
        hgCollectVideoData(d["cell_data"], into: &out)
    }
}

/// Equivalent of upstream `Nh()`: normalise one video_data entry into a card.
func hgFirstString(_ d: [String: Any], _ keys: [String]) -> String {
    for k in keys {
        if let s = d[k] as? String, !s.isEmpty, s != "0" { return s }
        if let n = d[k] as? NSNumber, n.stringValue != "0" { return n.stringValue }
    }
    return ""
}

func hgParseSeries(_ v: [String: Any]) -> HGSeries? {
    let detail = v.hgDict("video_detail") ?? v
    let id = hgFirstString(detail, ["series_id_str", "series_id", "book_id_str"])
        .isEmpty ? hgFirstString(v, ["series_id_str", "series_id", "book_id_str", "recommend_group_id"])
                 : hgFirstString(detail, ["series_id_str", "series_id", "book_id_str"])
    guard !id.isEmpty else { return nil }
    let title = hgFirstString(detail, ["title", "series_title", "series_name"])
        .isEmpty ? hgFirstString(v, ["cell_name"]) : hgFirstString(detail, ["title", "series_title", "series_name"])
    let intro = hgFirstString(detail, ["video_desc", "series_intro"])
    var count = detail.hgInt("episode_cnt") ?? v.hgInt("episode_cnt")
    let right = hgFirstString(detail, ["episode_right_text"])
    if count == nil, let m = try? NSRegularExpression(pattern: #"\d+"#),
       let r = m.firstMatch(in: right, range: NSRange(right.startIndex..., in: right)),
       let range = Range(r.range, in: right) { count = Int(right[range]) }
    let list = detail.hgArray("video_list")?.compactMap { $0 as? [String: Any] } ?? []
    let vid = hgFirstString(v, ["vid"]).isEmpty
        ? (hgFirstString(detail, ["vid", "video_id"]).isEmpty
            ? hgFirstString(list.first ?? [:], ["vid_str", "vid"])
            : hgFirstString(detail, ["vid", "video_id"]))
        : hgFirstString(v, ["vid"])
    return HGSeries(
        id: id, title: title.isEmpty ? "未命名作品" : title,
        cover: hgCover(detail["cover"] ?? detail["series_cover"] ?? v["cover"]),
        intro: intro,
        badge: hgFirstString(detail, ["rec_text"]).isEmpty ? (count.map { "全 \($0) 集" } ?? right) : hgFirstString(detail, ["rec_text"]),
        episodeCount: count, videoId: vid.isEmpty ? nil : vid,
        tags: nil
    )
}

func hgParseSeriesFromTab(_ response: Any) -> [HGSeries] {
    guard let root = response as? [String: Any] else { return [] }
    let items = root.hgArray("tab_item")?.compactMap { $0 as? [String: Any] } ?? []
    var videos: [[String: Any]] = []
    for tab in items { hgCollectVideoData(tab["cell_data"], into: &videos) }
    var seen = Set<String>()
    return videos.compactMap { v in
        guard !(v["disable_play"] as? Bool ?? false), let s = hgParseSeries(v), !seen.contains(s.id) else { return nil }
        seen.insert(s.id)
        return s
    }
}

/// Extract episodes from `/reading/bookapi/video_tab/video_detail/v1/` response.
func hgParseEpisodes(_ response: Any) -> [HGEpisode] {
    guard let root = response as? [String: Any] else { return [] }
    let container = root.hgDict("video_data") ?? root.hgDict("video_detail") ?? root
    let raw = container.hgArray("video_list") ?? root.hgArray("video_list") ?? []
    var out: [HGEpisode] = []
    for (i, item) in raw.enumerated() {
        guard let d = item as? [String: Any] else { continue }
        let id = hgID(d, ["vid_str", "vid", "video_id"])
        guard !id.isEmpty else { continue }
        out.append(HGEpisode(
            id: id, index: d.hgInt("vid_index") ?? i + 1,
            title: d.hgString("title") ?? "第 \(i + 1) 集",
            cover: hgCover(d["cover"]), duration: d.hgInt("duration") ?? 0
        ))
    }
    return out
}

/// Equivalent of upstream `HL()`: turn an algorithm `videoList` into playable
/// items, decrypting spade URLs and validating hosts.
func hgParsePlaybackList(_ list: Any?, videoId: String, bridge: HGJSBridge, seed: String?) throws -> [HGPlaybackItem] {
    var entries: [[String: Any]] = []
    if let d = list as? [String: Any] { entries = Array(d.values).compactMap { $0 as? [String: Any] } }
    else if let a = list as? [Any] { entries = a.compactMap { $0 as? [String: Any] } }
    let allowed = ["fqnovel.com", "fqnovelvod.com", "qznovelvod.com", "douyinvod.com", "bytecdn.cn", "pstatp.com", "snssdk.com"]
    var out: [HGPlaybackItem] = []
    for e in entries {
        let rawURLs = [e.hgString("main_url"), e.hgString("backup_url")].compactMap { $0 }.filter { !$0.isEmpty }
        guard !rawURLs.isEmpty else { continue }
        var urls: [String] = []
        for raw in rawURLs {
            let decoded = (try? bridge.crypto(url: raw, seed: seed, spadeA: nil).url) ?? raw
            guard let comp = URLComponents(string: decoded),
                  let host = comp.host?.lowercased(),
                  ["https", "http"].contains(comp.scheme?.lowercased() ?? ""),
                  allowed.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { continue }
            if !urls.contains(decoded) { urls.append(decoded) }
        }
        guard !urls.isEmpty else { continue }
        let key = e.hgString("spade_a").flatMap { try? bridge.crypto(url: nil, seed: nil, spadeA: $0).key } ?? []
        out.append(HGPlaybackItem(
            urls: urls,
            quality: e.hgString("definition") ?? e.hgString("vheight") ?? "未知",
            codec: e.hgString("codec_type") ?? e.hgString("codec") ?? "",
            width: e.hgInt("vwidth") ?? e.hgInt("width") ?? 0,
            height: e.hgInt("vheight") ?? e.hgInt("height") ?? 0,
            key: key
        ))
    }
    // Prefer higher resolution first.
    return out.sorted { ($0.height * $0.width) > ($1.height * $1.width) }
}
