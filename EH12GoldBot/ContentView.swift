import SwiftUI
import UserNotifications
import UIKit

func fmt(_ v: Double) -> String { String(format: "%.2f", v) }
func fmtUSD(_ v: Double) -> String {
    let sign = v < 0 ? "-" : ""
    return "\(sign)$" + String(format: "%.2f", abs(v))
}
func fmtSignedUSD(_ v: Double) -> String { (v >= 0 ? "+" : "") + fmtUSD(v) }

// MARK: - Notifications (local only, opt-in from Settings)

enum NotificationManager {
    static func requestAuthorization() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        } catch { return false }
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

// MARK: - App state

@MainActor
final class AppState: ObservableObject {
    @Published var candles: [Candle] = []
    @Published var analysis: Analysis?
    @Published var trades: [PaperTrade] = [] { didSet { saveTrades() } }
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var lastUpdated: Date?
    @Published var toast: String?

    @Published var timeframe: Timeframe {
        didSet { UserDefaults.standard.set(timeframe.rawValue, forKey: "eh12.timeframe") }
    }
    /// Percent of paper balance risked per trade — drives the lot calculation.
    @Published var riskPercent: Double {
        didSet { UserDefaults.standard.set(riskPercent, forKey: "eh12.riskPercent") }
    }
    @Published var startingBalance: Double {
        didSet { UserDefaults.standard.set(startingBalance, forKey: "eh12.startingBalance") }
    }
    @Published var notificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "eh12.notifications") }
    }
    /// 0 = manual only.
    @Published var autoRefreshSeconds: Int {
        didSet { UserDefaults.standard.set(autoRefreshSeconds, forKey: "eh12.autoRefresh") }
    }

    private var livePrice: Double?
    private var previousClose: Double?
    private var refreshGeneration = 0
    private var lastNotifiedDirection: TradeDirection?

    init() {
        let defaults = UserDefaults.standard
        timeframe = Timeframe(rawValue: defaults.string(forKey: "eh12.timeframe") ?? "") ?? .m15
        let savedRisk = defaults.double(forKey: "eh12.riskPercent")
        riskPercent = savedRisk > 0 ? min(max(savedRisk, 0.1), 10) : 1.0
        let savedBalance = defaults.double(forKey: "eh12.startingBalance")
        startingBalance = savedBalance > 0 ? savedBalance : 10_000
        notificationsEnabled = defaults.bool(forKey: "eh12.notifications")
        autoRefreshSeconds = defaults.object(forKey: "eh12.autoRefresh") as? Int ?? 60
        if let data = defaults.data(forKey: "eh12.paperTrades"),
           let saved = try? JSONDecoder().decode([PaperTrade].self, from: data) {
            trades = saved
        }
    }

    // MARK: Derived market values

    var price: Double { livePrice ?? candles.last?.close ?? 0 }
    var changePercent: Double {
        let base = previousClose ?? candles.first?.close ?? 0
        guard base != 0, price > 0 else { return 0 }
        return (price - base) / base * 100
    }
    var changeLabel: String { previousClose != nil ? "مقابل إغلاق أمس" : "ضمن فترة الشارت" }
    var sessionHigh: Double { candles.suffix(96).map(\.high).max() ?? 0 }
    var sessionLow: Double { candles.suffix(96).map(\.low).min() ?? 0 }

    // MARK: Derived account values (balance persists via saved trades + starting balance)

    var openTrades: [PaperTrade] { trades.filter(\.isOpen) }
    var closedTrades: [PaperTrade] { trades.filter { !$0.isOpen } }
    var realisedUSD: Double { closedTrades.reduce(0) { $0 + $1.profitUSD(currentPrice: price) } }
    var floatingUSD: Double { price > 0 ? openTrades.reduce(0) { $0 + $1.profitUSD(currentPrice: price) } : 0 }
    var balance: Double { startingBalance + realisedUSD }
    var equity: Double { balance + floatingUSD }
    var winRate: Double? {
        guard !closedTrades.isEmpty else { return nil }
        let wins = closedTrades.filter { $0.profitUSD(currentPrice: price) > 0 }.count
        return Double(wins) / Double(closedTrades.count) * 100
    }

    /// Lot size from the risk % setting: risk$ ÷ (stop distance × 100 oz).
    /// Floored to 0.01 steps; flags when even the minimum lot risks more than chosen.
    func lotSuggestion(for a: Analysis) -> (lot: Double, riskUSD: Double, exceedsRisk: Bool) {
        let riskUSD = max(balance, 0) * riskPercent / 100
        let distance = abs(a.entry - a.stopLoss)
        guard distance > 0, riskUSD > 0 else { return (0.01, riskUSD, true) }
        let raw = riskUSD / (distance * 100)
        let floored = (raw * 100).rounded(.down) / 100
        if floored < 0.01 { return (0.01, riskUSD, true) }
        return (min(floored, 50), riskUSD, false)
    }

    // MARK: Refresh

    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        isLoading = true
        do {
            let quote = try await GoldService.fetch(timeframe: timeframe)
            guard generation == refreshGeneration else { return } // a newer refresh won
            candles = quote.candles
            livePrice = quote.livePrice
            previousClose = quote.previousClose
            analysis = AnalysisEngine.analyze(candles: quote.candles, livePrice: quote.livePrice)
            lastUpdated = Date()
            errorMessage = nil
            settlePaperTrades()
            notifyOnSignalChange()
        } catch {
            guard generation == refreshGeneration else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "حدث خطأ غير متوقع."
        }
        if generation == refreshGeneration { isLoading = false }
    }

    private func notifyOnSignalChange() {
        guard notificationsEnabled, let a = analysis, a.direction != .wait,
              a.direction != lastNotifiedDirection else {
            if analysis?.direction == .wait { lastNotifiedDirection = nil }
            return
        }
        lastNotifiedDirection = a.direction
        NotificationManager.notify(
            title: "إشارة \(a.direction.rawValue) — EH12",
            body: "الذهب \(fmt(a.entry)) • وقف \(fmt(a.stopLoss)) • هدف \(fmt(a.takeProfit)) • ثقة \(a.confidence)%")
    }

    // MARK: Paper trades

    @discardableResult
    func openPaperTrade() -> String {
        guard let a = analysis, a.direction != .wait else {
            return "لا توجد إشارة واضحة الآن — لم تُفتح أي صفقة."
        }
        let suggestion = lotSuggestion(for: a)
        let trade = PaperTrade(id: UUID(), direction: a.direction, entry: price > 0 ? price : a.entry,
                               stopLoss: a.stopLoss, takeProfit: a.takeProfit, openedAt: Date(),
                               lot: suggestion.lot, riskUSD: suggestion.riskUSD)
        trades.insert(trade, at: 0)
        return "فُتحت صفقة ورقية \(a.direction.rawValue) بلوت \(String(format: "%.2f", suggestion.lot)) عند \(fmt(trade.entry))."
    }

    func closePaperTrade(_ trade: PaperTrade) {
        guard price > 0, let idx = trades.firstIndex(where: { $0.id == trade.id }),
              trades[idx].isOpen else { return }
        trades[idx].closedAt = Date()
        trades[idx].closePrice = price
        trades[idx].closeReason = "يدوي"
        showToast("أُغلقت الصفقة: \(fmtSignedUSD(trades[idx].profitUSD(currentPrice: price)))")
    }

    func closeAllOpenTrades() {
        guard price > 0, !openTrades.isEmpty else { return }
        for i in trades.indices where trades[i].isOpen {
            trades[i].closedAt = Date()
            trades[i].closePrice = price
            trades[i].closeReason = "يدوي"
        }
        showToast("أُغلقت كل الصفقات المفتوحة عند \(fmt(price)).")
    }

    func deleteTrade(_ trade: PaperTrade) {
        trades.removeAll { $0.id == trade.id }
        showToast("حُذفت الصفقة من السجل.")
    }

    func clearClosedHistory() {
        trades.removeAll { !$0.isOpen }
        showToast("مُسح سجل الصفقات المغلقة.")
    }

    func resetAccount(startingBalance newBalance: Double) {
        startingBalance = newBalance
        trades = []
        showToast("أُعيد تعيين الحساب الورقي إلى \(fmtUSD(newBalance)).")
    }

    private func settlePaperTrades() {
        guard price > 0 else { return }
        for i in trades.indices where trades[i].isOpen {
            let t = trades[i]
            let hitStop = t.direction == .buy ? price <= t.stopLoss : price >= t.stopLoss
            let hitTarget = t.direction == .buy ? price >= t.takeProfit : price <= t.takeProfit
            guard hitStop || hitTarget else { continue }
            trades[i].closedAt = Date()
            trades[i].closePrice = hitStop ? t.stopLoss : t.takeProfit
            trades[i].closeReason = hitStop ? "وقف الخسارة" : "تحقيق الهدف"
            let result = trades[i].profitUSD(currentPrice: price)
            showToast("أُغلقت صفقة \(t.direction.rawValue) (\(trades[i].closeReason ?? "")): \(fmtSignedUSD(result))")
            if notificationsEnabled {
                NotificationManager.notify(
                    title: "أُغلقت صفقة ورقية — \(trades[i].closeReason ?? "")",
                    body: "\(t.direction.rawValue) من \(fmt(t.entry)) إلى \(fmt(trades[i].closePrice ?? price)) • \(fmtSignedUSD(result))")
            }
        }
    }

    private func saveTrades() {
        if let data = try? JSONEncoder().encode(trades) {
            UserDefaults.standard.set(data, forKey: "eh12.paperTrades")
        }
    }

    func showToast(_ message: String) {
        withAnimation(EH.silk(0.5)) { toast = message }
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if toast == message { withAnimation(EH.silk(0.5)) { toast = nil } }
        }
    }

    var marketContext: String {
        guard let a = analysis else { return "لا توجد بيانات بعد." }
        return "السعر \(fmt(price))، الاتجاه المقترح \(a.direction.rawValue)، الدخول \(fmt(a.entry))، الوقف \(fmt(a.stopLoss))، الهدف \(fmt(a.takeProfit))، RSI \(Int(a.rsi))، ADX \(Int(a.adx))، ATR \(fmt(a.atr))، EMA20 \(fmt(a.ema20))، EMA50 \(fmt(a.ema50))، EMA200 \(fmt(a.ema200))، الدعم \(fmt(a.support))، المقاومة \(fmt(a.resistance))، الفريم \(timeframe.label)، رصيد الحساب الورقي \(fmtUSD(balance))، المخاطرة \(fmt(riskPercent))% لكل صفقة."
    }
}

// MARK: - Root + custom tab bar

enum AppTab: Int, CaseIterable {
    case home, trades, assistant, settings
    var title: String {
        switch self {
        case .home: return "الرئيسية"
        case .trades: return "صفقاتي"
        case .assistant: return "المساعد"
        case .settings: return "الإعدادات"
        }
    }
    var icon: String {
        switch self {
        case .home: return "chart.line.uptrend.xyaxis"
        case .trades: return "list.bullet.rectangle"
        case .assistant: return "sparkles"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @StateObject private var state = AppState()
    @State private var tab: AppTab = .home

    var body: some View {
        ZStack(alignment: .bottom) {
            EHBackground()
            // All tabs stay alive so chat/scroll state survives switching.
            ZStack {
                HomeView(state: state, tab: $tab).opacity(tab == .home ? 1 : 0)
                    .allowsHitTesting(tab == .home)
                TradesView(state: state, tab: $tab).opacity(tab == .trades ? 1 : 0)
                    .allowsHitTesting(tab == .trades)
                AssistantView(state: state, tab: $tab).opacity(tab == .assistant ? 1 : 0)
                    .allowsHitTesting(tab == .assistant)
                SettingsView(state: state).opacity(tab == .settings ? 1 : 0)
                    .allowsHitTesting(tab == .settings)
            }
            .animation(EH.silk(0.55), value: tab)

            VStack(spacing: 10) {
                if let toast = state.toast {
                    Text(toast)
                        .font(EHFont.body(13, weight: .medium))
                        .foregroundStyle(EH.bone)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(EH.graphite.opacity(0.92), in: Capsule())
                        .overlay(Capsule().strokeBorder(EH.gold.opacity(0.45), lineWidth: 1))
                        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
                        .padding(.horizontal, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                tabBar
            }
            .padding(.bottom, 10)
        }
        .task(id: state.autoRefreshSeconds) {
            await state.refresh()
            guard state.autoRefreshSeconds > 0 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(state.autoRefreshSeconds) * 1_000_000_000)
                if Task.isCancelled { break }
                await state.refresh()
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases, id: \.rawValue) { item in
                Button {
                    withAnimation(EH.silk(0.55)) { tab = item }
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: item.icon)
                                .font(.system(size: 19, weight: tab == item ? .semibold : .regular))
                            if item == .trades && !state.openTrades.isEmpty {
                                Text("\(state.openTrades.count)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(EH.ink)
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(EH.ember, in: Capsule())
                                    .offset(x: 12, y: -6)
                            }
                        }
                        Text(item.title).font(EHFont.body(11, weight: tab == item ? .semibold : .regular))
                    }
                    .foregroundStyle(tab == item ? EH.ink : EH.mist)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        tab == item ? AnyShapeStyle(EH.goldGradient) : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background(EH.graphite.opacity(0.55), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(EH.gold.opacity(0.3), lineWidth: 1))
        .shadow(color: .black.opacity(0.6), radius: 20, y: 10)
        .padding(.horizontal, 16)
    }
}

// MARK: - Home

struct HomeView: View {
    @ObservedObject var state: AppState
    @Binding var tab: AppTab
    @State private var confirmOpen = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 18) {
                hero
                priceCard.reveal(delay: 0.08)
                timeframeRow.reveal(delay: 0.14)
                chartCard.reveal(delay: 0.2)
                if let error = state.errorMessage { errorBanner(error).reveal() }
                if let a = state.analysis {
                    analysisCard(a).reveal(delay: 0.26)
                } else if state.isLoading {
                    loadingCard.reveal(delay: 0.26)
                }
                disclaimer.reveal(delay: 0.32)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 118)
        }
        .coordinateSpace(name: "homeScroll")
        .refreshable { await state.refresh() }
    }

    // Parallax hero — drifts slower than the scroll, fades as it leaves.
    private var hero: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .named("homeScroll")).minY
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Rectangle().fill(EH.goldGradient).frame(width: 30, height: 1)
                    Text("GOLD ATELIER")
                        .font(EHFont.eyebrow(11)).tracking(4)
                        .foregroundStyle(EH.mist)
                    Rectangle().fill(EH.goldGradient).frame(width: 30, height: 1)
                }
                Text("EH12")
                    .font(EHFont.displayBold(64))
                    .foregroundStyle(EH.goldGradient)
                    .shadow(color: EH.goldDeep.opacity(0.35), radius: 18, y: 6)
                Text("Gold, composed.")
                    .font(EHFont.displayItalic(19))
                    .foregroundStyle(EH.bone.opacity(0.9))
                Text("تحليل الذهب XAU/USD — إشارة ووقف وهدف، بلا وعود")
                    .font(EHFont.arabicDisplay(15))
                    .foregroundStyle(EH.mist)
            }
            .frame(maxWidth: .infinity)
            .offset(y: minY > 0 ? -minY * 0.35 : -minY * 0.45)
            .opacity(minY < 0 ? max(0.25, 1 + minY / 260) : 1)
        }
        .frame(height: 196)
        .padding(.top, 18)
    }

    private var priceCard: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("XAU / USD")
                        .font(EHFont.eyebrow(11)).tracking(3)
                        .foregroundStyle(EH.mist)
                    Text("الذهب مقابل الدولار")
                        .font(EHFont.arabicDisplay(14)).foregroundStyle(EH.mist)
                }
                Spacer()
                Button {
                    Task { await state.refresh() }
                } label: {
                    Group {
                        if state.isLoading {
                            ProgressView().tint(EH.gold)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(EH.gold)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .background(EH.graphite.opacity(0.6), in: Circle())
                    .overlay(Circle().strokeBorder(EH.gold.opacity(0.35), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(state.isLoading)
                .accessibilityLabel("تحديث السعر")
            }
            Text(state.price > 0 ? fmt(state.price) : "— — —")
                .font(EHFont.display(52))
                .foregroundStyle(EH.bone)
                .contentTransition(.numericText())
                .animation(EH.silk(0.6), value: state.price)
            HStack(spacing: 8) {
                let up = state.changePercent >= 0
                HStack(spacing: 4) {
                    Image(systemName: up ? "arrow.up.left" : "arrow.down.left")
                        .font(.system(size: 10, weight: .bold))
                    Text(String(format: "%+.2f%%", state.changePercent))
                        .font(EHFont.numeral(13, weight: .bold))
                }
                .foregroundStyle(up ? EH.ink : EH.bone)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(up ? AnyShapeStyle(EH.goldGradient) : AnyShapeStyle(EH.ember.opacity(0.85)),
                            in: Capsule())
                Text(state.changeLabel).font(EHFont.body(12)).foregroundStyle(EH.mist)
                Spacer()
                if let updated = state.lastUpdated {
                    Text("حُدّث \(updated.formatted(date: .omitted, time: .standard))")
                        .font(EHFont.body(11)).foregroundStyle(EH.mist)
                }
            }
            GoldHairline()
            HStack {
                miniStat("أعلى الفترة", state.sessionHigh > 0 ? fmt(state.sessionHigh) : "—")
                Spacer()
                miniStat("أدنى الفترة", state.sessionLow > 0 ? fmt(state.sessionLow) : "—")
                Spacer()
                miniStat("الرصيد الورقي", fmtUSD(state.balance))
            }
        }
        .padding(20)
        .premiumCard(highlighted: true)
    }

    private func miniStat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(EHFont.body(11)).foregroundStyle(EH.mist)
            Text(value).font(EHFont.numeral(14)).foregroundStyle(EH.bone)
        }
    }

    private var timeframeRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Timeframe.allCases) { tf in
                    Pill(title: tf.label, selected: state.timeframe == tf) {
                        guard state.timeframe != tf else { return }
                        state.timeframe = tf
                        Task { await state.refresh() }
                    }
                }
            }
            .padding(.horizontal, 2).padding(.vertical, 2)
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionEyebrow(arabic: "الشارت", latin: state.timeframe.shortLabel)
            }
            CandleChart(candles: state.candles, analysis: state.analysis, livePrice: state.price)
                .frame(height: 300)
            Text("المس الشارت واسحب لفحص أي شمعة • الخط الذهبي EMA20 والباهت EMA50")
                .font(EHFont.body(11)).foregroundStyle(EH.mist)
        }
        .padding(16)
        .premiumCard()
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(EH.ember)
            Text(error).font(EHFont.body(13)).foregroundStyle(EH.bone)
            Spacer()
            Button("إعادة المحاولة") { Task { await state.refresh() } }
                .buttonStyle(GhostButtonStyle(tint: EH.ember))
        }
        .padding(14)
        .premiumCard(cornerRadius: 16)
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView().tint(EH.gold)
            Text("جارٍ جلب الشموع وتحليلها…")
                .font(EHFont.arabicDisplay(16)).foregroundStyle(EH.bone)
            Spacer()
        }
        .padding(18)
        .premiumCard()
    }

    private func analysisCard(_ a: Analysis) -> some View {
        let suggestion = state.lotSuggestion(for: a)
        let directionColor: Color = a.direction == .buy ? EH.gold : (a.direction == .sell ? EH.ember : EH.mist)
        let directionLatin = a.direction == .buy ? "Buy" : (a.direction == .sell ? "Sell" : "Wait")
        return VStack(alignment: .leading, spacing: 16) {
            SectionEyebrow(arabic: "الإشارة", latin: "the signal")
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(a.direction.rawValue)
                    .font(EHFont.arabicDisplayBold(40))
                    .foregroundStyle(directionColor)
                Text(directionLatin)
                    .font(EHFont.displayItalic(22))
                    .foregroundStyle(EH.bone.opacity(0.75))
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("الثقة").font(EHFont.body(11)).foregroundStyle(EH.mist)
                    Text("\(a.confidence)%")
                        .font(EHFont.display(26)).foregroundStyle(EH.bone)
                }
            }
            // Confidence bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(EH.graphite.opacity(0.8))
                    Capsule().fill(EH.goldGradient)
                        .frame(width: geo.size.width * CGFloat(a.confidence) / 100)
                }
            }
            .frame(height: 5)
            .animation(EH.silk(0.9), value: a.confidence)

            HStack(spacing: 10) {
                levelBox("الدخول", a.entry, EH.bone)
                levelBox("وقف الخسارة", a.stopLoss, EH.ember)
                levelBox("الهدف", a.takeProfit, EH.gold)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                indicatorChip("RSI", "\(Int(a.rsi))")
                indicatorChip("ADX", "\(Int(a.adx))")
                indicatorChip("ATR", fmt(a.atr))
                indicatorChip("العائد/المخاطرة", String(format: "%.1fR", a.rewardRisk))
            }

            GoldHairline()
            VStack(alignment: .leading, spacing: 7) {
                ForEach(a.reasons, id: \.self) { reason in
                    HStack(alignment: .top, spacing: 8) {
                        Rectangle().fill(EH.goldGradient).frame(width: 14, height: 1)
                            .padding(.top, 8)
                        Text(reason).font(EHFont.body(13)).foregroundStyle(EH.bone.opacity(0.85))
                    }
                }
            }

            if a.direction != .wait {
                GoldHairline()
                HStack(spacing: 10) {
                    miniStat("المخاطرة", "\(fmt(state.riskPercent))% • \(fmtUSD(suggestion.riskUSD))")
                    Spacer()
                    miniStat("اللوت المقترح", String(format: "%.2f", suggestion.lot))
                    Spacer()
                    miniStat("الربح عند الهدف",
                             fmtUSD(abs(a.takeProfit - a.entry) * 100 * suggestion.lot))
                }
                if suggestion.exceedsRisk {
                    Text("تنبيه: حتى أصغر لوت (0.01) يخاطر بأكثر من نسبتك المختارة عند هذا الوقف. كبّر الرصيد الورقي أو ارفع نسبة المخاطرة من الإعدادات.")
                        .font(EHFont.body(12)).foregroundStyle(EH.ember)
                }
            }

            Button {
                confirmOpen = true
            } label: {
                Text(a.direction == .wait ? "لا إشارة واضحة — الانتظار قرار أيضاً"
                                          : "افتح صفقة ورقية \(a.direction.rawValue)")
            }
            .buttonStyle(GoldButtonStyle(enabled: a.direction != .wait))
            .disabled(a.direction == .wait)
            .confirmationDialog("تأكيد الصفقة الورقية", isPresented: $confirmOpen, titleVisibility: .visible) {
                Button("افتح \(a.direction.rawValue) بلوت \(String(format: "%.2f", suggestion.lot))") {
                    state.showToast(state.openPaperTrade())
                }
                Button("إلغاء", role: .cancel) {}
            } message: {
                Text("دخول \(fmt(state.price)) • وقف \(fmt(a.stopLoss)) • هدف \(fmt(a.takeProfit)) • مخاطرة \(fmtUSD(suggestion.riskUSD)) من رصيدك الورقي. تنفيذ تجريبي فقط، بلا مال حقيقي.")
            }
            if !state.openTrades.isEmpty {
                Button {
                    withAnimation(EH.silk(0.55)) { tab = .trades }
                } label: {
                    Text("عندك \(state.openTrades.count) صفقة مفتوحة — اعرضها")
                }
                .buttonStyle(GhostButtonStyle())
                .frame(maxWidth: .infinity)
            }
        }
        .padding(20)
        .premiumCard(highlighted: a.direction != .wait)
    }

    private func levelBox(_ title: String, _ value: Double, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title).font(EHFont.body(11)).foregroundStyle(EH.mist)
            Text(fmt(value)).font(EHFont.numeral(16, weight: .bold)).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(EH.ink.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(color.opacity(0.3), lineWidth: 1))
    }

    private func indicatorChip(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(title).font(EHFont.eyebrow(10)).tracking(1).foregroundStyle(EH.mist)
            Text(value).font(EHFont.numeral(14, weight: .bold)).foregroundStyle(EH.bone)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 9)
        .background(EH.graphite.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(EH.gold.opacity(0.16), lineWidth: 1))
    }

    private var disclaimer: some View {
        VStack(spacing: 8) {
            GoldHairline()
            Text("التحليل مؤشرات فنية فوق شموع حقيقية (GC=F)، والتنفيذ داخل التطبيق ورقي تجريبي فقط. لا أرباح مضمونة، والتداول الحقيقي على MT5 يحتاج جسر تنفيذ وحسابك الخاص.")
                .font(EHFont.body(11)).foregroundStyle(EH.mist)
                .multilineTextAlignment(.center)
            Text("EH12")
                .font(EHFont.displayItalic(15)).foregroundStyle(EH.gold.opacity(0.7))
        }
        .padding(.top, 4)
    }
}

// MARK: - Chart (candles / line, EMA overlays, levels, drag crosshair)

struct CandleChart: View {
    let candles: [Candle]
    let analysis: Analysis?
    let livePrice: Double
    @State private var lineMode = false
    @State private var selectedIndex: Int?

    private var visible: [Candle] { Array(candles.suffix(60)) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if let idx = selectedIndex, visible.indices.contains(idx) {
                    let c = visible[idx]
                    Text("\(c.date.formatted(date: .abbreviated, time: .shortened))  O \(fmt(c.open))  H \(fmt(c.high))  L \(fmt(c.low))  C \(fmt(c.close))")
                        .font(EHFont.numeral(11, weight: .medium))
                        .foregroundStyle(c.isUp ? EH.gold : EH.ember)
                        .lineLimit(1).minimumScaleFactor(0.75)
                } else {
                    Text(lineMode ? "خط الإغلاق" : "شموع")
                        .font(EHFont.body(11)).foregroundStyle(EH.mist)
                }
                Spacer()
                Button {
                    withAnimation(EH.silk(0.45)) { lineMode = false }
                } label: {
                    Image(systemName: "chart.bar.fill")
                        .foregroundStyle(lineMode ? EH.mist : EH.gold)
                }
                .buttonStyle(.plain).accessibilityLabel("عرض الشموع")
                Button {
                    withAnimation(EH.silk(0.45)) { lineMode = true }
                } label: {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .foregroundStyle(lineMode ? EH.gold : EH.mist)
                }
                .buttonStyle(.plain).accessibilityLabel("عرض الخط")
            }
            GeometryReader { geo in
                Canvas { context, size in draw(context, size: size) }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard !visible.isEmpty, geo.size.width > 0 else { return }
                                let step = geo.size.width / CGFloat(visible.count)
                                let idx = Int(value.location.x / step)
                                selectedIndex = min(max(idx, 0), visible.count - 1)
                            }
                            .onEnded { _ in
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                                    withAnimation(EH.silk(0.4)) { selectedIndex = nil }
                                }
                            })
            }
        }
    }

    private func draw(_ context: GraphicsContext, size: CGSize) {
        let data = visible
        guard data.count > 1 else {
            context.draw(Text("جارٍ تحميل الشارت…").font(EHFont.arabicDisplay(16))
                            .foregroundColor(EH.mist),
                         at: CGPoint(x: size.width / 2, y: size.height / 2))
            return
        }
        var minP = data.map(\.low).min() ?? 0
        var maxP = data.map(\.high).max() ?? 1
        if let a = analysis, a.direction != .wait {
            minP = min(minP, a.stopLoss, a.takeProfit)
            maxP = max(maxP, a.stopLoss, a.takeProfit)
        }
        let pad = max((maxP - minP) * 0.09, 1)
        minP -= pad; maxP += pad
        func y(_ price: Double) -> CGFloat {
            size.height - CGFloat((price - minP) / (maxP - minP)) * size.height
        }
        let step = size.width / CGFloat(data.count)
        func x(_ i: Int) -> CGFloat { step * CGFloat(i) + step / 2 }

        // Hairline grid + price labels
        for i in 0...4 {
            let gy = size.height * CGFloat(i) / 4
            var line = Path(); line.move(to: CGPoint(x: 0, y: gy))
            line.addLine(to: CGPoint(x: size.width, y: gy))
            context.stroke(line, with: .color(EH.mist.opacity(0.12)), lineWidth: 1)
            let priceAtLine = maxP - (maxP - minP) * Double(i) / 4
            context.draw(Text(fmt(priceAtLine)).font(.system(size: 9).monospacedDigit())
                            .foregroundColor(EH.mist.opacity(0.8)),
                         at: CGPoint(x: size.width - 30, y: max(gy - 7, 7)))
        }

        if lineMode {
            var area = Path()
            area.move(to: CGPoint(x: x(0), y: size.height))
            for (i, c) in data.enumerated() { area.addLine(to: CGPoint(x: x(i), y: y(c.close))) }
            area.addLine(to: CGPoint(x: x(data.count - 1), y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(
                Gradient(colors: [EH.gold.opacity(0.32), EH.gold.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
            var line = Path()
            for (i, c) in data.enumerated() {
                let point = CGPoint(x: x(i), y: y(c.close))
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(EH.gold), lineWidth: 2)
        } else {
            let bodyW = max(step * 0.62, 2)
            for (i, c) in data.enumerated() {
                let color = c.isUp ? EH.gold : EH.ember
                var wick = Path()
                wick.move(to: CGPoint(x: x(i), y: y(c.high)))
                wick.addLine(to: CGPoint(x: x(i), y: y(c.low)))
                context.stroke(wick, with: .color(color.opacity(0.75)), lineWidth: 1)
                let top = y(max(c.open, c.close)), bottom = y(min(c.open, c.close))
                let rect = CGRect(x: x(i) - bodyW / 2, y: top,
                                  width: bodyW, height: max(bottom - top, 1.5))
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
            }
        }

        // EMA overlays (computed on the full series, drawn on the visible window)
        let closes = candles.map(\.close)
        drawEMA(context, series: AnalysisEngine.emaSeries(closes, period: 20),
                visibleCount: data.count, x: x, y: y, color: EH.gold.opacity(0.9), width: 1.4)
        drawEMA(context, series: AnalysisEngine.emaSeries(closes, period: 50),
                visibleCount: data.count, x: x, y: y, color: EH.bone.opacity(0.4), width: 1.1)

        // Signal levels
        if let a = analysis, a.direction != .wait {
            drawLevel(context, size: size, y: y(a.entry), color: EH.bone, label: "دخول \(fmt(a.entry))")
            drawLevel(context, size: size, y: y(a.stopLoss), color: EH.ember, label: "وقف \(fmt(a.stopLoss))")
            drawLevel(context, size: size, y: y(a.takeProfit), color: EH.gold, label: "هدف \(fmt(a.takeProfit))")
        }
        // Live price
        if livePrice > 0 {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(livePrice)))
            line.addLine(to: CGPoint(x: size.width, y: y(livePrice)))
            context.stroke(line, with: .color(EH.gold.opacity(0.55)),
                           style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
        }
        // Crosshair
        if let idx = selectedIndex, data.indices.contains(idx) {
            let c = data[idx]
            var vLine = Path()
            vLine.move(to: CGPoint(x: x(idx), y: 0))
            vLine.addLine(to: CGPoint(x: x(idx), y: size.height))
            context.stroke(vLine, with: .color(EH.bone.opacity(0.35)), lineWidth: 1)
            let dot = CGRect(x: x(idx) - 4, y: y(c.close) - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: dot), with: .color(EH.bone))
            context.stroke(Path(ellipseIn: dot), with: .color(EH.goldDeep), lineWidth: 1.5)
        }
    }

    private func drawEMA(_ context: GraphicsContext, series: [Double], visibleCount: Int,
                         x: (Int) -> CGFloat, y: (Double) -> CGFloat, color: Color, width: CGFloat) {
        let tail = Array(series.suffix(visibleCount))
        guard tail.count > 1 else { return }
        var path = Path()
        for (i, value) in tail.enumerated() {
            let point = CGPoint(x: x(i), y: y(value))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    private func drawLevel(_ context: GraphicsContext, size: CGSize, y: CGFloat,
                           color: Color, label: String) {
        var line = Path()
        line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
        context.stroke(line, with: .color(color.opacity(0.7)),
                       style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        context.draw(Text(label).font(.system(size: 10, weight: .semibold)).foregroundColor(color),
                     at: CGPoint(x: 46, y: max(y - 9, 8)))
    }
}

// MARK: - Paper trades

struct TradesView: View {
    @ObservedObject var state: AppState
    @Binding var tab: AppTab
    @State private var filter: TradeFilter = .all
    @State private var confirmCloseAll = false
    @State private var confirmClearHistory = false

    enum TradeFilter: String, CaseIterable {
        case all = "الكل", open = "مفتوحة", closed = "مغلقة"
    }

    private var shown: [PaperTrade] {
        switch filter {
        case .all: return state.trades
        case .open: return state.openTrades
        case .closed: return state.closedTrades
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 16) {
                header.reveal()
                summaryCard.reveal(delay: 0.08)
                HStack(spacing: 8) {
                    ForEach(TradeFilter.allCases, id: \.rawValue) { item in
                        Pill(title: item.rawValue, selected: filter == item) {
                            withAnimation(EH.silk(0.45)) { filter = item }
                        }
                    }
                    Spacer()
                    if !state.openTrades.isEmpty {
                        Button("إغلاق الكل") { confirmCloseAll = true }
                            .buttonStyle(GhostButtonStyle(tint: EH.ember))
                    }
                }
                .reveal(delay: 0.14)

                if shown.isEmpty {
                    emptyState.reveal(delay: 0.2)
                } else {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, trade in
                        tradeCard(trade).reveal(delay: min(0.2 + Double(index) * 0.05, 0.55))
                    }
                }

                if !state.closedTrades.isEmpty {
                    Button("مسح سجل الصفقات المغلقة", role: .destructive) {
                        confirmClearHistory = true
                    }
                    .font(EHFont.body(13)).foregroundStyle(EH.ember)
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 118)
        }
        .refreshable { await state.refresh() }
        .confirmationDialog("إغلاق كل الصفقات المفتوحة؟", isPresented: $confirmCloseAll,
                            titleVisibility: .visible) {
            Button("أغلق الكل عند \(fmt(state.price))", role: .destructive) {
                state.closeAllOpenTrades()
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("ستُغلق \(state.openTrades.count) صفقة بالسعر الحالي ويُحتسب ناتجها في الرصيد الورقي.")
        }
        .confirmationDialog("مسح سجل الصفقات المغلقة؟", isPresented: $confirmClearHistory,
                            titleVisibility: .visible) {
            Button("امسح السجل", role: .destructive) { state.clearClosedHistory() }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("سيعود الرصيد الورقي إلى رأس المال الابتدائي \(fmtUSD(state.startingBalance)) لأن النتائج المحققة تُحسب من هذا السجل.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionEyebrow(arabic: "صفقاتي الورقية", latin: "the ledger")
            Text("حساب تجريبي — كل صفقة تُحفظ على جهازك وتُسوّى تلقائياً عند الوقف أو الهدف.")
                .font(EHFont.body(12)).foregroundStyle(EH.mist)
        }
    }

    private var summaryCard: some View {
        VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("الرصيد").font(EHFont.body(11)).foregroundStyle(EH.mist)
                    Text(fmtUSD(state.balance))
                        .font(EHFont.display(34)).foregroundStyle(EH.bone)
                        .contentTransition(.numericText())
                        .animation(EH.silk(0.6), value: state.balance)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("القيمة الحالية (Equity)").font(EHFont.body(11)).foregroundStyle(EH.mist)
                    Text(fmtUSD(state.equity))
                        .font(EHFont.numeral(18, weight: .bold))
                        .foregroundStyle(state.equity >= state.balance ? EH.gold : EH.ember)
                }
            }
            GoldHairline()
            HStack {
                summaryStat("عائم الآن", fmtSignedUSD(state.floatingUSD),
                            color: state.floatingUSD >= 0 ? EH.gold : EH.ember)
                Spacer()
                summaryStat("محقق", fmtSignedUSD(state.realisedUSD),
                            color: state.realisedUSD >= 0 ? EH.gold : EH.ember)
                Spacer()
                summaryStat("نسبة الفوز", state.winRate.map { "\(Int($0))%" } ?? "—", color: EH.bone)
                Spacer()
                summaryStat("مفتوحة / مغلقة",
                            "\(state.openTrades.count) / \(state.closedTrades.count)", color: EH.bone)
            }
            Button {
                Task { await state.refresh() }
            } label: {
                HStack(spacing: 6) {
                    if state.isLoading { ProgressView().tint(EH.gold) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text("تحديث الأسعار وتسوية الوقف/الهدف")
                }
            }
            .buttonStyle(GhostButtonStyle())
            .frame(maxWidth: .infinity)
            .disabled(state.isLoading)
        }
        .padding(20)
        .premiumCard(highlighted: true)
    }

    private func summaryStat(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(EHFont.body(11)).foregroundStyle(EH.mist)
            Text(value).font(EHFont.numeral(14, weight: .bold)).foregroundStyle(color)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("لا صفقات هنا بعد")
                .font(EHFont.arabicDisplayBold(22)).foregroundStyle(EH.bone)
            Text("The first trade is a decision.")
                .font(EHFont.displayItalic(15)).foregroundStyle(EH.gold.opacity(0.8))
            Text("افتح صفقة ورقية من تبويب الرئيسية بعد ظهور إشارة شراء أو بيع، وستظهر هنا مع نتيجتها لحظة بلحظة.")
                .font(EHFont.body(13)).foregroundStyle(EH.mist)
                .multilineTextAlignment(.center)
            Button("اذهب إلى الإشارة") {
                withAnimation(EH.silk(0.55)) { tab = .home }
            }
            .buttonStyle(GoldButtonStyle())
            .padding(.horizontal, 30)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .premiumCard()
    }

    private func tradeCard(_ trade: PaperTrade) -> some View {
        let points = trade.profitPoints(currentPrice: state.price)
        let usd = trade.profitUSD(currentPrice: state.price)
        let positive = usd >= 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(trade.direction.rawValue)
                    .font(EHFont.arabicDisplayBold(22))
                    .foregroundStyle(trade.direction == .buy ? EH.gold : EH.ember)
                Text("لوت \(String(format: "%.2f", trade.effectiveLot))")
                    .font(EHFont.numeral(12)).foregroundStyle(EH.mist)
                Spacer()
                Text(trade.isOpen ? "مفتوحة" : (trade.closeReason ?? "مغلقة"))
                    .font(EHFont.body(11, weight: .semibold))
                    .foregroundStyle(trade.isOpen ? EH.ink : EH.mist)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(trade.isOpen ? AnyShapeStyle(EH.goldGradient)
                                             : AnyShapeStyle(EH.graphite.opacity(0.7)),
                                in: Capsule())
            }
            HStack(spacing: 10) {
                tradeLevel("الدخول", trade.entry)
                tradeLevel("الوقف", trade.stopLoss)
                tradeLevel("الهدف", trade.takeProfit)
                tradeLevel(trade.isOpen ? "السعر الآن" : "الإغلاق",
                           trade.closePrice ?? state.price)
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fmtSignedUSD(usd))
                        .font(EHFont.numeral(19, weight: .bold))
                        .foregroundStyle(positive ? EH.gold : EH.ember)
                    Text(String(format: "%+.2f نقطة", points)
                         + (trade.realisedR.map { String(format: " • %+.2fR", $0) } ?? ""))
                        .font(EHFont.numeral(12)).foregroundStyle(EH.mist)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("فُتحت \(trade.openedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(EHFont.body(11)).foregroundStyle(EH.mist)
                    if let closedAt = trade.closedAt {
                        Text("أُغلقت \(closedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(EHFont.body(11)).foregroundStyle(EH.mist)
                    }
                }
            }
            HStack(spacing: 10) {
                if trade.isOpen {
                    Button("إغلاق الآن عند \(fmt(state.price))") {
                        state.closePaperTrade(trade)
                    }
                    .buttonStyle(GhostButtonStyle(tint: EH.ember))
                    .disabled(state.price <= 0)
                }
                Spacer()
                Button(role: .destructive) {
                    state.deleteTrade(trade)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(EH.mist)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("حذف الصفقة من السجل")
            }
        }
        .padding(18)
        .premiumCard(cornerRadius: 20, highlighted: trade.isOpen)
    }

    private func tradeLevel(_ title: String, _ value: Double) -> some View {
        VStack(spacing: 3) {
            Text(title).font(EHFont.body(10)).foregroundStyle(EH.mist)
            Text(fmt(value)).font(EHFont.numeral(13, weight: .semibold)).foregroundStyle(EH.bone)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .background(EH.ink.opacity(0.5), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(EH.gold.opacity(0.14), lineWidth: 1))
    }
}

// MARK: - AI assistant

struct AssistantView: View {
    @ObservedObject var state: AppState
    @Binding var tab: AppTab
    @AppStorage("eh12.aiProvider") private var providerRaw = AIProvider.gemini.rawValue
    @AppStorage("eh12.aiModel") private var model = ""
    @State private var messages: [ChatMessage] = [
        ChatMessage(isUser: false,
                    text: "أهلاً بك في مساعد EH12. اسألني عن الذهب وسأحلّل بناءً على بيانات الشارت الحالية. أحتاج مفتاح API الخاص بك من الإعدادات.")
    ]
    @State private var input = ""
    @State private var sending = false
    @State private var keyCheck = 0
    @FocusState private var inputFocused: Bool

    private var provider: AIProvider { AIProvider(rawValue: providerRaw) ?? .gemini }
    private var hasKey: Bool {
        _ = keyCheck // re-read Keychain whenever the tab reappears
        return KeychainStore.read(account: provider.keychainAccount) != nil
    }
    private var chosenModel: String { model.isEmpty ? provider.defaultModel : model }

    private let quickPrompts = [
        "حلّل الشارت الآن: الاتجاه والدخول والوقف والهدف",
        "أين الدعم والمقاومة؟ وهل السعر قريب منهما؟",
        "هل أدخل الآن أم أنتظر؟ ولماذا؟",
        "اشرح لي الإشارة الحالية ببساطة"
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            if !hasKey { noKeyBanner }
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 12) {
                        ForEach(messages) { message in
                            messageBubble(message).id(message.id)
                        }
                        if sending {
                            HStack(spacing: 8) {
                                ProgressView().tint(EH.gold)
                                Text("المساعد يفكّر…")
                                    .font(EHFont.arabicDisplay(15)).foregroundStyle(EH.mist)
                                Spacer()
                            }
                            .id("typing")
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 14)
                }
                .onChange(of: messages.count) { _ in scrollToEnd(proxy) }
                .onChange(of: sending) { _ in scrollToEnd(proxy) }
            }
            quickPromptRow
            composer
        }
        .padding(.bottom, 104)
        .onAppear { keyCheck += 1 }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(EH.silk(0.55)) {
            if sending { proxy.scrollTo("typing", anchor: .bottom) }
            else if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionEyebrow(arabic: "المساعد", latin: "the analyst")
                Spacer()
                Button {
                    messages = [ChatMessage(isUser: false, text: "بدأنا من جديد. اسألني عن الذهب متى شئت.")]
                } label: {
                    Image(systemName: "square.and.pencil").foregroundStyle(EH.gold)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("محادثة جديدة")
            }
            HStack(spacing: 8) {
                Text("\(provider.rawValue) • \(chosenModel)")
                    .font(EHFont.numeral(11, weight: .medium)).foregroundStyle(EH.mist)
                if state.price > 0 {
                    Text("الذهب \(fmt(state.price))")
                        .font(EHFont.numeral(11, weight: .semibold)).foregroundStyle(EH.gold)
                }
                Spacer()
                Button("تحديث البيانات") { Task { await state.refresh() } }
                    .font(EHFont.body(11, weight: .medium)).foregroundStyle(EH.gold)
                    .disabled(state.isLoading)
            }
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 10)
    }

    private var noKeyBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill").foregroundStyle(EH.gold)
            Text("لا يوجد مفتاح \(provider.rawValue) محفوظ بعد — المساعد يحتاج مفتاحك الخاص.")
                .font(EHFont.body(12)).foregroundStyle(EH.bone)
            Spacer()
            Button("الإعدادات") {
                withAnimation(EH.silk(0.55)) { tab = .settings }
            }
            .buttonStyle(GhostButtonStyle())
        }
        .padding(14)
        .premiumCard(cornerRadius: 16, highlighted: true)
        .padding(.horizontal, 20).padding(.bottom, 4)
    }

    private func messageBubble(_ message: ChatMessage) -> some View {
        HStack {
            if message.isUser { Spacer(minLength: 44) }
            VStack(alignment: message.isUser ? .trailing : .leading, spacing: 4) {
                Text(message.text)
                    .font(EHFont.body(14))
                    .foregroundStyle(message.isUser ? EH.ink : EH.bone)
                    .textSelection(.enabled)
                    .padding(.horizontal, 15).padding(.vertical, 11)
                    .background(
                        message.isUser ? AnyShapeStyle(EH.goldGradient)
                                       : AnyShapeStyle(EH.cardGradient),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(EH.gold.opacity(message.isUser ? 0.7 : 0.25), lineWidth: 1))
                Text(message.date.formatted(date: .omitted, time: .shortened))
                    .font(EHFont.body(10)).foregroundStyle(EH.mist)
            }
            .contextMenu {
                Button {
                    UIPasteboard.general.string = message.text
                    state.showToast("نُسخت الرسالة.")
                } label: {
                    Label("نسخ", systemImage: "doc.on.doc")
                }
            }
            if !message.isUser { Spacer(minLength: 44) }
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var quickPromptRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickPrompts, id: \.self) { prompt in
                    Pill(title: prompt, selected: false) {
                        Task { await send(prompt) }
                    }
                    .disabled(sending)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("اسأل عن الذهب…", text: $input, axis: .vertical)
                .font(EHFont.body(15))
                .foregroundStyle(EH.bone)
                .lineLimit(1...4)
                .focused($inputFocused)
                .padding(.horizontal, 15).padding(.vertical, 11)
                .background(EH.graphite.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(EH.gold.opacity(inputFocused ? 0.55 : 0.22), lineWidth: 1))
            Button {
                Task { await send(input) }
            } label: {
                Group {
                    if sending { ProgressView().tint(EH.ink) }
                    else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(EH.ink)
                    }
                }
                .frame(width: 44, height: 44)
                .background(EH.goldGradient, in: Circle())
                .overlay(Circle().strokeBorder(EH.gold.opacity(0.7), lineWidth: 1))
                .shadow(color: EH.goldDeep.opacity(0.35), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .disabled(sending || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending ? 0.45 : 1)
            .accessibilityLabel("إرسال")
        }
        .padding(.horizontal, 20).padding(.top, 4)
    }

    private func send(_ rawQuestion: String) async {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !sending else { return }
        input = ""
        inputFocused = false
        withAnimation(EH.silk(0.5)) {
            messages.append(ChatMessage(isUser: true, text: question))
        }
        sending = true
        defer { sending = false }
        // Refresh first so the assistant always reasons over current data.
        await state.refresh()
        let key = KeychainStore.read(account: provider.keychainAccount) ?? ""
        do {
            guard !key.isEmpty else { throw AIError.missingKey }
            let answer = try await AIService.ask(provider: provider, model: chosenModel,
                                                 apiKey: key, question: question,
                                                 marketContext: state.marketContext)
            withAnimation(EH.silk(0.5)) {
                messages.append(ChatMessage(isUser: false, text: answer))
            }
        } catch {
            withAnimation(EH.silk(0.5)) {
                messages.append(ChatMessage(
                    isUser: false,
                    text: (error as? LocalizedError)?.errorDescription ?? "تعذّر الحصول على رد."))
            }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var state: AppState
    @AppStorage("eh12.aiProvider") private var providerRaw = AIProvider.gemini.rawValue
    @AppStorage("eh12.aiModel") private var model = ""
    @Environment(\.openURL) private var openURL

    @State private var apiKey = ""
    @State private var keyNote: String?
    @State private var keyNoteIsError = false
    @State private var testing = false
    @State private var confirmDeleteKey = false
    @State private var confirmReset = false
    @State private var balanceText = ""
    @State private var notificationDenied = false
    /// Bumped after save/delete so the masked-key status re-reads the Keychain.
    @State private var keychainVersion = 0

    private var provider: AIProvider { AIProvider(rawValue: providerRaw) ?? .gemini }
    private var savedKeyPreview: String? {
        _ = keychainVersion
        return KeychainStore.maskedPreview(account: provider.keychainAccount)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    SectionEyebrow(arabic: "الإعدادات", latin: "the atelier")
                    Text("كل ما هنا يعمل فعلاً ويُحفظ على جهازك فقط.")
                        .font(EHFont.body(12)).foregroundStyle(EH.mist)
                }
                .reveal()

                aiCard.reveal(delay: 0.06)
                riskCard.reveal(delay: 0.12)
                accountCard.reveal(delay: 0.18)
                appCard.reveal(delay: 0.24)
                aboutCard.reveal(delay: 0.3)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 118)
        }
        .onAppear {
            balanceText = String(format: "%.0f", state.startingBalance)
            Task {
                notificationDenied = await NotificationManager.authorizationStatus() == .denied
            }
        }
    }

    // MARK: AI provider + key

    private var aiCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionEyebrow(arabic: "مزوّد الذكاء الاصطناعي", latin: "AI")
            HStack(spacing: 8) {
                ForEach(AIProvider.allCases) { item in
                    Pill(title: item.rawValue, selected: provider == item) {
                        withAnimation(EH.silk(0.45)) { providerRaw = item.rawValue }
                        apiKey = ""
                        keyNote = nil
                    }
                }
                Spacer()
                if let preview = savedKeyPreview {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 12)).foregroundStyle(EH.gold)
                        Text("محفوظ \(preview)")
                            .font(EHFont.numeral(12)).foregroundStyle(EH.bone)
                    }
                } else {
                    Text("لا مفتاح محفوظ")
                        .font(EHFont.body(12)).foregroundStyle(EH.mist)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("النموذج").font(EHFont.body(12)).foregroundStyle(EH.mist)
                HStack(spacing: 8) {
                    settingsField(
                        TextField(provider.defaultModel, text: $model)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .font(EHFont.numeral(14)))
                    Button("الافتراضي") { model = "" }
                        .buttonStyle(GhostButtonStyle())
                        .disabled(model.isEmpty)
                }
                Text("اتركه فارغاً لاستخدام \(provider.defaultModel).")
                    .font(EHFont.body(11)).foregroundStyle(EH.mist)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("مفتاح \(provider.rawValue) الخاص بك").font(EHFont.body(12)).foregroundStyle(EH.mist)
                settingsField(
                    SecureField(provider.keyHint, text: $apiKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(EHFont.numeral(14)))
                Text("يُحفظ في Keychain على جهازك فقط، ولا يُرسل إلا إلى \(provider.rawValue) عند سؤال المساعد.")
                    .font(EHFont.body(11)).foregroundStyle(EH.mist)
            }

            Button {
                saveKey()
            } label: { Text("حفظ المفتاح في Keychain") }
                .buttonStyle(GoldButtonStyle(enabled: !apiKey.trimmingCharacters(in: .whitespaces).isEmpty))
                .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)

            HStack(spacing: 10) {
                Button {
                    Task { await testKey() }
                } label: {
                    HStack(spacing: 6) {
                        if testing { ProgressView().tint(EH.gold) }
                        else { Image(systemName: "antenna.radiowaves.left.and.right") }
                        Text("اختبار الاتصال")
                    }
                }
                .buttonStyle(GhostButtonStyle())
                .disabled(testing || (savedKeyPreview == nil
                                      && apiKey.trimmingCharacters(in: .whitespaces).isEmpty))

                Spacer()

                if savedKeyPreview != nil {
                    Button("حذف المفتاح", role: .destructive) { confirmDeleteKey = true }
                        .buttonStyle(GhostButtonStyle(tint: EH.ember))
                }
            }

            if let keyNote {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: keyNoteIsError ? "exclamationmark.triangle.fill"
                                                     : "checkmark.circle.fill")
                        .foregroundStyle(keyNoteIsError ? EH.ember : EH.gold)
                    Text(keyNote)
                        .font(EHFont.body(12))
                        .foregroundStyle(EH.bone.opacity(0.9))
                }
            }
        }
        .padding(20)
        .premiumCard()
        .confirmationDialog("حذف مفتاح \(provider.rawValue)؟", isPresented: $confirmDeleteKey,
                            titleVisibility: .visible) {
            Button("احذف المفتاح", role: .destructive) { deleteKey() }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("سيتوقف المساعد عن العمل حتى تدخل مفتاحاً جديداً. لا يتأثر الشارت ولا الصفقات الورقية.")
        }
    }

    private func saveKey() {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if KeychainStore.save(trimmed, account: provider.keychainAccount) {
            apiKey = ""
            keychainVersion += 1
            keyNoteIsError = false
            keyNote = "تم حفظ مفتاح \(provider.rawValue) بأمان على جهازك. جرّب «اختبار الاتصال» للتأكد."
            state.showToast("حُفظ مفتاح \(provider.rawValue).")
        } else {
            keyNoteIsError = true
            keyNote = "تعذّر الحفظ في Keychain. حاول مجدداً."
        }
    }

    private func deleteKey() {
        if KeychainStore.delete(account: provider.keychainAccount) {
            keychainVersion += 1
            keyNoteIsError = false
            keyNote = "تم حذف مفتاح \(provider.rawValue) من الجهاز."
            state.showToast("حُذف المفتاح.")
        } else {
            keyNoteIsError = true
            keyNote = "تعذّر حذف المفتاح. حاول مجدداً."
        }
    }

    private func testKey() async {
        let typed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = typed.isEmpty ? (KeychainStore.read(account: provider.keychainAccount) ?? "") : typed
        guard !key.isEmpty else {
            keyNoteIsError = true
            keyNote = "أدخل مفتاحاً أو احفظ واحداً أولاً."
            return
        }
        testing = true
        defer { testing = false }
        do {
            let reply = try await AIService.testConnection(
                provider: provider,
                model: model.isEmpty ? provider.defaultModel : model,
                apiKey: key)
            keyNoteIsError = false
            keyNote = "الاتصال يعمل — ردّ النموذج: «\(reply.trimmingCharacters(in: .whitespacesAndNewlines))»"
                + (typed.isEmpty ? "" : " لا تنسَ حفظ المفتاح.")
        } catch {
            keyNoteIsError = true
            keyNote = (error as? LocalizedError)?.errorDescription ?? "فشل الاختبار."
        }
    }

    // MARK: Risk

    private var riskCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionEyebrow(arabic: "إدارة المخاطرة", latin: "risk")
            HStack(alignment: .firstTextBaseline) {
                Text("المخاطرة لكل صفقة").font(EHFont.body(14)).foregroundStyle(EH.bone)
                Spacer()
                Text("\(fmt(state.riskPercent))%")
                    .font(EHFont.display(28)).foregroundStyle(EH.gold)
                Text("= \(fmtUSD(state.balance * state.riskPercent / 100))")
                    .font(EHFont.numeral(13)).foregroundStyle(EH.mist)
            }
            Slider(value: $state.riskPercent, in: 0.25...5, step: 0.25)
                .tint(EH.gold)
            HStack(spacing: 8) {
                ForEach([0.5, 1.0, 2.0, 3.0], id: \.self) { preset in
                    Pill(title: "\(fmt(preset))%", selected: state.riskPercent == preset) {
                        withAnimation(EH.silk(0.45)) { state.riskPercent = preset }
                    }
                }
                Spacer()
            }
            Text("تُستخدم فوراً في حساب اللوت المقترح: اللوت = مبلغ المخاطرة ÷ (مسافة الوقف × 100). القاعدة الذهبية للمبتدئ: 1% أو أقل.")
                .font(EHFont.body(11)).foregroundStyle(EH.mist)
            if let a = state.analysis, a.direction != .wait {
                let suggestion = state.lotSuggestion(for: a)
                GoldHairline()
                Text("على الإشارة الحالية: لوت \(String(format: "%.2f", suggestion.lot)) بمخاطرة \(fmtUSD(suggestion.riskUSD)) حتى الوقف \(fmt(a.stopLoss)).")
                    .font(EHFont.body(12)).foregroundStyle(EH.bone.opacity(0.9))
            }
        }
        .padding(20)
        .premiumCard()
    }

    // MARK: Paper account

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionEyebrow(arabic: "الحساب الورقي", latin: "paper account")
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("الرصيد الحالي").font(EHFont.body(11)).foregroundStyle(EH.mist)
                    Text(fmtUSD(state.balance))
                        .font(EHFont.numeral(18, weight: .bold)).foregroundStyle(EH.bone)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("رأس المال الابتدائي").font(EHFont.body(11)).foregroundStyle(EH.mist)
                    Text(fmtUSD(state.startingBalance))
                        .font(EHFont.numeral(15)).foregroundStyle(EH.mist)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("رأس مال ابتدائي جديد (دولار)").font(EHFont.body(12)).foregroundStyle(EH.mist)
                settingsField(
                    TextField("10000", text: $balanceText)
                        .keyboardType(.decimalPad)
                        .font(EHFont.numeral(15)))
            }
            Button("إعادة تعيين الحساب وحذف كل الصفقات", role: .destructive) {
                confirmReset = true
            }
            .buttonStyle(GhostButtonStyle(tint: EH.ember))
            .frame(maxWidth: .infinity)
            .disabled(parsedBalance == nil)
            if parsedBalance == nil {
                Text("أدخل مبلغاً صحيحاً أكبر من صفر لتفعيل إعادة التعيين.")
                    .font(EHFont.body(11)).foregroundStyle(EH.ember)
            }
        }
        .padding(20)
        .premiumCard()
        .confirmationDialog("إعادة تعيين الحساب الورقي؟", isPresented: $confirmReset,
                            titleVisibility: .visible) {
            Button("أعد التعيين إلى \(fmtUSD(parsedBalance ?? 0))", role: .destructive) {
                if let amount = parsedBalance { state.resetAccount(startingBalance: amount) }
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("ستُحذف كل الصفقات المفتوحة والمغلقة نهائياً من الجهاز. هذا حساب تجريبي، لا مال حقيقي.")
        }
    }

    private var parsedBalance: Double? {
        let cleaned = balanceText.replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value > 0, value <= 10_000_000 else { return nil }
        return value
    }

    // MARK: App behaviour

    private var appCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionEyebrow(arabic: "التطبيق", latin: "behaviour")

            Toggle(isOn: Binding(
                get: { state.notificationsEnabled },
                set: { newValue in
                    Task { await setNotifications(newValue) }
                })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("تنبيهات الإشارات وإغلاق الصفقات")
                        .font(EHFont.body(14)).foregroundStyle(EH.bone)
                    Text("تنبيه محلي عند إشارة شراء/بيع جديدة أو إغلاق صفقة ورقية عند الوقف/الهدف، أثناء عمل التطبيق.")
                        .font(EHFont.body(11)).foregroundStyle(EH.mist)
                }
            }
            .tint(EH.gold)

            if notificationDenied {
                HStack(spacing: 10) {
                    Text("التنبيهات مرفوضة من إعدادات iOS لهذا التطبيق.")
                        .font(EHFont.body(12)).foregroundStyle(EH.ember)
                    Spacer()
                    Button("افتح إعدادات iOS") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .buttonStyle(GhostButtonStyle(tint: EH.ember))
                }
            }

            GoldHairline()

            VStack(alignment: .leading, spacing: 8) {
                Text("التحديث التلقائي للسعر").font(EHFont.body(14)).foregroundStyle(EH.bone)
                HStack(spacing: 8) {
                    ForEach([(0, "يدوي"), (30, "30 ثانية"), (60, "دقيقة"), (300, "5 دقائق")],
                            id: \.0) { seconds, label in
                        Pill(title: label, selected: state.autoRefreshSeconds == seconds) {
                            withAnimation(EH.silk(0.45)) { state.autoRefreshSeconds = seconds }
                        }
                    }
                    Spacer()
                }
                Text("السحب للأسفل في أي تبويب يحدّث فوراً أيضاً.")
                    .font(EHFont.body(11)).foregroundStyle(EH.mist)
            }

            GoldHairline()

            VStack(alignment: .leading, spacing: 8) {
                Text("الفريم الافتراضي عند الفتح").font(EHFont.body(14)).foregroundStyle(EH.bone)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Timeframe.allCases) { tf in
                            Pill(title: tf.label, selected: state.timeframe == tf) {
                                state.timeframe = tf
                                Task { await state.refresh() }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(20)
        .premiumCard()
    }

    private func setNotifications(_ enabled: Bool) async {
        if enabled {
            let granted = await NotificationManager.requestAuthorization()
            notificationDenied = await NotificationManager.authorizationStatus() == .denied
            state.notificationsEnabled = granted
            state.showToast(granted ? "فُعّلت التنبيهات." : "لم يُمنح إذن التنبيهات.")
        } else {
            state.notificationsEnabled = false
            state.showToast("أُوقفت التنبيهات.")
        }
    }

    // MARK: About / support

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionEyebrow(arabic: "حول EH12", latin: "about")
            HStack(spacing: 14) {
                Text("EH12")
                    .font(EHFont.displayBold(30))
                    .foregroundStyle(EH.goldGradient)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gold, composed.")
                        .font(EHFont.displayItalic(15)).foregroundStyle(EH.bone)
                    Text("الإصدار \(appVersion)")
                        .font(EHFont.body(11)).foregroundStyle(EH.mist)
                }
                Spacer()
            }
            Text("تحليل فني شفاف (EMA / RSI / ADX / ATR) فوق شموع ذهب حقيقية، مساعد ذكاء اصطناعي بمفتاحك الخاص، وصفقات ورقية بإدارة مخاطرة. لا تنفيذ حقيقي من هذا التطبيق ولا أرباح مضمونة أبداً.")
                .font(EHFont.body(12)).foregroundStyle(EH.bone.opacity(0.85))

            linkRow(title: "موقع الدعم الرسمي", subtitle: "eh12-support.vercel.app",
                    url: "https://eh12-support.vercel.app")
            linkRow(title: "نسخة الويب من EH12", subtitle: "eh12-gold-bot.vercel.app",
                    url: "https://eh12-gold-bot.vercel.app")

            GoldHairline()
            Text("مصدر السعر: Yahoo Finance (GC=F — عقود الذهب الآجلة، بديل تقريبي عن XAU/USD الفوري؛ قد يختلف قليلاً عن سعر وسيطك).")
                .font(EHFont.body(11)).foregroundStyle(EH.mist)
        }
        .padding(20)
        .premiumCard()
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func linkRow(title: String, subtitle: String, url: String) -> some View {
        Button {
            if let destination = URL(string: url) { openURL(destination) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.left.square")
                    .foregroundStyle(EH.gold)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(EHFont.body(14, weight: .medium)).foregroundStyle(EH.bone)
                    Text(subtitle).font(EHFont.numeral(11)).foregroundStyle(EH.mist)
                }
                Spacer()
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(EH.mist)
            }
            .padding(13)
            .background(EH.graphite.opacity(0.45),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(EH.gold.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func settingsField<Field: View>(_ field: Field) -> some View {
        field
            .foregroundStyle(EH.bone)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(EH.ink.opacity(0.6),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(EH.gold.opacity(0.25), lineWidth: 1))
    }
}
