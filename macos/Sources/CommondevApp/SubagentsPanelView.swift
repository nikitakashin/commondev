import SwiftUI

struct SubagentsInspectorView: View {
    @ObservedObject var model: AppModel
    let sessionID: UUID
    @Binding var selectedAgentID: UUID?
    let close: () -> Void

    private var sessionAgents: [AgentCard] {
        model.agents.filter { $0.sessionID == sessionID }
    }

    private var activeAgents: [AgentCard] {
        sessionAgents.filter(\.canStop)
    }

    private var doneAgents: [AgentCard] {
        sessionAgents.filter { !$0.canStop }
    }

    private var selectedAgent: AgentCard? {
        guard let selectedAgentID else { return nil }
        return sessionAgents.first { $0.id == selectedAgentID }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let agent = selectedAgent {
                    Button {
                        selectedAgentID = nil
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Назад к списку")
                    .accessibilityLabel("Назад к списку субагентов")

                    subagentBadge(for: agent, index: sessionAgents.firstIndex(where: { $0.id == agent.id }) ?? 0)
                    Text(agent.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if !agent.modelName.isEmpty || !agent.effortTitle.isEmpty {
                        Text([agent.modelName, agent.effortTitle].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else {
                    Image(systemName: "cpu")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Subagents")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                }
                if let agent = selectedAgent, agent.canStop {
                    Button("Остановить") {
                        model.stopAgent(agent.id)
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Закрыть панель субагентов")
                .accessibilityLabel("Закрыть панель субагентов")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider().opacity(0.6)

            if let agent = selectedAgent {
                detailView(agent)
            } else {
                listView
            }
        }
        .frame(width: 310)
        .frame(maxHeight: .infinity)
        .background(TideAppearance.canvas)
    }

    private var listView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if sessionAgents.isEmpty {
                    Text("Нет запущенных субагентов")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                } else {
                    if !activeAgents.isEmpty {
                        sectionHeader("Active · \(activeAgents.count)")
                        ForEach(Array(activeAgents.enumerated()), id: \.element.id) { index, agent in
                            agentRow(agent, colorIndex: index)
                        }
                    }
                    if !doneAgents.isEmpty {
                        sectionHeader("Done · \(doneAgents.count)")
                        ForEach(Array(doneAgents.enumerated()), id: \.element.id) { index, agent in
                            agentRow(agent, colorIndex: index + activeAgents.count)
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private func detailView(_ agent: AgentCard) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TimelineView(.periodic(from: agent.startedAt, by: 1)) { context in
                    let end = agent.finishedAt ?? context.date
                    let duration = formatDuration(end.timeIntervalSince(agent.startedAt))
                    HStack(spacing: 6) {
                        if agent.canStop {
                            ProgressView().controlSize(.small)
                            Text("Working · \(duration)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: agent.status == "Ошибка" ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(agent.status == "Ошибка" ? Color.orange : Color.accentColor)
                                .font(.caption)
                            Text("Worked for \(duration)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(formatTimeRange(start: agent.startedAt, end: agent.finishedAt))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(agent.task)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))

                if agent.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if agent.canStop {
                        StreamingDotsView()
                    } else {
                        Text("Нет текстового отчёта.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    MarkdownMessageView(text: agent.detail)
                        .font(.subheadline)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
    }

    private func agentRow(_ agent: AgentCard, colorIndex: Int) -> some View {
        Button {
            selectedAgentID = agent.id
        } label: {
            HStack(spacing: 10) {
                subagentBadge(for: agent, index: colorIndex)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.title)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text([agent.modelName, agent.effortTitle].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if agent.canStop {
                    ProgressView().controlSize(.small)
                } else if let finished = agent.finishedAt {
                    Text(formatDuration(finished.timeIntervalSince(agent.startedAt)))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)s" }
        let m = total / 60
        let s = total % 60
        return s == 0 ? "\(m)m" : "\(m)m \(s)s"
    }

    private func formatTimeRange(start: Date, end: Date?) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        let startText = formatter.string(from: start)
        guard let end else { return startText }
        let endText = formatter.string(from: end)
        return startText == endText ? startText : "\(startText)–\(endText)"
    }

    private func subagentBadge(for agent: AgentCard, index: Int) -> some View {
        let palette: [Color] = [.mint, .blue, .orange, .purple, .pink]
        let color = agent.status == "Ошибка" ? Color.red : palette[index % palette.count]
        return Image(systemName: "sparkle")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 22, height: 22)
            .background(color.opacity(0.15), in: Circle())
    }
}

struct SubagentsPopoverView: View {
    let agents: [AgentCard]
    let openPanel: (UUID?) -> Void

    private var activeCount: Int { agents.filter(\.canStop).count }
    private var doneCount: Int { agents.filter { !$0.canStop }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Subagents")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Открыть панель") {
                    openPanel(nil)
                }
                .font(.caption)
                .buttonStyle(.borderless)
            }

            if agents.isEmpty {
                Text("В этом чате пока нет субагентов.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    openPanel(agents.first?.id)
                } label: {
                    HStack(spacing: 8) {
                        HStack(spacing: -5) {
                            ForEach(Array(agents.prefix(4).enumerated()), id: \.element.id) { index, agent in
                                let palette: [Color] = [.mint, .blue, .orange, .purple]
                                let color = agent.status == "Ошибка" ? Color.red : palette[index % palette.count]
                                Image(systemName: "sparkle")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(color)
                                    .frame(width: 20, height: 20)
                                    .background(TideAppearance.card, in: Circle())
                                    .overlay(Circle().strokeBorder(color.opacity(0.35)))
                            }
                        }
                        if activeCount > 0 && doneCount > 0 {
                            Text("\(activeCount) active · \(doneCount) done")
                                .font(.subheadline)
                        } else if activeCount > 0 {
                            Text("\(activeCount) active")
                                .font(.subheadline)
                        } else {
                            Text("\(doneCount) done")
                                .font(.subheadline)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}
