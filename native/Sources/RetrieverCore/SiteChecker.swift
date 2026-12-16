// 本番のサイトが応答するかを確かめる。読み方は Node 版の checkSite と同じ。
// - 転送（3xx）はたどらない。Cloudflare Access のログイン画面へ飛ばされたら「Access の内側」とみなす。
// - ふつうのページは HTML から読み込んでいる JS の名前（index-xxxx など）を版とみなす。health は JSON の version か commit。
import Foundation

struct SiteResult: Sendable { var ok = false; var code = 0; var version = ""; var access: Bool? = nil; var error = ""; var ms = 0 }

final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}

enum SiteChecker {
  static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    c.urlCache = nil
    c.httpShouldSetCookies = false
    c.httpCookieStorage = nil
    c.timeoutIntervalForRequest = 10
    c.timeoutIntervalForResource = 10
    c.httpMaximumConnectionsPerHost = 2
    return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
  }()

  /// JSON.parse が失敗したときの文（V8 の言い方に寄せる）
  static func jsonError(_ d: Data) -> String {
    let s = String(decoding: d, as: UTF8.self)
    guard let c = s.first(where: { !$0.isWhitespace }) else { return "Unexpected end of JSON input" }
    let head = Str.jsPrefix(s, 10)
    return Str.jsLength(s) > 10 ? "Unexpected token '\(c)', \"\(head)\"... is not valid JSON" : "Unexpected token '\(c)', \"\(s)\" is not valid JSON"
  }

  static func check(_ s: SiteConf) async -> SiteResult {
    var r = SiteResult()
    let t0 = DispatchTime.now().uptimeNanoseconds
    do {
      guard let url = URL(string: s.url) else { throw URLError(.badURL) }
      var req = URLRequest(url: url)
      req.setValue("no-cache", forHTTPHeaderField: "cache-control")
      let (data, resp) = try await session.data(for: req)
      guard let h = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
      r.code = h.statusCode
      let loc = h.value(forHTTPHeaderField: "location") ?? ""
      if s.expectAccess { r.access = h.statusCode >= 300 && h.statusCode < 400 && loc.contains("cloudflareaccess.com") }
      let okRange = (200...299).contains(h.statusCode)
      if r.access == true { r.ok = true; r.version = "（Access の内側）" }
      else if s.health {
        guard let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { throw CommandError(message: jsonError(data)) }
        let j = any as? [String: Any] ?? [:]
        r.ok = okRange && (jsString(j["status"]) == "ok" && j["status"] is String || (j["ok"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } == true)
        r.version = jsTruthy(j["version"]) ? jsString(j["version"]) : (jsTruthy(j["commit"]) ? jsString(j["commit"]) : "")
      } else {
        let html = String(decoding: data, as: UTF8.self)
        r.ok = okRange
        if let m = Re.match(html, "(?:src|href)=\"([^\"]+(?:index|entry|main|app)[-.][^\"]+\\.js)\""), let src = m[1] {
          r.version = Re.replace(String(src.split(separator: "/", omittingEmptySubsequences: false).last ?? ""), "\\.js$", "")
        }
      }
    } catch let e as URLError {
      r.error = e.code == .timedOut ? "10秒で応答なし" : "fetch failed"
    } catch let e as CommandError {
      r.error = e.message
    } catch {
      r.error = "fetch failed"
    }
    r.ms = Int((Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000).rounded())
    return r
  }
}
