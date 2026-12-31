import Foundation

enum GoldError: LocalizedError {
    case badResponse
    case noData
    var errorDescription: String? {
        switch self {
        case .badResponse: return "تعذّر الاتصال بمصدر السعر. تحقق من الإنترنت وحاول مجدداً."
        case .noData: return "مصدر السعر لم يرجع شموعاً كافية للتحليل."
        }
    }
}

struct GoldQuote {
    let candles: [Candle]
    /// Yahoo's regularMarketPrice — fresher than the last (still-forming) candle close.
    let livePrice: Double?
    let previousClose: Double?
}

/// Live gold candles from Yahoo Finance public chart endpoint (GC=F, gold futures proxy for XAU/USD).
/// No API key required. Market data for analysis/paper trading only — not a broker feed.
/// Falls back from query1 to query2 if the first host fails.
struct GoldService {
    static func fetch(timeframe: Timeframe) async throws -> GoldQuote {
        var lastError: Error = GoldError.badResponse
        for host in ["query1.finance.yahoo.com", "query2.finance.yahoo.com"] {
            do {
                return try await fetch(host: host, timeframe: timeframe)
            } catch {
                lastError = error
                if Task.isCancelled { throw error }
            }
        }
        throw lastError
    }

    private static func fetch(host: String, timeframe: Timeframe) async throws -> GoldQuote {
        var components = URLComponents(string: "https://\(host)/v8/finance/chart/GC=F")!
        components.queryItems = [
            URLQueryItem(name: "interval", value: timeframe.rawValue),
            URLQueryItem(name: "range", value: timeframe.range),
            URLQueryItem(name: "includePrePost", value: "true")
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw GoldError.badResponse
        }
        let decoded = try JSONDecoder().decode(YahooResponse.self, from: data)
        guard let result = decoded.chart.result?.first,
              let timestamps = result.timestamp,
              let quote = result.indicators.quote.first else {
            throw GoldError.noData
        }
        var candles: [Candle] = []
        candles.reserveCapacity(timestamps.count)
        for i in timestamps.indices {
            guard i < quote.open.count, i < quote.high.count,
                  i < quote.low.count, i < quote.close.count,
                  let o = quote.open[i], let h = quote.high[i],
                  let l = quote.low[i], let c = quote.close[i],
                  o > 0, h >= l else { continue }
            candles.append(Candle(date: Date(timeIntervalSince1970: TimeInterval(timestamps[i])),
                                  open: o, high: h, low: l, close: c))
        }
        candles.sort { $0.date < $1.date }
        // Drop duplicate timestamps Yahoo occasionally repeats at session edges.
        candles = candles.reduce(into: [Candle]()) { acc, candle in
            if acc.last?.date != candle.date { acc.append(candle) }
        }
        guard candles.count >= 60 else { throw GoldError.noData }
        let live = result.meta?.regularMarketPrice
        return GoldQuote(candles: candles,
                         livePrice: (live ?? 0) > 0 ? live : nil,
                         previousClose: result.meta?.chartPreviousClose)
    }
}

private struct YahooResponse: Decodable {
    struct Chart: Decodable { let result: [Result]? }
    struct Result: Decodable {
        let meta: Meta?
        let timestamp: [Int]?
        let indicators: Indicators
    }
    struct Meta: Decodable {
        let regularMarketPrice: Double?
        let chartPreviousClose: Double?
    }
    struct Indicators: Decodable { let quote: [Quote] }
    struct Quote: Decodable {
        let open: [Double?]
        let high: [Double?]
        let low: [Double?]
        let close: [Double?]
    }
    let chart: Chart
}
