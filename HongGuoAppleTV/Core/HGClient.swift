import Foundation

/// Thin Swift client for the upstream "hongguo-client-api" backend.
/// All content requests go through the backend's `/api/client/v1/transport`
/// proxy, exactly like the upstream TV web client does.
final class HGClient {
    static let shared = HGClient()

    let bridge = HGJSBridge.shared
    let installationId: String
    private let session: URLSession
    private(set) var algorithmVersion: String

    private init() {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "hg.installationId") {
            installationId = id
        } else {
            let id = UUID().uuidString.lowercased()
            defaults.set(id, forKey: "hg.installationId")
            installationId = id
        }
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.httpAdditionalHeaders = ["Content-Type": "application/json"]
        session = URLSession(configuration: cfg)
        algorithmVersion = bridge.algorithmVersion
    }

    private var identityHeader: String {
        HGConfig.identityHeader(installationId: installationId, algorithmVersion: algorithmVersion)
    }

    // MARK: - client API

    func clientAPI(_ path: String, method: String = "GET", payload: [String: Any]? = nil) async throws -> [String: Any] {
        let url = URL(string: HGConfig.backendOrigin + path)!
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(identityHeader, forHTTPHeaderField: "X-Hongguo-Client-Identity")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let payload { req.httpBody = try JSONSerialization.data(withJSONObject: payload) }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw HGError.network("后端响应异常（\((resp as? HTTPURLResponse)?.statusCode ?? -1)）")
        }
        return try hgParseBigIntSafeJSON(String(data: data, encoding: .utf8) ?? "{}") as? [String: Any] ?? [:]
    }

    func applicationSettings() async throws -> [String: Any] {
        let r = try await clientAPI("/api/public/support")
        return r.hgDict("settings") ?? [:]
    }

    // MARK: - transport proxy

    struct TransportResponse {
        let status: Int
        let headers: [String: Any]
        let body: String
    }

    /// `body` must already be the wire-format base64 string expected by the
    /// backend transport proxy: upstream `transport()` sends `btoa(bytes)`,
    /// i.e. a base64 string of the raw request bytes. Algorithm-generated
    /// request specs already carry that form; plain JSON bodies are encoded here.
    func transport(url: String, method: String, headers: [String: String], body: String? = nil) async throws -> TransportResponse {
        let payload: [String: Any] = ["url": url, "method": method, "headers": headers, "body": body ?? ""]
        let result = try await clientAPI("/api/client/v1/transport", method: "POST", payload: payload)
        return TransportResponse(
            status: result.hgInt("status") ?? 0,
            headers: result.hgDict("headers") ?? [:],
            body: result.hgString("body") ?? ""
        )
    }

    /// Signed request to an upstream content API through the transport proxy.
    func official(origin: String, path: String, params: [String: Any] = [:], body: [String: Any]? = nil) async throws -> Any {
        var merged = try bridge.deviceParams()
        merged.merge(params) { _, new in new }
        let bodyString: String? = body.flatMap { try? hgJSONString($0) }
        let signed = try bridge.sign(url: origin + path, params: merged, body: bodyString)
        var headers = signed.headers
        headers["User-Agent"] = bridge.appUA
        let wireBody = bodyString.map { Data($0.utf8).base64EncodedString() }
        let res = try await transport(url: signed.url, method: wireBody == nil ? "GET" : "POST", headers: headers, body: wireBody)
        guard (200..<300).contains(res.status), !res.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HGError.network("内容请求失败（HTTP \(res.status)）")
        }
        let parsed = try hgParseBigIntSafeJSON(res.body)
        // upstream FL(): reject API-level error codes
        if let obj = parsed as? [String: Any] {
            let data = obj.hgDict("data") ?? obj
            let code = data.hgInt("error_code") ?? obj.hgInt("code") ?? obj.hgInt("status_code") ?? 0
            if code != 0 || ["fail", "error"].contains(obj.hgString("message")?.lowercased() ?? "") {
                throw HGError.content("红果接口暂不可用（\(code)）")
            }
            return data
        }
        return parsed
    }
}
