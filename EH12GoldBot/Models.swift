import Foundation

struct Candle: Identifiable, Codable {
    var id: Date { date }
    let date: Date
    let open: Double
    let high: Double
    let low: Double
    let close: Double
    var isUp: Bool { close >= open }
}

/// Chart timeframes backed by real Yahoo intervals (GC=F).
enum Timeframe: String, CaseIterable, Identifiable {
    case m5 = "5m"
    case m15 = "15m"
    case h1 = "60m"
    case d1 = "1d"
    case w1 = "1wk"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .m5: return "5 دقائق"
        case .m15: return "15 دقيقة"
        case .h1: return "ساعة"
        case .d1: return "يوم"
        case .w1: return "أسبوع"
        }
    }
    var shortLabel: String {
        switch self {
        case .m5: return "5m"
        case .m15: return "15m"
        case .h1: return "1H"
        case .d1: return "1D"
        case .w1: return "1W"
        }
    }
    /// Range chosen so every timeframe returns ≥ 60 candles for the indicators.
    var range: String {
        switch self {
        case .m5: return "5d"
        case .m15: return "5d"
        case .h1: return "1mo"
        case .d1: return "6mo"
        case .w1: return "2y"
        }
    }
}

enum TradeDirection: String, Codable {
    case buy = "شراء"
    case sell = "بيع"
    case wait = "انتظار"
}

struct Analysis {
    let direction: TradeDirection
    let entry: Double
    let stopLoss: Double
    let takeProfit: Double
    let confidence: Int
    let rsi: Double
    let atr: Double
    let adx: Double
    let ema20: Double
    let ema50: Double
    let ema200: Double
    let support: Double
    let resistance: Double
    let reasons: [String]
    let createdAt: Date

    /// Reward : risk of the proposed levels (2.0 by construction).
    var rewardRisk: Double {
        let risk = abs(entry - stopLoss)
        guard risk > 0 else { return 0 }
        return abs(takeProfit - entry) / risk
    }
}

/// Paper (simulated) trade. New fields are optional so trades saved by the
/// previous app version still decode.
struct PaperTrade: Identifiable, Codable {
    let id: UUID
    let direction: TradeDirection
    let entry: Double
    let stopLoss: Double
    let takeProfit: Double
    let openedAt: Date
    var closedAt: Date?
    var closePrice: Double?
    var lot: Double?          // XAU/USD lots (1 lot = 100 oz)
    var riskUSD: Double?      // dollars risked to the stop at open
    var closeReason: String?  // "يدوي" / "وقف الخسارة" / "تحقيق الهدف"

    var isOpen: Bool { closedAt == nil }
    var effectiveLot: Double { lot ?? 0.01 }

    func profitPoints(currentPrice: Double) -> Double {
        let exit = closePrice ?? currentPrice
        return direction == .buy ? exit - entry : entry - exit
    }

    /// $ P/L: points × 100 oz/lot × lots.
    func profitUSD(currentPrice: Double) -> Double {
        profitPoints(currentPrice: currentPrice) * 100.0 * effectiveLot
    }

    /// Realised R multiple once closed (nil while open / unknown risk).
    var realisedR: Double? {
        guard let closePrice, let riskUSD, riskUSD > 0 else { return nil }
        return profitUSD(currentPrice: closePrice) / riskUSD
    }
}

struct ChatMessage: Identifiable {
    let id = UUID()
    let isUser: Bool
    let text: String
    let date = Date()
}

enum AIProvider: String, CaseIterable, Identifiable {
    case openAI = "OpenAI"
    case gemini = "Gemini"
    var id: String { rawValue }
    var defaultModel: String {
        switch self {
        case .openAI: return "gpt-4o-mini"
        case .gemini: return "gemini-2.0-flash"
        }
    }
    var keychainAccount: String { "ai.\(rawValue)" }
    var keyHint: String {
        switch self {
        case .openAI: return "sk-…"
        case .gemini: return "AIza…"
        }
    }
}
