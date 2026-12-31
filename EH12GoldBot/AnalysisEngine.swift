import Foundation

/// Transparent indicator calculations (EMA / RSI / ATR / ADX) over real candles.
/// This is arithmetic, not an AI model — the AI assistant tab is separate and
/// uses the user's own OpenAI/Gemini key. Nothing here guarantees profit.
enum AnalysisEngine {
    static func analyze(candles: [Candle], livePrice: Double? = nil) -> Analysis? {
        guard candles.count >= 60, let last = candles.last else { return nil }
        let closes = candles.map(\.close)
        let ema20 = ema(closes, period: 20)
        let ema50 = ema(closes, period: 50)
        let ema200 = ema(closes, period: min(200, closes.count))
        let rsiValue = rsi(closes, period: 14)
        let atrValue = atr(candles, period: 14)
        let adxValue = adx(candles, period: 14)
        let recent = Array(candles.suffix(48))
        let support = recent.map(\.low).min() ?? last.low
        let resistance = recent.map(\.high).max() ?? last.high
        let price = livePrice ?? last.close

        var score = 0
        var reasons: [String] = []
        if ema20 > ema50 { score += 2; reasons.append("EMA20 فوق EMA50: الزخم القصير صاعد") }
        else { score -= 2; reasons.append("EMA20 تحت EMA50: الزخم القصير هابط") }
        if price > ema200 { score += 2; reasons.append("السعر فوق EMA200: الاتجاه العام صاعد") }
        else { score -= 2; reasons.append("السعر تحت EMA200: الاتجاه العام هابط") }
        if rsiValue >= 50 && rsiValue <= 70 { score += 1; reasons.append("RSI عند \(Int(rsiValue)): قوة شرائية دون تشبّع") }
        else if rsiValue < 50 && rsiValue >= 30 { score -= 1; reasons.append("RSI عند \(Int(rsiValue)): ضغط بيعي دون تشبّع") }
        else { reasons.append("RSI عند \(Int(rsiValue)): منطقة تشبّع، الحذر واجب") }
        if adxValue >= 25 {
            score += (ema20 > ema50 ? 1 : -1)
            reasons.append("ADX عند \(Int(adxValue)): اتجاه قوي يستحق المتابعة")
        } else {
            reasons.append("ADX عند \(Int(adxValue)): اتجاه ضعيف / سوق عرضي")
        }
        reasons.append("الدعم القريب \(format(support)) والمقاومة \(format(resistance))")
        reasons.append("ATR عند \(format(atrValue)): حجم الحركة المعتاد للشمعة")

        let direction: TradeDirection
        if score >= 3 { direction = .buy }
        else if score <= -3 { direction = .sell }
        else { direction = .wait }

        let risk = max(atrValue * 1.5, price * 0.001)
        let stop = direction == .sell ? price + risk : price - risk
        let target = direction == .sell ? price - risk * 2 : price + risk * 2
        var confidence = 45 + abs(score) * 8
        if direction == .wait { confidence = min(confidence, 55) }
        confidence = min(90, confidence)

        return Analysis(direction: direction, entry: price, stopLoss: stop, takeProfit: target,
                        confidence: confidence, rsi: rsiValue, atr: atrValue, adx: adxValue,
                        ema20: ema20, ema50: ema50, ema200: ema200,
                        support: support, resistance: resistance,
                        reasons: reasons, createdAt: Date())
    }

    // MARK: Indicators

    /// EMA seeded with the SMA of the first `period` values (standard), then smoothed.
    static func ema(_ values: [Double], period: Int) -> Double {
        emaSeries(values, period: period).last ?? 0
    }

    static func emaSeries(_ values: [Double], period: Int) -> [Double] {
        guard !values.isEmpty, period > 0 else { return [] }
        let p = min(period, values.count)
        let k = 2.0 / Double(p + 1)
        var result = values.prefix(p).reduce(0, +) / Double(p)
        var series = [Double](repeating: result, count: p)
        for v in values.dropFirst(p) {
            result = v * k + result * (1 - k)
            series.append(result)
        }
        return series
    }

    /// Wilder-smoothed RSI.
    static func rsi(_ values: [Double], period: Int) -> Double {
        guard values.count > period else { return 50 }
        var gains = 0.0, losses = 0.0
        for i in 1...period {
            let diff = values[i] - values[i - 1]
            if diff >= 0 { gains += diff } else { losses -= diff }
        }
        gains /= Double(period); losses /= Double(period)
        for i in (period + 1)..<values.count {
            let diff = values[i] - values[i - 1]
            gains = (gains * Double(period - 1) + max(diff, 0)) / Double(period)
            losses = (losses * Double(period - 1) + max(-diff, 0)) / Double(period)
        }
        if losses == 0 { return gains == 0 ? 50 : 100 }
        return 100 - 100 / (1 + gains / losses)
    }

    /// Wilder-smoothed ATR.
    static func atr(_ candles: [Candle], period: Int) -> Double {
        guard candles.count > period else { return 0 }
        var value = 0.0
        for i in 1...period { value += trueRange(candles, i) }
        value /= Double(period)
        for i in (period + 1)..<candles.count {
            value = (value * Double(period - 1) + trueRange(candles, i)) / Double(period)
        }
        return value
    }

    /// Wilder ADX (trend strength, 0–100). Returns 0 when there is not enough data.
    static func adx(_ candles: [Candle], period: Int) -> Double {
        guard candles.count > period * 2 else { return 0 }
        var trSum = 0.0, plusDMSum = 0.0, minusDMSum = 0.0
        var dxValues: [Double] = []

        func dm(_ i: Int) -> (plus: Double, minus: Double) {
            let up = candles[i].high - candles[i - 1].high
            let down = candles[i - 1].low - candles[i].low
            let plus = (up > down && up > 0) ? up : 0
            let minus = (down > up && down > 0) ? down : 0
            return (plus, minus)
        }
        func dx() -> Double {
            guard trSum > 0 else { return 0 }
            let plusDI = 100 * plusDMSum / trSum
            let minusDI = 100 * minusDMSum / trSum
            let denom = plusDI + minusDI
            guard denom > 0 else { return 0 }
            return 100 * abs(plusDI - minusDI) / denom
        }

        for i in 1...period {
            trSum += trueRange(candles, i)
            let d = dm(i); plusDMSum += d.plus; minusDMSum += d.minus
        }
        dxValues.append(dx())
        for i in (period + 1)..<candles.count {
            let d = dm(i)
            trSum = trSum - trSum / Double(period) + trueRange(candles, i)
            plusDMSum = plusDMSum - plusDMSum / Double(period) + d.plus
            minusDMSum = minusDMSum - minusDMSum / Double(period) + d.minus
            dxValues.append(dx())
        }
        guard dxValues.count >= period else { return dxValues.last ?? 0 }
        var value = dxValues.prefix(period).reduce(0, +) / Double(period)
        for v in dxValues.dropFirst(period) {
            value = (value * Double(period - 1) + v) / Double(period)
        }
        return value
    }

    private static func trueRange(_ candles: [Candle], _ i: Int) -> Double {
        let c = candles[i], prev = candles[i - 1]
        return max(c.high - c.low, abs(c.high - prev.close), abs(c.low - prev.close))
    }

    static func format(_ v: Double) -> String { String(format: "%.2f", v) }
}
