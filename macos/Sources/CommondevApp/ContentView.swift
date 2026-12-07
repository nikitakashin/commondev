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
    @State private var showHarnessInfo = false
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
    @State private var scrollActivity = UserScrollActivity()
    @State private var showSubagentsPopover = false
    @State private var showSubagentsPanel = false
    @State private var userClosedSubagentsPanel = false
    @State private var isFullScreen = false
    @State private var selectedSubagentID: UUID?
    @StateObject private var dictation = Dictation()

    private let sidebarOverhang: CGFloat = 28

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
                if isFullScreen {
                    sidebar
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                        .background(TideAppearance.card.opacity(0.65))
                        .overlay(alignment: .trailing) {
                            Divider().opacity(0.6)
                        }
                        .overlay(alignment: .trailing) { resizeHandle(width: width, maximum: maximum) }
                }
                VStack(spacing: 0) {
                    if let session = model.selectedSession {
                        header(rightPanelOpen: rightPanelOpen, canFitRightPanel: canFitRightPanel)
                        transcript(session)
                            .frame(maxHeight: .infinity)
                    } else {
                        emptyState
                    }
                }
                .padding(.leading, isFullScreen ? 0 : max(0, width - sidebarOverhang))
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
            .background {
                FloatingSidebarHost(
                    width: width,
                    overhang: sidebarOverhang,
                    topInset: 46,
                    bottomInset: 22,
                    scale: CGFloat(zoom) / 100,
                    isFullScreen: $isFullScreen
                ) {
                    sidebar
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { TideSidebarSurface(cornerRadius: 12) }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(scheme == .dark ? 0.16 : 0.45), lineWidth: 0.75)
                        }
                        .overlay(alignment: .trailing) { resizeHandle(width: width, maximum: maximum) }
                        .accentColor(TideAppearance.accent(accent))
                        .tint(TideAppearance.accent(accent))
                        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
                }
                .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "workspaceLayout")
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: model.selectedID) { _ in dictation.cancel() }
        .onDisappear { dictation.cancel() }
        .sheet(isPresented: $model.showSettings) {
            SettingsSheet(model: model, harness: model.harness, showHarnessInfo: $showHarnessInfo)
        }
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
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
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
                TideMark(size: 33)
                Text("commondev").font(.system(size: 22, weight: .semibold))
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 18)

            Button(action: model.newChat) {
                Label("Новый чат", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .tideActionStyle()
            .keyboardShortcut("n", modifiers: .command)
            .disabled(model.isRunning || model.isPreparingWorktree)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            ScrollView {
                let groups = Dictionary(grouping: model.sessions, by: \.projectPath)
                let pinned = model.sessions.filter { $0.pinned == true }
                LazyVStack(alignment: .leading, spacing: 15) {
                    if !pinned.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(pinned) { sessionRow($0, compact: true) }
                            }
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
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .disabled(model.isRunning || model.isPreparingWorktree)
            .frame(minHeight: 0, maxHeight: .infinity)
            .layoutPriority(1)

            HStack(spacing: 12) {
                Button { model.showSettings = true } label: {
                    Label("Настройки", systemImage: "gearshape")
                }
                .tideActionStyle()
                Spacer()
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
        return ScrollViewReader { proxy in
            ScrollView {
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
                        .frame(height: 1)
                        .id("feed-bottom")
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 30)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
                .background(alignment: .topLeading) {
                    ScrollActivityObserver(
                        onWheel: scrollActivity.recordWheel,
                        onBottomChange: scrollActivity.setAtBottom
                    )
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
                            ScrollToBottomControl(activity: scrollActivity) {
                                scrollActivity.setAtBottom(true)
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo("feed-bottom", anchor: .bottom)
                                }
                            }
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
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onChange(of: model.activeUserMessageID) { id in
                if id != nil {
                    scrollActivity.setAtBottom(true)
                    proxy.scrollTo("feed-bottom", anchor: .bottom)
                }
            }
            .onChange(of: rows.last?.id) { id in
                if id != nil, scrollActivity.isAtBottom, !scrollActivity.isRecent, model.approval == nil {
                    proxy.scrollTo("feed-bottom", anchor: .bottom)
                }
            }
            .onChange(of: session.messages.last?.text) { _ in
                if model.isRunning, scrollActivity.isAtBottom, !scrollActivity.isRecent, model.approval == nil {
                    proxy.scrollTo("feed-bottom", anchor: .bottom)
                }
            }
            .task(id: session.id) {
                scrollActivity.setAtBottom(true)
                proxy.scrollTo("feed-bottom", anchor: .bottom)
            }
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

// Only the arrow observes this object. Auto-follow reads it when the chat changes.
private final class UserScrollActivity: ObservableObject {
    @Published private(set) var isAtBottom = true
    private var lastWheel = -Double.infinity

    func setAtBottom(_ value: Bool) {
        if value != isAtBottom { isAtBottom = value }
    }

    func recordWheel() { lastWheel = ProcessInfo.processInfo.systemUptime }
    var isRecent: Bool { ProcessInfo.processInfo.systemUptime - lastWheel < 0.25 }
}

private struct ScrollToBottomControl: View {
    @ObservedObject var activity: UserScrollActivity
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
    let onWheel: () -> Void
    let onBottomChange: (Bool) -> Void

    final class Coordinator {
        var wheelMonitor: Any?
        var boundsObserver: NSObjectProtocol?
        var onWheel: () -> Void
        var onBottomChange: (Bool) -> Void
        weak var observedScrollView: NSScrollView?

        init(onWheel: @escaping () -> Void, onBottomChange: @escaping (Bool) -> Void) {
            self.onWheel = onWheel
            self.onBottomChange = onBottomChange
        }

        func attach(from view: NSView) {
            var current: NSView? = view
            while let parent = current?.superview {
                if let scroll = parent as? NSScrollView {
                    if observedScrollView !== scroll {
                        detachBoundsObserver()
                        observedScrollView = scroll
                        scroll.contentView.postsBoundsChangedNotifications = true
                        boundsObserver = NotificationCenter.default.addObserver(
                            forName: NSView.boundsDidChangeNotification,
                            object: scroll.contentView,
                            queue: .main
                        ) { [weak self, weak scroll] _ in
                            guard let self, let scroll, let doc = scroll.documentView else { return }
                            let clip = scroll.contentView
                            let bottom = doc.frame.maxY + clip.contentInsets.bottom
                            self.onBottomChange(bottom - clip.bounds.maxY <= 24)
                        }
                    }
                    return
                }
                current = parent
            }
        }

        private func detachBoundsObserver() {
            boundsObserver.map(NotificationCenter.default.removeObserver)
            boundsObserver = nil
        }

        deinit {
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
            detachBoundsObserver()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onWheel: onWheel, onBottomChange: onBottomChange)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak coordinator] event in
            if let scroll = coordinator?.observedScrollView, let window = scroll.window,
               event.window === window, scroll.visibleRect.contains(scroll.convert(event.locationInWindow, from: nil)),
               abs(event.scrollingDeltaY) > 0.1 || abs(event.deltaY) > 0.1 {
                coordinator?.onWheel()
            }
            return event
        }
        DispatchQueue.main.async {
            context.coordinator.attach(from: view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onWheel = onWheel
        context.coordinator.onBottomChange = onBottomChange
        context.coordinator.attach(from: nsView)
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
            Label(request.title, systemImage: request.isEdit ? "doc.text" : "terminal")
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
            .frame(height: min(180, CGFloat(request.bodyText.components(separatedBy: "\n").count) * 17 + 26))
            .background(Color.primary.opacity(0.045))
            HStack {
                Image(systemName: "shield.lefthalf.filled").foregroundStyle(.secondary)
                Text(request.isEdit ? "Разрешить правку файла?" : "Разрешить команду?").font(.subheadline).foregroundStyle(.secondary)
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

struct SettingsSheet: View {
    @ObservedObject var model: AppModel
    @ObservedObject var harness: HarnessSupport
    @Binding var showHarnessInfo: Bool
    @State private var draft: ModelSettingsDraft
    @State private var searchDraft: WebSearchDraft
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("dictationLanguage") private var dictationLanguage = "ru-RU"
    @Environment(\.colorScheme) private var scheme

    init(model: AppModel, harness: HarnessSupport, showHarnessInfo: Binding<Bool>) {
        self.model = model
        self.harness = harness
        self._showHarnessInfo = showHarnessInfo
        self._draft = State(initialValue: model.modelSettingsDraft())
        self._searchDraft = State(initialValue: WebSearchDraft.load())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Настройки").font(.title2.weight(.semibold))
                Spacer()
                projectImage(scheme == .dark ? "lang_dark" : "lang_light")
                    .resizable().scaledToFit().frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                Text("Русский").font(.caption).foregroundStyle(.secondary)
            }
            Form {
                Section("Модель") {
                    Picker("Провайдер", selection: $draft.useFreeModel) {
                        Text("Авто · бесплатные модели").tag(true)
                        Text("Свой endpoint").tag(false)
                    }
                    if !draft.useFreeModel {
                        TextField("URL chat completions", text: $draft.endpoint)
                            .textFieldStyle(.roundedBorder)
                        TextField("Название модели", text: $draft.modelName)
                            .textFieldStyle(.roundedBorder)
                        SecureField("API-ключ, если нужен", text: $draft.apiKey)
                            .textFieldStyle(.roundedBorder)
                        Toggle("Модель поддерживает reasoning_effort", isOn: $draft.supportsReasoningEffort)
                        Text("Включите, если провайдер поддерживает значения low, medium и high. Для XHigh передаётся high.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Например, http://localhost:11434/v1/chat/completions")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Frontier-модель") {
                    TextField("URL chat completions", text: $draft.frontierEndpoint)
                        .textFieldStyle(.roundedBorder)
                    TextField("Название модели", text: $draft.frontierModel)
                        .textFieldStyle(.roundedBorder)
                    SecureField("API-ключ, если нужен", text: $draft.frontierAPIKey)
                        .textFieldStyle(.roundedBorder)
                    Toggle("Модель поддерживает reasoning_effort", isOn: $draft.supportsFrontierReasoningEffort)
                    Text("Второе место: строгая модель, которой основной агент передаёт самодостаточные брифы. Пустой URL — выключено.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                WebSearchSettingsSection(draft: $searchDraft)
                Section("Ввод") {
                    Picker("Язык диктовки", selection: $dictationLanguage) {
                        Text("Русский").tag("ru-RU")
                        Text("English").tag("en-US")
                    }
                }
                Section("Режимы агента") {
                    HStack {
                        Text("Harness²")
                        Button { showHarnessInfo = true } label: { Image(systemName: "info.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("О Harness²")
                        Spacer()
                        Toggle("Harness²", isOn: Binding(get: { harness.enabled }, set: { harness.setEnabled($0) }))
                            .labelsHidden()
                            .disabled(model.selectedSession?.project == nil)
                    }
                    if model.selectedSession?.project == nil {
                        Text("Harness² доступен в чате с папкой проекта.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if harness.enabled {
                        if !harness.status.isEmpty {
                            Text(harness.status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Оформление") {
                    Picker("Тема", selection: $appearance) {
                        Text("Системная").tag("system")
                        Text("Светлая").tag("light")
                        Text("Тёмная").tag("dark")
                    }
                    .pickerStyle(.segmented)
                    TideAccentPicker()
                    Text("Применяется сразу.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Закрыть") { model.showSettings = false }
                Button("Сохранить") { model.saveSettings(draft, searchDraft: searchDraft) }.tideActionStyle(prominent: true)
            }
        }
        .padding(24)
        .frame(width: 590, height: 630)
        .sheet(isPresented: $showHarnessInfo) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Что такое Harness²?").font(.title2.weight(.semibold))
                Text("С Harness² агент пробует разные инструкции и навыки на копиях задач. Если новый подход помогает, агент применяет его в следующих задачах. Например, так он может найти более быстрый способ обнаружить причину ошибки сборки.")
                Text("Проверки требуют дополнительных запросов к модели. Если выключить Harness², проверки остановятся и агент вернётся к стандартным инструкциям и навыкам.")
                HStack {
                    Spacer()
                    Button("Закрыть") { showHarnessInfo = false }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(24).frame(width: 500)
        }
    }

}
