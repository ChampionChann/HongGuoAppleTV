import Foundation

/// Static configuration mirroring the upstream web client's identity.
/// The upstream project (ILikeVideo/HongGuoTV) publishes binaries only; the
/// values below are taken from its public bootstrap/config assets.
enum HGConfig {
    static let backendOrigin = "https://tv-admin.curatedlifefinds.com"
    static let officialAPIOrigin = "https://api5-normal-sinfonlineb.fqnovel.com"
    static let readingOrigin = "https://reading.snssdk.com"

    static let appId = "com.hongguo.client.tv"
    static let product = "tv"
    /// Upstream TV web packages identify as "webos"; keep the same value so the
    /// shared client API serves the TV catalogue.
    static let platform = "webos"
    static let channel = "beta"
    static let hostVersion = "2.0.1"
    static let hostApi = 1
    static let bundleVersion = "1.0.273"
    static let builtinBundleHash = "3b7e24aa61427c7bc89fa59d41380e7bc0d7fac11df161df5cf0d9b71cb485f2"
    static let arch = "universal"

    static let capabilities: [String] = [
        "json-v1", "bytes-v1", "hash-v1", "aes-v1", "random-v1", "gzip-v1",
        "identity-v1", "media-worker-v1", "web-ui-v1", "ota-activation-v2",
        "ota-policy-v1", "algorithm-forward-only-v1", "ota-version-identity-v2",
    ]

    static func identity(installationId: String, algorithmVersion: String = "") -> [String: Any] {
        [
            "appId": appId,
            "product": product,
            "platform": platform,
            "installationId": installationId,
            "channel": channel,
            "hostVersion": hostVersion,
            "hostApi": hostApi,
            "bundleVersion": bundleVersion,
            "baselineVersion": bundleVersion,
            "builtinBundleVersion": bundleVersion,
            "builtinBundleHash": builtinBundleHash,
            "algorithmVersion": algorithmVersion,
            "arch": arch,
            "capabilities": capabilities,
        ]
    }

    static func identityHeader(installationId: String, algorithmVersion: String = "") -> String {
        let obj = identity(installationId: installationId, algorithmVersion: algorithmVersion)
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return "" }
        return data.base64EncodedString()
    }
}

enum HGError: LocalizedError {
    case bridge(String)
    case algorithm(String)
    case network(String)
    case parsing(String)
    case content(String)

    var errorDescription: String? {
        switch self {
        case .bridge(let s), .algorithm(let s), .network(let s), .parsing(let s), .content(let s):
            return s
        }
    }
}

// MARK: - JSON helpers

func hgJSONString(_ value: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value, options: [])
    guard let s = String(data: data, encoding: .utf8) else { throw HGError.parsing("JSON 编码失败") }
    return s
}

func hgJSONObject(_ string: String) throws -> [String: Any] {
    guard let data = string.data(using: .utf8),
          let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw HGError.parsing("JSON 解析失败") }
    return obj
}

/// JS string literal suitable for `evaluateScript("fn(\(literal))")`.
func hgJSLiteral(_ string: String) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: [string], options: [])) ?? Data()
    let json = String(data: data, encoding: .utf8) ?? "[\"\"]"
    return String(json.dropFirst().dropLast())
}

/// Port of upstream `UL()`: JSON.parse with 16+ digit numbers kept as strings,
/// otherwise 19-digit series/video ids lose precision in Foundation's NSNumber.
func hgParseBigIntSafeJSON(_ text: String) throws -> Any {
    let pattern = #""(?:\\.|[^"\\])*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?"#
    guard let re = try? NSRegularExpression(pattern: pattern, options: []) else {
        throw HGError.parsing("正则初始化失败")
    }
    let ns = text as NSString
    let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
    var out = ""
    var cursor = 0
    for m in matches {
        let r = m.range
        if r.location > cursor { out += ns.substring(with: NSRange(location: cursor, length: r.location - cursor)) }
        let token = ns.substring(with: r)
        if token.first == "\"" {
            out += token
        } else if token.count >= 16, !token.contains("."), !token.contains("e"), !token.contains("E") {
            out += "\"\(token)\""
        } else {
            out += token
        }
        cursor = r.location + r.length
    }
    if cursor < ns.length { out += ns.substring(from: cursor) }
    guard let data = out.data(using: .utf8) else { throw HGError.parsing("编码失败") }
    return try JSONSerialization.jsonObject(with: data, options: [])
}

/// Port of upstream `nS()` (python-style urlencode).
func hgURLEncode(_ params: [String: Any]) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    func enc(_ s: String) -> String {
        (s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s)
            .replacingOccurrences(of: "!", with: "%21")
            .replacingOccurrences(of: "'", with: "%27")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
    }
    return params.map { "\(enc($0.key))=\(enc(String(describing: $0.value)))" }.joined(separator: "&")
}

extension Dictionary where Key == String, Value == Any {
    func hgString(_ key: String) -> String? {
        if let s = self[key] as? String { return s }
        if let n = self[key] as? NSNumber { return n.stringValue }
        return nil
    }
    func hgInt(_ key: String) -> Int? {
        if let n = self[key] as? NSNumber { return n.intValue }
        if let s = self[key] as? String { return Int(s) }
        return nil
    }
    func hgDict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func hgArray(_ key: String) -> [Any]? { self[key] as? [Any] }
}
