import SwiftUI

struct ComputerWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var cursor: AgentCursor

    var body: some View {
        if cursor.settings.enabled || cursor.nativeEnabled {
            Button { openWindow(id: "computer") } label: {
                Image(systemName: "cursorarrow.motionlines")
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Открыть рабочее пространство агента")
            .accessibilityLabel("Рабочее пространство агента")
        }
    }
}

struct ComputerViewport: View {
    let image: CGImage
    let cursor: AgentCursor
    var bounds = ComputerBrowser.bounds

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .aspectRatio(bounds, contentMode: .fit)
            .overlay { AgentCursorOverlay(cursor: cursor, bounds: bounds) }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .allowsHitTesting(false)
            .accessibilityLabel("Снимок рабочего окна агента")
    }
}

struct ComputerWindow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var workspace: ComputerWorkspace

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: workspace.hasNative ? "macwindow" : "globe").foregroundStyle(.secondary)
                Text(workspace.origin == "demo" ? "Локальный пример" :
                    workspace.origin.isEmpty ? "Отдельное рабочее пространство" : workspace.origin)
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if model.isRunning || workspace.demonstrating {
                    Button("Остановить", role: .destructive, action: model.stop)
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    if workspace.image != nil {
                        Button("Очистить") { workspace.finish(clear: true) }
                    }
                    Button { workspace.startDemo() } label: {
                        Label("Запустить пример", systemImage: "play.fill")
                    }
                }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.04))
                if let image = workspace.image {
                    ComputerViewport(image: image, cursor: workspace.cursor, bounds: workspace.viewport)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "cursorarrow.motionlines").font(.system(size: 38))
                        Text(workspace.active ? "Ожидаю безопасный кадр" : "Рабочее пространство агента").font(.title2)
                        Text("Разрешите управление в настройках «Курсор ИИ-агента» и поставьте задачу в чате. Локальный пример в Chrome работает без модели.")
                            .multilineTextAlignment(.center).frame(maxWidth: 370)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            HStack {
                Circle().fill(workspace.active ? Color.accentColor : .secondary).frame(width: 7, height: 7)
                Text(workspace.status.isEmpty ? "Ожидаю задачу" : workspace.status).lineLimit(2)
                Spacer()
                Text(workspace.active ? "Только просмотр" : workspace.image == nil ? "Computer Use" : "Последний кадр")
                    .foregroundStyle(.secondary)
            }.font(.callout)
            if let prompt = model.approval, prompt.isBrowser || prompt.isNative {
                ApprovalCard(request: prompt) { allow in
                    guard model.approval?.id == prompt.id else { return }
                    model.resolveApproval(allow)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 480)
        .task { await workspace.monitor() }
    }
}
