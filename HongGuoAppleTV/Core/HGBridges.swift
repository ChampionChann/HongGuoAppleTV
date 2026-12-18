import Foundation
import JavaScriptCore

/// Runs the pure-computation JS assets extracted from the upstream web package
/// inside JavaScriptCore. Everything network-related stays in Swift.
final class HGJSBridge {
    static let shared = HGJSBridge()

    private let signContext: JSContext?
    private let algoContext: JSContext?
    let algorithmBundle: [String: Any]?
    let algorithmVersion: String
    let appUA: String
    let videoUA: String

    private init() {
        let res = Bundle.main
        let signURL = res.url(forResource: "sign-lib", withExtension: "js")
        let shimURL = res.url(forResource: "jsc-shims", withExtension: "js")
        let workerURL = res.url(forResource: "algorithm-worker", withExtension: "js")
        let algoURL = res.url(forResource: "algorithm", withExtension: "json")

        var sign: JSContext?
        if let url = signURL, let src = try? String(contentsOf: url, encoding: .utf8) {
            let ctx = JSContext()!
            ctx.exceptionHandler = { _, exc in
                if let e = exc { NSLog("[HGJS] sign exception: \(e.toString() ?? "")") }
            }
            ctx.evaluateScript(src)
            if let obj = ctx.objectForKeyedSubscript("HGSign"), obj.isUndefined == false {
                sign = ctx
            }
        }

        var algo: JSContext?
        var bundle: [String: Any]?
        if let url = algoURL, let data = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            bundle = obj
        }
        if let url = workerURL, let src = try? String(contentsOf: url, encoding: .utf8), bundle != nil {
            let ctx = JSContext()!
            ctx.exceptionHandler = { _, exc in
                if let e = exc { NSLog("[HGJS] algo exception: \(e.toString() ?? "")") }
            }
            // tvOS ships no WebKit: inject the Web-API shims first, then the
            // pure-computation upstream worker (self.onmessage / postMessage).
            if let url = shimURL, let shim = try? String(contentsOf: url, encoding: .utf8) {
                ctx.evaluateScript(shim)
            }
            ctx.evaluateScript(src)
            if let fn = ctx.objectForKeyedSubscript("HGAlgoCall"), fn.isUndefined == false {
                algo = ctx
                _ = fn.call(withArguments: [try! hgJSONString([
                    "id": 1, "method": "init", "bundle": bundle!,
                ] as [String: Any])])
            }
        }

        signContext = sign
        algoContext = algo
        algorithmBundle = bundle
        algorithmVersion = bundle?.hgString("version") ?? "未内置"
        appUA = (signContext?.objectForKeyedSubscript("HGSign")
            .flatMap { $0.objectForKeyedSubscript("APP_UA")?.toString() }) ?? ""
        videoUA = (signContext?.objectForKeyedSubscript("HGSign")
            .flatMap { $0.objectForKeyedSubscript("VIDEO_UA")?.toString() }) ?? ""
    }

    var isReady: Bool { signContext != nil }

    // MARK: signing

    func deviceParams() throws -> [String: Any] {
        guard let ctx = signContext else { throw HGError.bridge("签名库未加载") }
        let v = ctx.objectForKeyedSubscript("HGSign")?
            .objectForKeyedSubscript("deviceJSON")?.call(withArguments: [])
        guard let s = v?.toString(), !s.isEmpty else { throw HGError.bridge("设备参数生成失败") }
        return try hgJSONObject(s)
    }

    /// Returns the signed absolute URL and the headers required by the upstream API.
    func sign(url: String, params: [String: Any], body: String? = nil, now: Int64? = nil) throws -> (url: String, headers: [String: String]) {
        guard let ctx = signContext else { throw HGError.bridge("签名库未加载") }
        var input: [String: Any] = ["url": url, "params": params]
        if let body { input["body"] = body }
        input["now"] = now ?? Int64(Date().timeIntervalSince1970 * 1000)
        let fn = ctx.objectForKeyedSubscript("HGSign")?.objectForKeyedSubscript("signJSON")
        guard let out = fn?.call(withArguments: [try hgJSONString(input)])?.toString() else {
            throw HGError.bridge("签名失败")
        }
        let obj = try hgJSONObject(out)
        guard let signedURL = obj.hgString("url") else { throw HGError.bridge("签名结果缺少 URL") }
        var headers: [String: String] = [:]
        for (k, v) in obj["headers"] as? [String: Any] ?? [:] {
            headers[k] = String(describing: v)
        }
        return (signedURL, headers)
    }

    /// spade URL decryption + content key derivation (upstream `HL()` helpers).
    func crypto(url: String?, seed: String?, spadeA: String?) throws -> (url: String, key: [Int]) {
        guard let ctx = signContext else { throw HGError.bridge("签名库未加载") }
        var input: [String: Any] = [:]
        if let url { input["url"] = url }
        if let seed { input["seed"] = seed }
        if let spadeA { input["spadeA"] = spadeA }
        let fn = ctx.objectForKeyedSubscript("HGSign")?.objectForKeyedSubscript("cryptoJSON")
        guard let out = fn?.call(withArguments: [try hgJSONString(input)])?.toString() else {
            throw HGError.bridge("解密桥调用失败")
        }
        let obj = try hgJSONObject(out)
        return (obj.hgString("url") ?? "", (obj["key"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? [])
    }

    // MARK: playback algorithm (pure computation, synchronous)

    func algorithmCall(_ method: String, input: Any? = nil) throws -> Any {
        guard let ctx = algoContext, let bundle = algorithmBundle else {
            throw HGError.bridge("播放算法未加载")
        }
        var msg: [String: Any] = ["id": 1, "method": method, "bundle": bundle]
        if let input { msg["input"] = input }
        let fn = ctx.objectForKeyedSubscript("HGAlgoCall")
        guard let out = fn?.call(withArguments: [try hgJSONString(msg)])?.toString() else {
            throw HGError.algorithm("算法执行失败")
        }
        let obj = try hgJSONObject(out)
        if let e = obj.hgString("error") { throw HGError.algorithm(e) }
        return obj["value"] ?? NSNull()
    }
}
