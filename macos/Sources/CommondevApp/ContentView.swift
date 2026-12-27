import AppKit
import AgentCore
import SwiftUI

private func projectImage(_ name: String) -> Image {
    guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
          let image = NSImage(contentsOf: url) else { return Image(systemName: "photo") }
    return Image(nsImage: image)
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    @State private var confirmQueueRoute = false
    @State private var showAddMenu = false
    @State private var hoveredProject: String?
    @State private var hoveredChat: UUID?
    @State private var chatToRename: ChatSession?
    @State private var chatToDelete: ChatSession?
    @AppStorage("sidebarWidth") private var sidebarWidth = 232.0
    @AppStorage("dictationLanguage") private var dictationLanguage = "ru-RU"
    @AppStorage("accentRGB") private var accent = TideAppearance.mint
    @AppStorage("windowZoom") private var zoom = 100
    @State private var resizeOrigin: CGFloat?
    @State private var composerHeight: CGFloat = 36
    @State private var isDropTargeted = false
    @State private var scrollActivity = ChatScrollActivity()
    @State private var showSubagentsPopover = false
    @State private var showSubagentsPanel = false
    @State private var userClosedSubagentsPanel = false
    @State private var selectedSubagentID: UUID?
    @StateObject private var dictation = Dictation()

    var body: some View {
        GeometryReader { bounds in
            let maximum = min(300, max(192, bounds.size.width - 575))
            let width = min(max(sidebarWidth, 192), maximum)
            let canFitRightPanel = bounds.size.width >= 1080
            let sessionAgents = model.selectedID.map { id in model.agents.filter { $0.sessionID == id } } ?? []
            let rightPanelOpen = canFitRightPanel
                ? (showSubagentsPanel || (!sessionAgents.isEmpty && !userClosedSubagentsPanel))
                : showSubagentsPanel
            HStack(spacing: 0) {
                // Part of this window on purpose: a separate one can end up over other apps without the chat.
                sidebar
                    .padding(.top, 2800 / CGFloat(zoom)) // The window buttons do not scale with the content.
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background(TideAppearance.card.opacity(0.65))
                    .overlay(alignment: .trailing) {
                        Divider().opacity(0.6)
                    }
                    .overlay(alignment: .trailing) { resizeHandle(width: width, maximum: maximum) }
                VStack(spacing: 0) {
                    if let session = model.selectedSession {
                        header(rightPanelOpen: rightPanelOpen, canFitRightPanel: canFitRightPanel)
                        transcript(session)
                            .frame(maxHeight: .infinity)
                    } else {
                        emptyState
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if rightPanelOpen, let session = model.selectedSession {
                    Divider().opacity(0.6)
                    SubagentsInspectorView(
                        model: model,
                        sessionID: session.id,
                        selectedAgentID: $selectedSubagentID,
                        close: {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showSubagentsPanel = false
                                userClosedSubagentsPanel = true
                            }
                        }
                    )
                }
            }
            .background(TideAppearance.canvas)
        }
        .coordinateSpace(name: "workspaceLayout")
        .ignoresSafeArea(.container, edges: .top)
        .onReceive(model.computer.showWindow) { openWindow(id: "computer") }
        .onReceive(model.openWindow) { openWindow(id: $0.rawValue) }
        .onChange(of: model.selectedID) { _ in dictation.cancel() }
        .onDisappear { dictation.cancel() }
        .sheet(item: $chatToRename) { chat in
            ChatRenameSheet(name: chat.displayName) { model.renameChat(chat.id, to: $0) }
        }
        .confirmationDialog("Удалить чат?", isPresented: Binding(
            get: { chatToDelete != nil },
            set: { if !$0 { chatToDelete = nil } }
        ), titleVisibility: .visible, presenting: chatToDelete) { chat in
            Button("Удалить", role: .destructive) { model.deleteChat(chat.id) }
            Button("Отмена", role: .cancel) {}
        } message: { chat in
            Text("Переписка «\(chat.displayName)» будет удалена.")
        }
        .alert("commondev", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("Хорошо") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private func resizeHandle(width: CGFloat, maximum: CGFloat) -> some View {
        Color.clear.frame(width: 6)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("workspaceLayout"))
                .onChanged { drag in
                    let start = resizeOrigin ?? width
                    resizeOrigin = start
                    sidebarWidth = min(max(192, start + drag.translation.width), maximum)
                }
                .onEnded { _ in resizeOrigin = nil })
            .accessibilityElement()
            .accessibilityLabel("Ширина панели сессий")
            .accessibilityValue("\(Int(width))")
            .accessibilityAdjustableAction { direction in
                sidebarWidth = min(max(192, width + (direction == .increment ? 12 : -12)), maximum)
            }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                TideMark(size: 30)
                Text("commondev").font(.system(size: 20, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 18)

            Button(action: model.newChat) {
                Label("Новый чат", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(SidebarActionStyle())
            .keyboardShortcut("n", modifiers: .command)
            .disabled(model.isRunning || model.isPreparingWorktree)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            ScrollView {
                // Disable the rows, not the scroll views: a disabled ScrollView ignores the wheel.
                let locked = model.isRunning || model.isPreparingWorktree
                let groups = Dictionary(grouping: model.sessions, by: \.projectPath)
                let pinned = model.sessions.filter { $0.pinned == true }
                LazyVStack(alignment: .leading, spacing: 15) {
                    if !pinned.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(pinned) { sessionRow($0, compact: true) }
                            }
                            .disabled(locked)
                        }
                        .accessibilityLabel("Закреплённые чаты")
                    }
                    ForEach(groups.keys.sorted { ($0 ?? "") < ($1 ?? "") }, id: \.self) { path in
                        let chats = (groups[path] ?? []).filter { $0.pinned != true }
                        if path != nil || !chats.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                projectHeading(path)
                                ForEach(chats) { sessionRow($0) }
                            }
                            .disabled(locked)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
            .layoutPriority(1)

            HStack(spacing: 0) {
                Button { model.openWindow.send(.settings) } label: {
                    Label("Настройки", systemImage: "gearshape").fixedSize()
                }
                .buttonStyle(SidebarActionStyle())
                Spacer(minLength: 4)
                let themeLabel = scheme == .dark ? "Включить светлую тему" : "Включить тёмную тему"
                Button {
                    appearance = scheme == .dark ? "light" : "dark"
                } label: {
                    projectImage(scheme == .dark ? "theme_light" : "theme_dark")
                        .resizable().scaledToFit().frame(width: 28, height: 28)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(themeLabel)
                .accessibilityLabel(themeLabel)
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
        }
    }

    private func projectHeading(_ path: String?) -> some View {
        let name = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Без папки"
        let hovered = path != nil && hoveredProject == path
        return HStack(spacing: 4) {
            Label(name, systemImage: path == nil ? "globe" : "folder")
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 2)
            if let path {
                Button { model.newChat(inProject: path) } label: {
                    Image(systemName: "plus").frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Новый чат в «\(name)»")
                .accessibilityLabel("Новый чат в «\(name)»")
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
                .accessibilityHidden(!hovered)
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(minHeight: 22)
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .contentShape(Rectangle())
        .onHover { pointed in
            if pointed { hoveredProject = path }
            else if hoveredProject == path { hoveredProject = nil }
        }
        .help(path ?? "Глобальные чаты")
        .contextMenu {
            if let path {
                Button("Новый чат в проекте") { model.newChat(inProject: path) }
            }
        }
    }

    private func sessionRow(_ session: ChatSession, compact: Bool = false) -> some View {
        let selected = session.id == model.selectedID
        let pinTitle = session.pinned == true ? "Открепить чат" : "Закрепить чат"
        let hovered = hoveredChat == session.id
        return HStack(spacing: 0) {
            Text(session.displayName)
                .font((compact ? Font.caption : .subheadline).weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .frame(maxWidth: compact ? 115 : .infinity, alignment: .leading)
                .padding(.leading, 10)
                .padding(.vertical, 7)
            Button { model.togglePin(session.id) } label: {
                Image(systemName: session.pinned == true ? "pin.slash" : "pin")
                    .font(.caption)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(pinTitle)
            .accessibilityLabel(pinTitle)
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
            .accessibilityHidden(!hovered)
        }
        .padding(.trailing, 3)
        .frame(minHeight: 32)
        .background {
            if compact || selected || hovered {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color.primary.opacity(selected ? (scheme == .dark ? 0.14 : 0.10) : (hovered ? 0.06 : 0.05)))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selectSession(session.id) }
        .help(session.displayName)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { pointed in
            if pointed { hoveredChat = session.id }
            else if hoveredChat == session.id { hoveredChat = nil }
        }
        .contextMenu {
            Button("Переименовать…") { chatToRename = session }
            Button(pinTitle) { model.togglePin(session.id) }
            Divider()
            Button("Удалить…", role: .destructive) { chatToDelete = session }
        }
    }

    private func header(rightPanelOpen: Bool, canFitRightPanel: Bool) -> some View {
        let sessionAgents = model.selectedID.map { id in model.agents.filter { $0.sessionID == id } } ?? []
        let activeCount = sessionAgents.filter(\.canStop).count
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let project = model.selectedSession?.project {
                    Label(project.lastPathComponent, systemImage: "folder")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(project.path)
                    Text("/").foregroundStyle(.tertiary)
                }
                Text(model.selectedSession?.displayName ?? ChatTitle.placeholder)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                ContextUsageButton(model: model)
                ComputerWindowButton(cursor: model.computer.cursor)
                if !sessionAgents.isEmpty || rightPanelOpen {
                    Button {
                        showSubagentsPopover.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "slider.horizontal.3")
                            if activeCount > 0 {
                                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                            }
                        }
                        .frame(width: 28, height: 28)
                        .background(showSubagentsPopover ? Color.primary.opacity(0.08) : .clear, in: Circle())
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Сводка субагентов")
                    .accessibilityLabel("Сводка субагентов")
                    .popover(isPresented: $showSubagentsPopover, arrowEdge: .bottom) {
                        SubagentsPopoverView(agents: sessionAgents) { agentID in
                            showSubagentsPopover = false
                            selectedSubagentID = agentID
                            userClosedSubagentsPanel = false
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showSubagentsPanel = true
                            }
                        }
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if rightPanelOpen {
                                showSubagentsPanel = false
                                userClosedSubagentsPanel = true
                            } else {
                                userClosedSubagentsPanel = false
                                showSubagentsPanel = true
                            }
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .frame(width: 28, height: 28)
                            .background(rightPanelOpen ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Панель субагентов")
                    .accessibilityLabel("Панель субагентов")
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 14)
            .padding(.bottom, 12)
            Divider().opacity(0.6)
        }
    }

    private var addMenu: some View {
        let project = model.selectedSession?.project
        return Button { showAddMenu.toggle() } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 30, height: 30)
                .background {
                    if showAddMenu { Circle().fill(Color.primary.opacity(0.08)) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Добавить файлы, назначить папку или выбрать режим плана")
        .accessibilityLabel("Добавить")
        .popover(isPresented: $showAddMenu, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Добавить").font(.headline).padding(.bottom, 5)
                addOption("Прикрепить файлы…", icon: "paperclip", action: model.chooseAttachments)
                    .disabled(model.draftAttachments.count >= ChatAttachment.maxCount)
                addOption(project == nil ? "Выбрать папку проекта…" : "Сменить папку проекта…",
                          icon: "folder", action: model.chooseProjectFolder)
                    .disabled(!model.canChangeProject)
                if project != nil {
                    addOption("Убрать папку проекта", icon: "folder.badge.minus") { model.setProjectFolder(nil) }
                        .disabled(!model.canChangeProject)
                }
                Divider()
                addOption(model.isPlanning ? "Выключить режим плана" : "Включить режим плана",
                          icon: "list.bullet.rectangle") { model.setPlanMode(!model.isPlanning) }
                    .disabled(!model.canChangeProject)
            }
            .padding(14)
            .frame(width: 265, alignment: .leading)
        }
    }

    private func addOption(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            showAddMenu = false
            action()
        } label: {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: 15) {
            Image(systemName: "terminal")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)
            Button("Новый чат", action: model.newChat)
                .tideActionStyle(prominent: true)
                .padding(.top, 3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transcript(_ session: ChatSession) -> some View {
        let rows = TranscriptRow.rows(for: session.messages)
        let activeStatus = model.approval != nil ? "Жду разрешения" : (model.status.isEmpty ? "Работаю" : model.status)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if session.messages.isEmpty {
                    chatEmptyState
                        .frame(maxWidth: .infinity)
                        .padding(.top, 56)
                }
                ForEach(rows) { row in
                    transcriptRow(row, sessionID: session.id)
                }
                if model.isRunning && model.approval == nil {
                    HStack(spacing: 8) {
                        StreamingDotsView()
                        if !model.status.isEmpty {
                            Text(activeStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .id("streaming-dots")
                }
                if let request = model.approval {
                    ApprovalCard(request: request) { allowed in
                        guard model.approval?.id == request.id else { return }
                        model.resolveApproval(allowed)
                    }
                    .id(request.id)
                }
                Color.clear
                    .frame(height: 21)
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 20)
            .frame(maxWidth: .infinity)
            .background(alignment: .topLeading) {
                ScrollActivityObserver(activity: scrollActivity, isRunning: model.isRunning)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer
                .background {
                    LinearGradient(
                        colors: [TideAppearance.canvas.opacity(0), TideAppearance.canvas.opacity(0.85), TideAppearance.canvas],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .top) {
                    if !session.messages.isEmpty {
                        ScrollToBottomControl(activity: scrollActivity, action: scrollActivity.reveal)
                    }
                }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        Label("Отпустите файлы, чтобы прикрепить", systemImage: "paperclip")
                            .font(.headline)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .padding(16)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFiles(providers)
        }
        .onChange(of: model.approval?.id) { id in
            // The agent waits for this answer, so show the question even if the user has scrolled away.
            if id != nil { scrollActivity.reveal() }
        }
        .onChange(of: model.activeUserMessageID) { id in
            if id != nil { scrollActivity.reveal() }
        }
        .onChange(of: rows.last?.id) { _ in scrollActivity.contentChanged() }
        .onChange(of: session.messages.last?.text) { _ in scrollActivity.contentChanged() }
        .task(id: session.id) {
            scrollActivity.reveal()
        }
    }

    private func transcriptRow(_ row: TranscriptRow, sessionID: UUID) -> some View {
        // A single layout child gives the lazy stack the row's actual height. The outer
        // VStack can then size the scrollbar without extrapolating from mixed-height rows.
        LazyVStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                switch row {
                case let .message(message):
                    MessageView(message: message)
                case let .activity(_, userID, entries):
                    ActivityDisclosure(entries: entries, agents: model.agents.filter {
                        $0.sessionID == sessionID && $0.userMessageID == userID
                    }, stopAgent: model.stopAgent, openAgent: { agentID in
                        selectedSubagentID = agentID
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showSubagentsPanel = true
                        }
                    })
                }
            }
        }
    }

    private var chatEmptyState: some View {
        let suggestions = [
            "Найди и исправь падающий тест",
            "Объясни архитектуру проекта",
            "Проверь изменения перед коммитом"
        ]
        return VStack(spacing: 16) {
            TideMark(size: 50)
            VStack(spacing: 6) {
                Text("Чем помочь по коду?")
                    .font(.title2.weight(.semibold))
                Text(model.selectedSession?.project == nil
                     ? "Выберите папку проекта ниже или задайте общий вопрос."
                     : "Агент изучит файлы, предложит правки и проверит тестами.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 8) {
                ForEach(suggestions, id: \.self) { prompt in
                    Button(prompt) {
                        model.draft = prompt
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                }
            }
            .padding(.top, 4)
        }
    }

    private func handleDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier("public.file-url") }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                guard let url else { return }
                Task { @MainActor in
                    model.addAttachments([url])
                }
            }
        }
        return true
    }

    private var composer: some View {
        VStack(spacing: -10) {
            if let session = model.selectedSession, session.messages.isEmpty {
                NewChatWorkspaceBar(model: model, session: session)
                    .id(session.id)
                    .padding(.horizontal, 16)
            }
            composerInput.zIndex(1)
        }
        .frame(maxWidth: 900)
        .padding(.horizontal, 30)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
    }

    private var composerInput: some View {
        VStack(alignment: .leading, spacing: 11) {
            ZStack(alignment: .topLeading) {
                if model.draft.isEmpty {
                    HStack(spacing: 8) {
                        Text(model.suggestedNextPrompt ?? "Сообщение агенту…")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if model.suggestedNextPrompt != nil {
                            Text("Tab")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                ComposerEditor(
                    text: $model.draft,
                    editable: dictation.state == .idle,
                    height: $composerHeight,
                    history: model.promptHistory,
                    acceptSuggestion: model.acceptSuggestedPrompt,
                    submit: sendDraft
                )
                    .id(model.selectedID)
                    .frame(height: composerHeight)
            }
            if !model.draftAttachments.isEmpty {
                attachmentChips
            }
            HStack(spacing: 9) {
                addMenu
                ComposerPermissionPicker(model: model)
                if model.isPlanning {
                    Button {
                        model.setPlanMode(false)
                    } label: {
                        Label("План", systemImage: "list.bullet.rectangle")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .disabled(!model.canChangeProject)
                    .help("Выйти из режима плана")
                    .accessibilityLabel("Выйти из режима плана")
                }
                Spacer(minLength: 12)
                ComposerModelPicker(model: model)
                dictationButton
                sendButton
            }
            if (model.isRunning && hasDraftText) || (!model.isRunning && model.hasQueuedMessages) {
                HStack {
                    Spacer()
                    if model.isRunning {
                        Button("Остановить", action: model.stop)
                            .keyboardShortcut(.cancelAction)
                    } else if model.hasQueuedMessages {
                        if model.draft.isEmpty && model.draftAttachments.isEmpty {
                            Button("Вернуть в черновик", action: model.restoreFirstQueuedDraft)
                        }
                        if model.queueNeedsConnectionChoice {
                            Button("Выбрать подключение для очереди") { confirmQueueRoute = true }
                                .confirmationDialog("Отправить первое сообщение очереди и историю проекта через \(model.connectionLabel)?",
                                                    isPresented: $confirmQueueRoute, titleVisibility: .visible) {
                                    Button("Отправить через выбранное подключение", action: model.sendFirstQueuedMessage)
                                    Button("Оставить в очереди", role: .cancel) {}
                                }
                        } else {
                            Button("Продолжить очередь", action: model.resumeQueue)
                        }
                    }
                }
            }
        }
        .padding(13)
        .modifier(TideComposerGlass())
        .background {
            if model.selectedSession?.messages.isEmpty == true {
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(TideAppearance.canvas)
            }
        }
    }

    private var attachmentChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.draftAttachments) { attachment in
                    HStack(spacing: 6) {
                        Label(attachment.name, systemImage: "doc.text").lineLimit(1)
                        Button { model.removeAttachment(attachment.id) } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Убрать \(attachment.name)")
                    }
                    .font(.caption)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color.primary.opacity(0.075), in: Capsule())
                }
            }
        }
    }

    private var dictationButton: some View {
        let active = dictation.state != .idle
        let title = active ? "Остановить диктовку" : "Начать диктовку"
        return Button {
            switch dictation.state {
            case .recording: dictation.finish()
            case .requestingAccess: dictation.cancel()
            case .finishing: break
            case .idle:
                let sessionID = model.selectedID
                let prefix = model.draft
                let separator = prefix.isEmpty || prefix.last?.isWhitespace == true ? "" : " "
                dictation.start(language: dictationLanguage) { text in
                    guard model.selectedID == sessionID else { return }
                    model.draft = prefix + separator + text
                } onError: { message in
                    model.error = message
                }
            }
        } label: {
            Image(systemName: active ? "stop.fill" : "mic")
                .frame(width: 34, height: 34)
                .background(active ? Color.red.opacity(0.2) : Color.primary.opacity(0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(dictation.state == .finishing)
        .accessibilityLabel(title)
        .help(title)
    }

    private var hasDraftText: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendDraft() {
        guard dictation.state == .idle else { return }
        model.send()
    }

    private var sendButton: some View {
        let stopsRun = model.isRunning && !hasDraftText
        let disabled = model.isPreparingWorktree || (!stopsRun && (!hasDraftText || dictation.state != .idle))
        let queued = model.isRunning || model.hasQueuedMessages
        let title = stopsRun ? "Остановить" : (queued ? "В очередь" : "Отправить")
        return Button(action: stopsRun ? model.stop : sendDraft) {
            Image(systemName: stopsRun ? "stop.fill" : (queued ? "text.badge.plus" : "arrow.up"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(disabled ? Color.secondary : Color.white)
                .frame(width: 34, height: 34)
                .background(disabled ? Color.primary.opacity(0.08) : Color.accentColor, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(stopsRun ? "Остановить (Esc)" : "\(title) (Enter). Новая строка — Shift-Enter.")
        .disabled(disabled)
        .keyboardShortcut(stopsRun ? .escape : .return, modifiers: stopsRun ? [] : .command)
    }


}

/// Keeps the end of the chat in view until the user scrolls away.
/// New content gets its height after the change that added it, so the position is corrected whenever
/// the height changes. Only the arrow observes this object.
@MainActor
private final class ChatScrollActivity: ObservableObject {
    @Published private(set) var isAtBottom = true
    var isRunning = false
    private weak var scroll: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var dragging = false
    private var correcting = false
    private var lastEnd: CGFloat?
    private var lastWheel = -Double.infinity
    private var lastClick = -Double.infinity
    private var pinnedUntil = -Double.infinity
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Goes to the end of the chat and stays there.
    func reveal() {
        dragging = false
        lastWheel = -.infinity
        lastClick = -.infinity
        setAtBottom(true)
        contentChanged()
    }

    /// The last part of an answer can be laid out just after the task has ended.
    func contentChanged() {
        guard isAtBottom else { return }
        pinnedUntil = now + 1
        correct()
    }

    func attach(to scroll: NSScrollView) {
        guard self.scroll !== scroll, let document = scroll.documentView else { return }
        detach()
        self.scroll = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        document.postsFrameChangedNotifications = true
        observe(NSView.boundsDidChangeNotification, scroll.contentView) { $0.update() }
        observe(NSView.frameDidChangeNotification, document) { $0.update() }
        observe(NSScrollView.willStartLiveScrollNotification, scroll) { $0.dragging = true }
        observe(NSScrollView.didEndLiveScrollNotification, scroll) { $0.dragging = false; $0.update() }
        update()
    }

    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        scroll = nil
    }

    func record(_ event: NSEvent) {
        guard let scroll, event.window === scroll.window else { return }
        let point = scroll.convert(event.locationInWindow, from: nil)
        guard scroll.bounds.contains(point) else { return }
        if event.type == .scrollWheel {
            if abs(event.scrollingDeltaY) > 0.1 || abs(event.deltaY) > 0.1 { lastWheel = now }
        } else if point.y < scroll.bounds.height - scroll.contentView.contentInsets.bottom {
            // A click above the message field may expand a row, which must not move away from the pointer.
            lastClick = now
        }
    }

    private func observe(_ name: Notification.Name, _ object: NSView, _ action: @escaping @MainActor (ChatScrollActivity) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        })
    }

    private func setAtBottom(_ value: Bool) {
        if value != isAtBottom { isAtBottom = value }
    }

    private var end: CGFloat? {
        guard let scroll, let document = scroll.documentView else { return nil }
        let clip = scroll.contentView
        return max(-clip.contentInsets.top, document.frame.maxY + clip.contentInsets.bottom - clip.bounds.height)
    }

    private func update() {
        guard let scroll, let end else { return }
        let distance = end - scroll.contentView.bounds.minY
        // With the same content and window size, only a person, or VoiceOver for them, moves the chat.
        let resized = end != lastEnd
        lastEnd = end
        let userScrolls = dragging || now - lastWheel < 0.25 || (!resized && !correcting)
        if userScrolls { setAtBottom(distance <= 24) }
        else if isAtBottom, now - lastClick >= 0.25, isRunning || now < pinnedUntil { if distance > 1 { correct() } }
        else { setAtBottom(distance <= 24) }
    }

    /// Runs after the current layout pass.
    private func correct() {
        guard !correcting else { return }
        correcting = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.correcting = false
            guard self.isAtBottom, !self.dragging, self.now - self.lastWheel >= 0.25,
                  let scroll = self.scroll, let end = self.end else { return }
            let clip = scroll.contentView
            guard end - clip.bounds.minY > 1 else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: end))
            scroll.reflectScrolledClipView(clip)
        }
    }
}

private struct ScrollToBottomControl: View {
    @ObservedObject var activity: ChatScrollActivity
    let action: () -> Void

    var body: some View {
        if !activity.isAtBottom {
            HStack {
                Spacer()
                Button(action: action) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(.regularMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
                        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .help("Прокрутить вниз")
                .accessibilityLabel("Прокрутить вниз")
            }
            .frame(maxWidth: 900)
            .padding(.horizontal, 30)
            .alignmentGuide(.top) { $0[.bottom] + 8 }
        }
    }
}

private struct ScrollActivityObserver: NSViewRepresentable {
    let activity: ChatScrollActivity
    let isRunning: Bool

    final class Coordinator {
        var monitor: Any?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseUp]) { [weak activity] event in
            MainActor.assumeIsolated { activity?.record(event) }
            return event
        }
        DispatchQueue.main.async { attach(from: view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        activity.isRunning = isRunning
        attach(from: view)
    }

    private func attach(from view: NSView) {
        if let scroll = view.enclosingScrollView { activity.attach(to: scroll) }
    }
}

struct MessageView: View {
    let message: ChatMessage
    @State private var hovered = false
    @State private var copied = false

    private func copyMessage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }

    var body: some View {
        if message.role == "user" {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(alignment: .top, spacing: 12) {
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 4) {
                        if message.queued == true { Text("В очереди").font(.caption).foregroundStyle(.secondary) }
                        if let attachments = message.attachments, !attachments.isEmpty {
                            Label(attachments.map(\.name).joined(separator: ", "), systemImage: "paperclip")
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Text(message.text).textSelection(.enabled)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Вы. " + message.text)
                }
                copyButton
                    .opacity(hovered || copied ? 1 : 0)
            }
            .onHover { hovered = $0 }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    if message.role == "assistant" { TideMark(size: 23) }
                    else { Image(systemName: "info.circle") }
                    Text(message.role == "assistant" ? "commondev" : "Состояние").font(.subheadline.weight(.semibold))
                }
                if message.role == "assistant" {
                    MarkdownMessageView(text: message.text)
                        .font(.body)
                } else {
                    Text(message.text)
                        .font(.body)
                        .textSelection(.enabled)
                }
                copyButton
                    .opacity(hovered || copied ? 1 : 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { hovered = $0 }
        }
    }

    private var copyButton: some View {
        Button(action: copyMessage) {
            Label(copied ? "Скопировано" : "Копировать", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption)
                .foregroundStyle(copied ? Color.accentColor : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Копировать сообщение")
    }
}

struct ApprovalCard: View {
    let request: PendingApproval
    let resolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(request.title, systemImage: request.isNative ? "macwindow" : request.isBrowser ? "globe" : request.isEdit ? "doc.text" : "terminal")
                .font(.headline).textSelection(.enabled).padding(.horizontal, 14).padding(.top, 12)
            Text(request.location).font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled).padding(.horizontal, 14).padding(.bottom, 10)
            ScrollView {
                Text(request.formattedDetail)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
            // Long lines wrap, so the height comes from the text and not from a count of its lines.
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color.primary.opacity(0.045))
            HStack {
                Image(systemName: "shield.lefthalf.filled").foregroundStyle(.secondary)
                Text(request.untilDone ? "Разрешить до конца задачи?" : request.isBrowser || request.isNative ? "Разрешить один раз?" : request.isEdit ? "Разрешить правку файла?" : "Разрешить команду?").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("Отклонить") { resolve(false) }.tideActionStyle()
                Button("Разрешить") { resolve(true) }.tideActionStyle(prominent: true)
            }
            .padding(12)
        }
        .background(TideAppearance.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.09)))
    }
}

private struct ChatRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name: String
    let save: (String) -> Void

    init(name: String, save: @escaping (String) -> Void) {
        _name = State(initialValue: name)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Переименовать чат").font(.headline)
            TextField("Название чата", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    save(name)
                    dismiss()
                }
                .tideActionStyle(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .task { focused = true }
    }
}
