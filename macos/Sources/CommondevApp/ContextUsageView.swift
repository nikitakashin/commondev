import AgentCore
import SwiftUI

/// Shows how full the chat's context is and what the chat has cost. Details open in a popover.
struct ContextUsageButton: View {
    @ObservedObject var model: AppModel
    @State private var presented = false

    var body: some View {
        if let session = model.selectedSession, !session.messages.isEmpty {
            let context = session.context
            let limit = model.contextTokens
            let cost = session.usage?.costTitle
            Button { presented.toggle() } label: {
                HStack(spacing: 6) {
                    ContextRing(fill: context.map { Double($0.totalTokens) / Double(limit) } ?? 0)
                    if let context { Text(ChatUsage.tokens(context.totalTokens)) }
                    if let cost { Text(cost).foregroundStyle(.secondary) }
                }
                .font(.subheadline)
                .monospacedDigit()
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background {
                    if presented { Capsule().fill(Color.primary.opacity(0.08)) }
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Контекст и расходы чата")
            .accessibilityLabel("Контекст и расходы чата")
            .accessibilityValue([context.map { "\($0.totalTokens) токенов" }, cost].compactMap { $0 }.joined(separator: ", "))
            .popover(isPresented: $presented, arrowEdge: .bottom) {
                ContextUsagePanel(context: context, usage: session.usage, limit: limit, modelLimit: model.modelContextLength)
            }
        }
    }
}

private struct ContextRing: View {
    let fill: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.16), lineWidth: 2.5)
            Circle().trim(from: 0, to: min(1, fill))
                .stroke(fill > 0.85 ? Color.orange : Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}

struct ContextUsagePanel: View {
    let context: ContextBreakdown?
    let usage: ChatUsage?
    /// Tokens at which older messages get summarized.
    let limit: Int
    let modelLimit: Int?

    private struct Part: Identifiable {
        let id: String
        let color: Color
        let bytes: Int
    }

    private static func color(_ light: Int, _ dark: Int) -> Color {
        TideAppearance.adaptive(light: TideAppearance.sample(light), dark: TideAppearance.sample(dark))
    }

    /// A color belongs to its part, so it stays the same when another part is empty.
    private func parts(_ context: ContextBreakdown) -> [Part] {
        [Part(id: "Инструкции агента", color: Self.color(0x257DE0, 0x338CED), bytes: context.instructions),
         Part(id: "Описания инструментов", color: Self.color(0xF47230, 0xE76624), bytes: context.tools),
         Part(id: "Сжатая история", color: Self.color(0x00B894, 0x00A888), bytes: context.summary),
         Part(id: "Ваши сообщения", color: Self.color(0xF2A600, 0xD28E05), bytes: context.user),
         Part(id: "Ответы агента", color: Self.color(0xEE7FAC, 0xE24D8B), bytes: context.assistant),
         Part(id: "Результаты инструментов", color: Self.color(0x008A17, 0x0AAC23), bytes: context.toolResults)]
            .filter { $0.bytes > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let context, context.totalBytes > 0 { contextSection(context) }
            else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Контекст").font(.headline)
                    note("Разбивка появится после следующего ответа модели.")
                }
            }
            Divider()
            usageSection
        }
        .padding(16)
        .frame(width: 330, alignment: .leading)
    }

    private func contextSection(_ context: ContextBreakdown) -> some View {
        let parts = parts(context)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("Контекст").font(.headline)
                Spacer()
                Text((context.promptTokens == nil ? "≈ " : "") + ChatUsage.tokens(context.totalTokens) + " токенов")
                    .fontWeight(.medium).monospacedDigit()
            }
            GeometryReader { bounds in
                let width = bounds.size.width - CGFloat(max(0, parts.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(parts) { part in
                        Rectangle().fill(part.color)
                            .frame(width: max(2, width * CGFloat(part.bytes) / CGFloat(context.totalBytes)))
                            .help("\(part.id): \(share(part.bytes, of: context))")
                    }
                }
            }
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
            VStack(spacing: 5) {
                ForEach(parts) { part in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2.5).fill(part.color).frame(width: 10, height: 10)
                        Text(part.id)
                        Spacer(minLength: 8)
                        Text(ChatUsage.tokens(context.tokens(ofBytes: part.bytes))).monospacedDigit()
                        Text(share(part.bytes, of: context)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.callout)
            Divider()
            row("Заполнено", "\(Int((Double(context.totalTokens) / Double(limit) * 100).rounded()))%")
            row("Сжатие истории", "после \(ComposerModelPanel.contextTitle(limit))")
            row("Окно модели", modelLimit.map(ComposerModelPanel.contextTitle) ?? "неизвестно")
            if context.totalTokens > limit { note("При следующем сообщении старая часть истории сожмётся. Переписка в чате останется целой.") }
            note(context.promptTokens == nil
                 ? "Сервер не прислал число токенов, это оценка по размеру текста."
                 : "Общее число прислал сервер, доли посчитаны по размеру текста.")
        }
    }

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Расходы чата").font(.headline)
            if let usage, usage.requests > 0 {
                row("Потрачено", usage.costTitle ?? "цена неизвестна", strong: true)
                row("Запросов к модели", "\(usage.requests)")
                row("Отправлено токенов", ChatUsage.tokens(usage.promptTokens))
                row("Из них из кэша", usage.cacheShare.map {
                    "\(ChatUsage.tokens(usage.cachedTokens)) · \(Int(($0 * 100).rounded()))%"
                } ?? "сервер не сообщает")
                row("Получено токенов", ChatUsage.tokens(usage.completionTokens))
                note((usage.notes + ["Субагенты и название чата тоже учтены."]).joined(separator: " "))
            } else {
                note("Подсчёт начнётся со следующего сообщения.")
            }
        }
    }

    private func share(_ bytes: Int, of context: ContextBreakdown) -> String {
        let percent = Double(bytes) / Double(context.totalBytes) * 100
        return percent < 1 ? "< 1%" : "\(Int(percent.rounded()))%"
    }

    private func row(_ title: String, _ value: String, strong: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().fontWeight(strong ? .semibold : .regular)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
