import Foundation

/// Swift port of the upstream `dS()` playback runtime: it orchestrates the
/// pure-computation algorithm (identity registration, request signing, response
/// parsing) and performs every network hop through the backend transport proxy.
final class HGPlayback {
    static let shared = HGPlayback()

    private let client = HGClient.shared
    private let bridge = HGJSBridge.shared
    private var cachedIdentity: [String: Any]?

    private init() {}

    /// Load playable URLs for one episode (vid).
    func load(videoId: String, videoPlatform: Int = 3, contentType: Int = 1004) async throws -> [HGPlaybackItem] {
        guard !videoId.isEmpty, videoId.allSatisfy({ $0.isNumber }) else {
            throw HGError.content("作品或视频编号无效")
        }
        let identity = try await ensureIdentity()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        do {
            let built = try bridge.algorithmCall("buildRequest", input: [
                "videoId": videoId, "contentType": contentType, "videoPlatform": videoPlatform,
                "identity": identity, "nowMs": now, "hostApi": 1,
            ] as [String: Any])
            guard var req = built as? [String: Any] else { throw HGError.algorithm("取源请求构造失败") }
            req["signed"] = true
            req["nowMs"] = now
            var response = try await perform(req, identity: identity)
            var phase = "model"
            for step in 0..<3 {
                let parsed = try bridge.algorithmCall("parse", input: [
                    "response": response, "phase": phase, "videoId": videoId, "identity": identity,
                ] as [String: Any])
                guard let out = parsed as? [String: Any] else { throw HGError.algorithm("取源解析失败") }
                if let failure = out.hgString("failure") {
                    throw HGError.content(failure == "access" ? "服务端拒绝提供本集片源" : "播放资料解析失败")
                }
                if let list = out["videoList"] {
                    let items = try hgParsePlaybackList(list, videoId: videoId, bridge: bridge, seed: out.hgString("keySeed"))
                    guard !items.isEmpty else { throw HGError.content("本集没有可播放片源") }
                    return items
                }
                guard var followup = out.hgDict("followup"), step < 2 else {
                    throw HGError.content("播放接口跟随次数超限")
                }
                followup["signed"] = false
                response = try await perform(followup, identity: identity)
                phase = "fallback"
            }
            throw HGError.content("播放接口跟随次数超限")
        } catch {
            // Upstream invalidates the anonymous identity on any failure so the
            // next attempt re-registers.
            cachedIdentity = nil
            throw error
        }
    }

    private func ensureIdentity() async throws -> [String: Any] {
        if let cachedIdentity { return cachedIdentity }
        let ir = try bridge.algorithmCall("identityRequest", input: [
            "nowMs": Int64(Date().timeIntervalSince1970 * 1000),
            "hostApi": 1,
            "device": ["platform": "browser"],
        ] as [String: Any])
        guard let obj = ir as? [String: Any], var request = obj.hgDict("request"), let state = obj["state"] else {
            throw HGError.algorithm("匿名播放身份登记失败")
        }
        request["signed"] = false
        let response = try await perform(request, identity: nil)
        let value = try bridge.algorithmCall("identityResponse", input: ["response": response, "state": state] as [String: Any])
        guard let identity = value as? [String: Any], identity.hgString("failure") == nil,
              !(identity.hgString("deviceId") ?? "").isEmpty else {
            throw HGError.content("匿名播放身份登记失败")
        }
        cachedIdentity = identity
        return identity
    }

    /// Port of upstream `r()`: build the wire request, optionally sign it, send
    /// through the transport proxy and parse the response with big-int safety.
    private func perform(_ spec: [String: Any], identity: [String: Any]?) async throws -> Any {
        let urlString = spec.hgString("url") ?? ""
        guard let baseURL = URLComponents(string: urlString), baseURL.scheme != nil else {
            throw HGError.algorithm("取源地址无效")
        }
        var comps = baseURL
        var params: [String: Any] = [:]
        if let pairs = spec["query"] as? [Any] {
            for pair in pairs {
                if let a = pair as? [Any], a.count >= 2 { params[hgString(a[0])] = hgString(a[1]) }
                else if let a = pair as? [String: Any], let k = a["key"] as? String { params[k] = hgString(a["value"]) }
            }
        }
        let query = hgURLEncode(params)
        if !query.isEmpty {
            let existing = comps.percentEncodedQuery ?? ""
            comps.percentEncodedQuery = existing.isEmpty ? query : existing + "&" + query
        }
        guard let finalURL = comps.url?.absoluteString else { throw HGError.algorithm("取源地址拼接失败") }
        let body = spec.hgString("body") ?? ""
        let method = spec.hgString("method")?.uppercased() ?? "GET"
        var headers: [String: String] = [:]
        for (k, v) in spec.hgDict("headers") ?? [:] { headers[k] = String(describing: v) }

        if spec["signed"] as? Bool ?? false, let identity {
            let wire: [String: Any] = [
                "url": finalURL,
                "query": comps.percentEncodedQuery ?? "",
                "body": body,
            ]
            let signed = try bridge.algorithmCall("sign", input: [
                "wire": wire, "identity": identity, "nowMs": spec["nowMs"] as? Int64 ?? Int64(Date().timeIntervalSince1970 * 1000),
            ] as [String: Any])
            for (k, v) in (signed as? [String: Any])?.hgDict("headers") ?? [:] {
                headers[k] = String(describing: v)
            }
        }

        let res = try await client.transport(
            url: finalURL, method: method, headers: headers,
            body: method == "POST" ? body : ""
        )
        guard (200..<300).contains(res.status), !res.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HGError.network("获取播放资料失败（HTTP \(res.status)）")
        }
        return try hgParseBigIntSafeJSON(res.body)
    }
}
