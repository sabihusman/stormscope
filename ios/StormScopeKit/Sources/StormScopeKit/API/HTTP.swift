import Foundation

// Port of src/lib/fetch.ts: JSON fetch with timeout, useful errors and Open-Meteo 429 tiering.

public struct HTTPError: Error, Sendable, CustomStringConvertible {
    public var status: Int
    public var url: URL
    /// Server-provided reason (e.g. Open-Meteo's "Daily API request limit exceeded").
    public var reason: String?
    /// The body was not JSON (an error or throttling page behind an OK status).
    public var nonJSON = false
    public var description: String { "HTTP \(status) for \(url.absoluteString)" }
}

public enum LimitTier: Sendable { case minute, hour, day }

private func isOpenMeteo(_ url: URL) -> Bool { url.host?.hasSuffix("open-meteo.com") ?? false }

/// Which Open-Meteo quota tier a 429 reason names (nil for any other service's 429).
public func limitTier(_ error: Error) -> LimitTier? {
    guard let e = error as? HTTPError, e.status == 429, isOpenMeteo(e.url) else { return nil }
    let r = (e.reason ?? "").lowercased()
    if r.contains("daily") { return .day }
    if r.contains("hourly") { return .hour }
    return .minute
}

/// Identifies this app to APIs that ask for a User-Agent with contact (api.weather.gov, Nominatim).
public let appUserAgent = "StormScope-iOS/0.1 (github.com/sabihusman/stormscope)"

public struct HTTP: Sendable {
    public var session: URLSession
    public init(session: URLSession = .shared) {
        self.session = session
    }

    public static let shared = HTTP()

    public func data(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 15) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(appUserAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["reason"] as? String
            throw HTTPError(status: status, url: url, reason: reason)
        }
        return data
    }

    /// Decodes JSON; an OK status with a non-JSON body is reported as a throttling/error page.
    /// `snakeCase`: the service's keys are snake_case (`temperature_2m`), read into camelCase properties (`temperature2m`).
    public func json<T: Decodable>(_: T.Type, from url: URL, headers: [String: String] = [:], timeout: TimeInterval = 15,
                                   snakeCase: Bool = false) async throws -> T {
        let d = try await data(url, headers: headers, timeout: timeout)
        do {
            return try JSONDecoder.api(snakeCase: snakeCase).decode(T.self, from: d)
        } catch {
            if (try? JSONSerialization.jsonObject(with: d)) == nil {
                throw HTTPError(status: 200, url: url, nonJSON: true)
            }
            throw error
        }
    }
}

/// A short, user-facing reason for a failed request (port of `describeError`).
public func describeError(_ error: Error) -> String {
    if let e = error as? HTTPError {
        if e.nonJSON {
            return isOpenMeteo(e.url) ? "Open-Meteo is throttling this network (non-JSON answer) — retrying shortly" : "Service answered with an error page (HTTP \(e.status))"
        }
        if e.status != 429 { return "Service returned \(e.status)" }
        if !isOpenMeteo(e.url) { return "rate-limited by \(e.url.host ?? e.url.absoluteString) (HTTP 429) — try again later" }
        switch limitTier(e) {
        case .day: return "Open-Meteo daily limit reached for this network (10 000 calls) — resets at 00:00 UTC"
        case .hour: return "Open-Meteo hourly limit reached for this network (5 000 calls) — try again next hour"
        default: return "Open-Meteo per-minute limit reached — retrying shortly"
        }
    }
    if let u = error as? URLError {
        switch u.code {
        case .timedOut: return "Request timed out"
        case .cancelled: return "Cancelled"
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "Offline"
        default: return "Network error"
        }
    }
    if error is CancellationError { return "Cancelled" }
    if error is DecodingError { return "Unexpected response format" }
    return (error as NSError).localizedDescription
}

extension JSONDecoder {
    /// A decoder for API responses. Foundation's `.convertFromSnakeCase` turns `temperature_2m` into `temperature2M`;
    /// this one leaves a part that starts with a digit as it is (`temperature2m`, `windSpeed10m`).
    static func api(snakeCase: Bool) -> JSONDecoder {
        let d = JSONDecoder()
        if snakeCase {
            d.keyDecodingStrategy = .custom { path in
                APIKey(stringValue: camelCase(path.last!.stringValue))
            }
        }
        return d
    }
}

/// `temperature_2m_max` → `temperature2mMax`.
func camelCase(_ snake: String) -> String {
    let parts = snake.split(separator: "_", omittingEmptySubsequences: true)
    guard let first = parts.first else { return snake }
    return String(first) + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
}

private struct APIKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) {
        self.stringValue = stringValue
    }
    init?(intValue _: Int) { nil }
}

extension URL {
    /// Builds a URL from a base and query items, failing loudly on a programming error.
    static func make(_ base: String, _ query: [(String, String)]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return c.url!
    }
}

/// Fixed-precision formatting, matching JS `toFixed` for the query strings the web app sends.
func fixed(_ v: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", v) }
