import AppKit
import Combine
import SwiftUI

@main
struct WBFSApp: App {
    @AppStorage("appearanceTheme") private var theme: AppTheme = .green
    @StateObject private var tutorial = TutorialController()

    var body: some Scene {
        Window("Wii WBFS", id: "main") {
            ConverterView(theme: theme, tutorial: tutorial)
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 925, height: 636)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        Settings {
            ThemeSettings(theme: $theme, tutorial: tutorial)
        }
    }
}

enum AppTheme: String, CaseIterable {
    case green, wii, gameCube, wiiU

    var title: String {
        switch self {
        case .green: "Зелёная"
        case .wii: "Nintendo Wii"
        case .gameCube: "GameCube"
        case .wiiU: "Wii U"
        }
    }

    var corner: CGFloat {
        switch self {
        case .green: 13
        case .wii: 17
        case .gameCube: 8
        case .wiiU: 12
        }
    }
}

struct Palette {
    private struct Colors {
        let canvas: UInt32
        let side: UInt32
        let panel: UInt32
        let ink: UInt32
        let muted: UInt32
        let action: UInt32
        let accent: UInt32
    }

    let theme: AppTheme
    let dark: Bool
    let highContrast: Bool
    private let colors: Colors

    init(theme: AppTheme, dark: Bool, highContrast: Bool) {
        self.theme = theme
        self.dark = dark
        self.highContrast = highContrast
        colors = switch (theme, dark) {
        case (.green, false):
            Colors(canvas: 0xF8FAF9, side: 0xEBF3F0, panel: 0xFFFFFF, ink: 0x132925,
                   muted: 0x4A5E59, action: 0x17634F, accent: 0x17634F)
        case (.green, true):
            Colors(canvas: 0x131B1C, side: 0x1A2425, panel: 0x212B2D, ink: 0xEDF7F5,
                   muted: 0xB0C4BF, action: 0x17634F, accent: 0x85DBB8)
        case (.wii, false):
            Colors(canvas: 0xF7FBFD, side: 0xE7F2F8, panel: 0xFFFFFF, ink: 0x172D3E,
                   muted: 0x415969, action: 0x14648D, accent: 0x14648D)
        case (.wii, true):
            Colors(canvas: 0x101D27, side: 0x142733, panel: 0x1B3040, ink: 0xE9F7FF,
                   muted: 0xB7D1E1, action: 0x14648D, accent: 0x87D9FF)
        case (.gameCube, false):
            Colors(canvas: 0xF0EEF8, side: 0xE4DDF3, panel: 0xFCFAFF, ink: 0x261943,
                   muted: 0x51426F, action: 0x56369A, accent: 0x56369A)
        case (.gameCube, true):
            Colors(canvas: 0x171129, side: 0x211738, panel: 0x2C2147, ink: 0xF3EBFF,
                   muted: 0xCBBDE7, action: 0x623EAA, accent: 0xCBB4FF)
        case (.wiiU, false):
            Colors(canvas: 0xF0F6FD, side: 0xE5EFFB, panel: 0xFBFDFF, ink: 0x142A48,
                   muted: 0x395578, action: 0x2459A1, accent: 0x2459A1)
        case (.wiiU, true):
            Colors(canvas: 0x101D33, side: 0x152747, panel: 0x21385B, ink: 0xEBF5FF,
                   muted: 0xB9CAE2, action: 0x26599E, accent: 0xA3C7FF)
        }
    }

    var sidebar: Palette {
        theme == .wiiU && !dark ? Palette(theme: theme, dark: true, highContrast: highContrast) : self
    }

    var canvas: Color { color(colors.canvas) }
    var side: Color { color(colors.side) }
    var panel: Color { color(colors.panel) }
    var ink: Color { color(colors.ink) }
    var muted: Color { highContrast ? ink : color(colors.muted) }
    var line: Color { ink.opacity(highContrast ? 0.65 : dark ? 0.18 : 0.15) }
    var action: Color { color(colors.action) }
    var accent: Color { color(colors.accent) }
    var subtleAccent: Color { accent.opacity(dark ? 0.13 : 0.085) }
    var success: Color { color(dark ? 0x9BE4BB : 0x22684B) }
    var warning: Color { color(dark ? 0xFFBC9C : 0x9E3B24) }

    private func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
              blue: Double(rgb & 0xFF) / 255)
    }
}

struct ThemeSettings: View {
    @Binding var theme: AppTheme
    var tutorial: TutorialController? = nil
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focusedTheme: AppTheme?

    private var palette: Palette {
        Palette(theme: theme, dark: colorScheme == .dark, highContrast: contrast == .increased)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Оформление")
                .font(.system(size: 23, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(AppTheme.allCases, id: \.self) { option in
                    themeButton(option)
                }
            }
            if let tutorial {
                Divider()
                Button {
                    if NSApp.keyWindow?.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" {
                        NSApp.keyWindow?.close()
                    }
                    openWindow(id: "main")
                    tutorial.start()
                } label: {
                    Label("Показать обучение", systemImage: "play.circle")
                }
            }
        }
        .padding(24)
        .frame(width: 450)
        .foregroundStyle(palette.ink)
        .background(palette.canvas)
    }

    private func themeButton(_ option: AppTheme) -> some View {
        let chosen = theme == option
        return Button {
            theme = option
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                ThemeSample(palette: Palette(theme: option, dark: palette.dark, highContrast: palette.highContrast))
                    .accessibilityHidden(true)
                HStack(spacing: 8) {
                    Text(option.title)
                        .font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 4)
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chosen ? palette.accent : palette.muted)
                        .accessibilityHidden(true)
                }
            }
            .padding(9)
            .background { RaisedSurface(palette: palette, radius: 12) }
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(chosen || focusedTheme == option ? palette.accent : palette.line,
                              lineWidth: chosen || focusedTheme == option ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedTheme, equals: option)
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
    }
}

private struct ThemeSample: View {
    let palette: Palette

    var body: some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 7) {
                Capsule().fill(palette.sidebar.ink).frame(width: 33, height: 4)
                Capsule().fill(palette.sidebar.accent).frame(width: 21, height: 4)
                RaisedSurface(palette: palette, radius: 4)
                    .frame(width: 43, height: 15)
            }
            .padding(.leading, 11)
            Spacer(minLength: 0)
            ConsoleArt(theme: palette.theme)
                .foregroundStyle(palette.accent)
                .frame(width: 83, height: 59)
                .padding(.trailing, 9)
        }
        .frame(height: 65)
        .background { ThemeBackdrop(palette: palette.sidebar, sidebar: true) }
        .foregroundStyle(palette.sidebar.accent)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(palette.line))
    }
}

struct ConverterView: View {
    let theme: AppTheme
    @State private var returnToLibraryAfterTutorial = false
    @StateObject private var model: ConverterModel
    @ObservedObject private var tutorial: TutorialController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(theme: AppTheme = .green, model: ConverterModel = ConverterModel(),
         tutorial: TutorialController = TutorialController()) {
        self.theme = theme
        self.tutorial = tutorial
        _model = StateObject(wrappedValue: model)
    }

    private var palette: Palette {
        Palette(theme: theme, dark: colorScheme == .dark, highContrast: contrast == .increased)
    }

    private var showingTutorial: Bool {
        tutorial.step != nil && !model.busy && model.prepareConflict == nil && model.spacePrompt == nil
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 236)
            Rectangle().fill(palette.line).frame(width: 1)
            VStack(spacing: 0) {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 25) {
                            pageTitle
                            operationPicker
                            if model.showingLibrary {
                                LocalGamesView(model: model, palette: palette)
                            } else if model.mode == .sync, let card = model.activeCard {
                                if model.importingToCard {
                                    HStack {
                                        if model.importFiles.isEmpty {
                                            Text(model.source?.lastPathComponent ?? "").bold()
                                        } else {
                                            Text("Выбрано файлов: \(model.importFiles.count)").bold()
                                        }
                                        Image(systemName: "arrow.right")
                                        Text(card.name)
                                        Spacer()
                                        Button("К списку игр") { model.showInstalled() }.disabled(model.busy)
                                    }
                                    if !model.importFiles.isEmpty {
                                        VStack(alignment: .leading, spacing: 4) {
                                            ForEach(model.importFiles, id: \.self) { file in
                                                Text(file.lastPathComponent).font(.callout)
                                            }
                                        }
                                    }
                                    tileOptions
                                } else {
                                    InstalledCardView(model: model, card: card, palette: palette)
                                        .id(card.cardID)
                                }
                            } else {
                                locations
                            }
                            if !model.showingLibrary {
                                if model.mode == .localize { localizationOptions }
                                else if model.mode != .doctor && model.mode != .sync { tileOptions }
                            }
                        }
                        .padding(.horizontal, 36)
                        .padding(.top, 42)
                        .padding(.bottom, 25)
                        .frame(maxWidth: 720)
                        .frame(maxWidth: .infinity)
                        .id("tutorial-top")
                    }
                    .clipped()
                    .task(id: showingTutorial) {
                        if showingTutorial { reader.scrollTo("tutorial-top", anchor: .top) }
                    }
                }
                Rectangle().fill(palette.line).frame(height: 1)
                if !model.showingLibrary && (model.mode != .sync || model.importingToCard) { footer }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .background { ThemeBackdrop(palette: palette) }
        }
        .foregroundStyle(palette.ink)
        .tint(palette.action)
        .frame(minWidth: 805, idealWidth: 925, minHeight: 550, idealHeight: 636)
        .disabled(showingTutorial)
        .accessibilityHidden(showingTutorial)
        .overlayPreferenceValue(TutorialAnchors.self) { anchors in
            if showingTutorial, let step = tutorial.step {
                TutorialOverlay(step: step, anchors: anchors, palette: palette,
                                onNext: tutorial.advance, onBack: tutorial.goBack, onFinish: tutorial.finish)
            }
        }
        .onAppear {
            model.refreshDrives()
            tutorial.showOnFirstLaunch()
        }
        .sheet(item: $model.discRequest) { request in
            DiscWriterView(request: request)
        }
        .sheet(item: $model.prepareConflict) { conflict in
            PrepareConflictSheet(conflict: conflict, palette: palette) { update in
                model.resolvePrepareConflict(conflict, update: update)
            }
        }
        .sheet(item: $model.spacePrompt) { prompt in
            CardSpaceSheet(prompt: prompt, palette: palette) { model.continueOnCard(with: $0) }
        }
        .sheet(item: $model.shownVerification) { report in
            GameDoctorSheet(report: report, palette: palette, localization: model.mode == .localize)
        }
        .onChange(of: tutorial.step) { step in
            if step != nil, model.showingLibrary {
                returnToLibraryAfterTutorial = true
                model.showingLibrary = false
            } else if step == nil, returnToLibraryAfterTutorial {
                model.showingLibrary = true
                returnToLibraryAfterTutorial = false
            }
        }
        .onReceive(volumeChanges) { _ in model.refreshDrives() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshDrives()
        }
    }

    private var volumeChanges: some Publisher<Notification, Never> {
        let center = NSWorkspace.shared.notificationCenter
        return Publishers.Merge3(
            center.publisher(for: NSWorkspace.didMountNotification),
            center.publisher(for: NSWorkspace.didUnmountNotification),
            center.publisher(for: NSWorkspace.didRenameVolumeNotification)
        )
        .debounce(for: .milliseconds(180), scheduler: RunLoop.main)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 23) {
            HStack(spacing: 11) {
                ConsoleArt(theme: theme)
                    .foregroundStyle(.white)
                    .frame(width: theme == .green ? 36 : 61, height: 40)
                    .background {
                        if theme == .green {
                            RaisedSurface(palette: palette.sidebar, radius: 11, prominent: true)
                        }
                    }
                    .accessibilityHidden(true)
                Text("Wii WBFS")
                    .font(.system(size: 20, weight: .semibold))
                    .tracking(-0.45)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 15)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 3) {
                        PlaceButton(title: "Мои игры", detail: nil, icon: "square.grid.2x2",
                                    active: model.showingLibrary, palette: palette.sidebar) {
                            model.clearMessage()
                            model.showingLibrary = true
                        }.disabled(model.busy)
                        PlaceButton(title: "Запись дисков", detail: nil, icon: "opticaldisc",
                                    active: false, palette: palette.sidebar) {
                            model.discRequest = DiscRequest(library: model.libraryAvailable ? model.libraryRoot : nil)
                        }.disabled(model.busy)
                        Menu {
                            ForEach(LibraryWindow.Tool.allCases, id: \.self) { tool in
                                Button(tool.title) { LibraryWindow.show(tool, libraryRoot: model.libraryAvailable ? model.libraryRoot : nil) }
                            }
                        } label: { Label("Инструменты", systemImage: "wrench.and.screwdriver") }
                            .disabled(model.busy)
                            .padding(.horizontal, 10)
                        sidebarTitle("Места")
                        place("Рабочий стол", icon: "desktopcomputer", directory: .desktopDirectory)
                        place("Загрузки", icon: "arrow.down.circle", directory: .downloadsDirectory)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            sidebarTitle("Накопители")
                            Spacer(minLength: 0)
                            Button {
                                model.refreshDrives(clearError: true)
                            } label: {
                                Label("Обновить", systemImage: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .keyboardShortcut("r", modifiers: .command)
                            .help("Обновить список накопителей")
                            .disabled(model.driveScanInProgress)
                            .padding(.trailing, 3)
                        }
                        if model.drives.isEmpty {
                            Text(model.driveScanInProgress || !model.hasScannedDrives
                                 ? "Проверяю накопители…"
                                 : "Подключи SD-карту или USB-накопитель.")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.sidebar.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(model.drives) { drive in
                                PlaceButton(
                                    title: drive.name, detail: drive.detail,
                                    icon: drive.network ? "network" : "externaldrive",
                                    active: model.mode == .sync ? drive.cardID != nil && drive.cardID == model.activeCardID : sourceIsOn(drive.url), palette: palette.sidebar
                                ) {
                                    if model.cards.contains(drive) { model.focusCard(drive) }
                                    else { model.selectSource(startingAt: drive.url) }
                                }
                                .disabled(model.busy)
                                .contextMenu {
                                    Button("Выбрать папку с играми…") { model.selectSource(startingAt: drive.url) }
                                        .disabled(model.busy)
                                    if model.mode == .transfer {
                                        Button("Переносить на этот накопитель") { model.setParent(drive.url) }
                                            .disabled(drive.readOnly || model.busy)
                                    } else if model.mode == .prepare || (model.mode == .localize && model.applyRussianPatch) {
                                        Button("Выбрать место для копии…") { model.selectParent(startingAt: drive.url) }
                                            .disabled(drive.readOnly || model.busy)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if #available(macOS 14.0, *) {
                SettingsLink {
                    Label("Оформление…", systemImage: "paintbrush")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.sidebar.accent)
                .help("Настройки оформления")
            }
        }
        .padding(.horizontal, 13)
        .padding(.top, 45)
        .padding(.bottom, 16)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(palette.sidebar.ink)
        .tint(palette.sidebar.accent)
        .environment(\.colorScheme, palette.sidebar.dark ? .dark : .light)
        .background { ThemeBackdrop(palette: palette.sidebar, sidebar: true) }
    }

    private func sidebarTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.sidebar.muted)
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, 11)
    }

    private func place(_ title: String, icon: String, directory: FileManager.SearchPathDirectory) -> some View {
        let url = FileManager.default.urls(for: directory, in: .userDomainMask).first
        return PlaceButton(title: title, detail: nil, icon: icon,
                           active: url.map(sourceIsOn) ?? false, palette: palette.sidebar) {
            model.showingLibrary = false
            model.selectSource(startingAt: url)
        }
        .disabled(model.busy)
    }

    private func sourceIsOn(_ root: URL) -> Bool {
        guard let path = model.source?.path else { return false }
        return path == root.path || path.hasPrefix(root.path + "/")
    }

    private var pageTitle: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                let title = switch model.mode {
                case .sync: "Игры на накопителе"
                case .transfer: "На накопитель"
                case .doctor: "Игровой доктор"
                case .localize: "Русификаторы"
                default: "Подготовка игр"
                }
                Text(model.showingLibrary ? "Мои игры" : title)
                    .font(.system(size: 35, weight: .semibold))
                    .tracking(-1.1)
                    .accessibilityAddTraits(.isHeader)
                let subtitle = switch model.mode {
                case .sync: model.activeCard?.name ?? ""
                case .doctor: "Проверка образов Wii и GameCube перед переносом."
                case .localize: "Проверка русского языка и установка перевода в отдельную копию."
                default: "Конвертация образов и создание плиток для меню Wii."
                }
                Text(model.showingLibrary ? model.libraryRoot.path : subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.muted)
            }
            if theme != .green {
                Spacer(minLength: 0)
                ConsoleArt(theme: theme)
                    .frame(width: 92, height: 62)
                    .padding(.horizontal, 8)
                    .background { RaisedSurface(palette: palette, radius: theme.corner, recessed: true) }
                    .accessibilityHidden(true)
            }
        }
    }

    private var operationPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                modeRow(BatchMode.allCases)
                    .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 4) {
                    modeRow([.prepare, .tilesOnly, .transfer])
                    modeRow([.sync, .doctor, .localize])
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { RaisedSurface(palette: palette, radius: theme.corner - 3, recessed: true) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Режим")

            if !model.showingLibrary {
                Text(modeDescription)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(model.busy)
    }

    private func modeRow(_ modes: [BatchMode]) -> some View {
        HStack(spacing: 4) {
            ForEach(modes.filter { !$0.writesToCard || !model.cards.isEmpty }, id: \.self) { mode in
                let title = switch mode {
                case .prepare: "Подготовить игры"
                case .tilesOnly: "Только плитки"
                case .transfer: "На накопитель"
                case .sync: "Игры на накопителе"
                case .doctor: "Игровой доктор"
                case .localize: "Русификаторы"
                }
                let selected = !model.showingLibrary && model.mode == mode
                Button {
                    model.showingLibrary = false
                    if mode == .sync, let card = model.activeCard { model.focusCard(card) }
                    else { model.mode = mode }
                } label: {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(selected ? Color.white : palette.ink)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 30)
                        .background {
                            if selected { RaisedSurface(palette: palette, radius: max(5, theme.corner - 6), prominent: true) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .opacity(model.busy ? 0.65 : 1)
                .tutorialTarget(.mode(mode))
            }
        }
    }

    private var modeDescription: String {
        switch model.mode {
        case .prepare: "Принимает ISO, WBFS и RVZ и собирает готовые игры в отдельную папку."
        case .tilesOnly: "Добавляет WAD в wad/\(model.tileStorage.folderName) внутри готовой папки. Образы остаются на месте."
        case .transfer: "Копирует готовые игры и WAD в корень выбранного накопителя."
        case .sync: "Выбери игру для проверки или удаления."
        case .doctor: "Можно проверить отдельный образ, готовую папку или всю SD-карту."
        case .localize: "Поддерживается Skyward Sword для Wii в версиях PAL и NTSC-U."
        }
    }

    private var locations: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle(model.mode.selectsImages ? "Что проверить" : "Папки")
            VStack(spacing: 0) {
                locationRow(
                    icon: model.mode.selectsImages ? "doc.text.magnifyingglass" : "folder",
                    label: sourceLabel,
                    title: model.source?.lastPathComponent ?? (model.mode.selectsImages ? "Образ или папка с играми" : "Папка с играми"),
                    detail: model.source?.deletingLastPathComponent().path,
                    button: "Выбрать…", shortcut: true,
                    action: { model.selectSource() }
                )
                if !model.mode.selectsImages && model.mode != .tilesOnly || model.mode == .localize && model.applyRussianPatch {
                    Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 59)
                    locationRow(
                        icon: model.mode.writesToCard ? "sdcard" : "folder.badge.plus",
                        label: model.mode.writesToCard ? "Корень накопителя" : "Куда сохранить",
                        title: currentOutput?.lastPathComponent ??
                            (model.mode.writesToCard ? "Выбери накопитель" : "Готовая копия"),
                        detail: model.destination?.path ??
                            (model.mode == .prepare || model.mode == .localize ? "По умолчанию рядом с исходником" : nil),
                        button: "Выбрать…", shortcut: false,
                        action: { model.selectParent() }
                    )
                }
            }
            .background { RaisedSurface(palette: palette, radius: theme.corner) }
            if model.mode == .prepare && model.customDestination && model.source != nil {
                Button("Вернуть расположение рядом с исходной папкой") { model.useSiblingFolder() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.accent)
                    .padding(.leading, 2)
            }
        }
        .disabled(model.busy)
    }

    private var sourceLabel: String {
        switch model.mode {
        case .doctor, .localize: "Файл или папка"
        case .prepare, .sync: "Исходная папка"
        case .tilesOnly, .transfer: "Готовая папка"
        }
    }

    private var currentOutput: URL? {
        if case let .done(result) = model.status { return result.folder }
        return model.output
    }

    private func locationRow(icon: String, label: String, title: String, detail: String?,
                             button: String, shortcut: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 13) {
            iconBadge(icon)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.muted)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).help(title)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1).truncationMode(.middle).help(detail)
                }
            }
            Spacer(minLength: 10)
            if shortcut {
                Button(button, action: action)
                    .keyboardShortcut("o", modifiers: .command)
                    .tutorialTarget(.source)
            } else {
                Button(button, action: action)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 66)
    }

    private var tileOptionTitle: String {
        model.mode.writesToCard ? "Создать недостающие плитки" : "Создать плитки для меню Wii"
    }

    private var tileToggle: Binding<Bool> {
        switch model.mode {
        case .sync: $model.syncTiles
        case .transfer: $model.createMissingTiles
        default: $model.createTiles
        }
    }

    private var localizationOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Параметры перевода")
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Применить найденный перевод", isOn: $model.applyRussianPatch)
                    .font(.system(size: 13, weight: .semibold))
                Text("Игры с русским текстом пропускаются. Если язык подтвердить нельзя, приложение сообщит об этом в отчёте.")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if model.applyRussianPatch {
                    Divider()
                    HStack {
                        Text(model.russianArchive?.lastPathComponent ?? "Архив Zelda64rus 1.1 скачивается при необходимости")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if model.russianArchive != nil {
                            Button("Сбросить") { model.resetRussianArchive() }
                        }
                        Button("Выбрать архив…") { model.selectRussianArchive() }
                    }
                }
                Link("Страница перевода Zelda64rus", destination: SkywardRussianPatch.page)
                    .font(.system(size: 12))
            }
            .padding(14)
            .background { RaisedSurface(palette: palette, radius: theme.corner) }
        }
        .disabled(model.busy)
    }

    private var tileOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Параметры")
            VStack(alignment: .leading, spacing: 0) {
                if model.mode == .prepare {
                    HStack(spacing: 13) {
                        iconBadge("stethoscope")
                        Toggle(isOn: $model.verifyPrepared) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Проверить игры").font(.system(size: 14, weight: .semibold))
                                Text("Проверка готовых образов перед сохранением папки.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.muted)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    .padding(14)
                    Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 59)
                }
                if model.mode != .tilesOnly {
                    HStack(spacing: 13) {
                        iconBadge("square.grid.2x2")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tileOptionTitle).font(.system(size: 14, weight: .semibold))
                            Text(model.mode.writesToCard
                                 ? (model.needsTileBuilder ? "Готовые плитки выбранного типа переносятся с играми."
                                        : "Готовые плитки переносятся с играми.")
                                 : "Отдельный ярлык для каждой игры.")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Toggle(tileOptionTitle, isOn: tileToggle)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel(tileOptionTitle)
                    }
                    .padding(14)
                }
                if model.needsTileBuilder {
                    if model.mode != .tilesOnly {
                        Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 59)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Загрузчик плиток", selection: Binding(
                            get: { model.tileStorage.usesCFG },
                            set: { model.tileStorage = .route(cfg: $0, usb: model.tileStorage.usesUSB) }
                        )) {
                            Text("USB Loader GX").tag(false)
                            Text("CFG USB Loader").tag(true)
                        }
                        .pickerStyle(.segmented)
                        Picker("Откуда запускать игры", selection: Binding(
                            get: { model.tileStorage.usesUSB },
                            set: { model.tileStorage = .route(cfg: model.tileStorage.usesCFG, usb: $0) }
                        )) {
                            Text("SD-карта").tag(false)
                            Text("USB-флешка").tag(true)
                        }
                        .pickerStyle(.segmented)
                        if model.tileStorage.usesCFG {
                            Text("Только игры Wii на первом разделе FAT32. Для запуска нужен apps/USBLoader/boot.dol. Плитки появятся в wad/\(model.tileStorage.folderName). Для GameCube выбери GX.")
                                .font(.system(size: 12)).foregroundStyle(palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            let hasKey = model.hasKeyFile
                            Text(hasKey ? "Ключ BootMii найден" : "Подключи SD-карту с keys.bin или выбери файл на Mac.")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 12)
                            Button(hasKey ? "Выбрать другой…" : "Выбрать keys.bin…") { model.selectKey() }
                        }
                    }
                    .padding(.leading, model.mode == .tilesOnly ? 14 : 59)
                    .padding(.trailing, 14)
                    .padding(.vertical, 10)
                }
            }
            .background { RaisedSurface(palette: palette, radius: theme.corner) }
        }
        .disabled(model.busy)
    }

    private func iconBadge(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(palette.accent)
            .frame(width: 32, height: 32)
            .background(palette.subtleAccent, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            status
            HStack(spacing: 10) {
                if case .error = model.status {
                    Button("Сбросить ошибку") { model.clearMessage() }
                        .buttonStyle(.borderless)
                        .foregroundStyle(palette.accent)
                }
                Spacer()
                if let report = model.verificationReport {
                    Button(model.mode == .localize ? "Отчёт о переводах" : "Отчёт о проверке") { model.shownVerification = report }
                        .controlSize(.large)
                }
                if case let .done(result) = model.status {
                    Button("Показать в Finder") { NSWorkspace.shared.open(result.folder) }
                        .controlSize(.large)
                }
                if case let .localized(result) = model.status, let output = result.output {
                    Button("Показать в Finder") { NSWorkspace.shared.open(output) }
                        .controlSize(.large)
                }
                if model.busy {
                    Button("Отменить") { model.cancel() }
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isCancelling)
                } else {
                    Button { model.convert() } label: {
                        Label(retryTitle, systemImage: "arrow.right")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 7)
                    }
                    .buttonStyle(GlassButtonStyle(palette: palette))
                    .disabled(!model.canConvert)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 15)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(colors: [palette.panel, palette.side], startPoint: .top, endPoint: .bottom)
        }
    }

    private var isCancelling: Bool {
        if case .cancelling = model.status { return true }
        return false
    }

    private var retryTitle: String {
        if case .error = model.status { return "Повторить" }
        switch model.mode {
        case .prepare: return "Преобразовать"
        case .tilesOnly: return "Создать плитки"
        case .transfer: return "Скопировать на накопитель"
        case .sync: return "Обновить накопитель"
        case .doctor: return "Проверить"
        case .localize: return model.applyRussianPatch ? "Проверить и применить" : "Проверить язык"
        }
    }

    @ViewBuilder private var status: some View {
        switch model.status {
        case .idle:
            let message = model.mode == .prepare
                ? "Готовые файлы подходят для FAT32. Исходники сохраняются."
                : model.mode == .sync ? "Обновляются только файлы из выбранной папки. Остальные игры и apps сохраняются."
                    : model.mode == .doctor ? "Целостность образов проверяется на Mac. Запуск проверяется на Wii."
                        : model.mode == .localize ? "Сначала проверяется язык образа. Исходные файлы сохраняются."
                            : "Существующие файлы сохраняются."
            statusLine("checkmark.shield", message, tint: palette.muted)
        case let .running(progress):
            BatchProgressView(progress: progress, placeholder: "Проверяю папки и файлы…", palette: palette)
        case .cancelling:
            statusLine("stop.circle", model.mode == .doctor ? "Останавливаю проверку…" : "Отменяю и убираю незавершённую копию…",
                       tint: palette.muted)
        case .cancelled:
            let message = model.mode.writesToCard ? "Остановлено. Завершённые игры уже на накопителе."
                : "Отменено. Можно изменить папки или запустить заново."
            statusLine("xmark.circle", message, tint: palette.muted)
        case let .done(result):
            let size = ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file)
            VStack(alignment: .leading, spacing: 4) {
                let completion = result.bytes == 0 && (model.mode != .prepare || result.skippedExisting > 0) &&
                    result.tiles?.errors.isEmpty != false
                    ? "Готово · Новых файлов нет"
                    : "Готово · \(size)"
                statusLine("checkmark.circle.fill", completion, tint: palette.success)
                let copies = result.copiedWii + result.gameCube + result.other
                let tiles = result.tiles?.installedFiles ?? 0
                let summary = switch model.mode {
                case .prepare: "Преобразовано: \(result.converted) · Скопировано: \(copies)" +
                    (result.skippedExisting > 0 ? " · Пропущено: \(result.skippedExisting)" : "") +
                    (result.tiles == nil ? "" : " · Плиток для YAWM: \(tiles)")
                case .tilesOnly: "Создано плиток: \(tiles)"
                case .transfer: "Перенесено игр: \(copies) · Плиток: \(tiles)"
                case .sync: "Преобразовано: \(result.converted) · Скопировано: \(copies) · Плиток: \(tiles)"
                case .doctor, .localize: ""
                }
                Text(summary + (result.memoryCardsCreated > 0 ? " · Карт памяти: \(result.memoryCardsCreated)" : ""))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                if result.savesCopied > 0 { Text("Перенесено сохранений: " + String(result.savesCopied)) }
                ForEach(result.saveBackups, id: \.self) { path in
                    Text("Предыдущее сохранение: " + path).font(.caption).textSelection(.enabled)
                }
                if !result.memoryCardWarnings.isEmpty {
                    Text(result.memoryCardWarnings.joined(separator: "\n"))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.warning)
                        .textSelection(.enabled)
                }
                if let tiles = result.tiles, tiles.standardBanners > 0 {
                    Text("Плиток со стандартной картинкой загрузчика: \(tiles.standardBanners)")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                }
                if let tiles = result.tiles, !tiles.errors.isEmpty {
                    statusLine("exclamationmark.circle", "Ошибок плиток: \(tiles.errors.count). Отчёт в папке WAD.", tint: palette.warning)
                }
            }
        case let .diagnosed(report):
            VStack(alignment: .leading, spacing: 4) {
                let hasFailures = report.failed > 0
                let heading = model.mode == .prepare ? "Папка не сохранена" : "Проверка завершена"
                statusLine(hasFailures ? "exclamationmark.triangle" : "checkmark.circle",
                           heading + " · " + report.summary, tint: hasFailures ? palette.warning : palette.success)
                if let first = report.findings.first(where: { $0.outcome == .failed }) {
                    Text(first.file)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        case let .localized(result):
            let failed = result.report.failed > 0
            VStack(alignment: .leading, spacing: 4) {
                statusLine(failed ? "exclamationmark.triangle" : "checkmark.circle",
                           "Проверка языка завершена · " + result.report.summary,
                           tint: failed ? palette.warning : palette.success)
                if result.report.findings.count == 1, let finding = result.report.findings.first {
                    Text(finding.checks).font(.system(size: 12)).foregroundStyle(palette.muted)
                }
            }
        case let .error(message):
            VStack(alignment: .leading, spacing: 4) {
                statusLine("exclamationmark.triangle.fill", "Не удалось завершить операцию", tint: palette.warning)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .lineLimit(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if model.mode.writesToCard {
                    Text("При повторе готовые копии будут пропущены.")
                        .font(.system(size: 12)).foregroundStyle(palette.muted)
                }
            }
        }
    }

    private func statusLine(_ image: String, _ message: String, tint: Color) -> some View {
        Label(message, systemImage: image)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
    }
}

struct BatchProgressView: View {
    let progress: BatchProgress?
    let placeholder: String
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(progress?.activity ?? placeholder)
                    .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let progress, progress.total > 0 {
                    Text("\(progress.completed) из \(progress.total)")
                        .font(.caption.monospacedDigit()).foregroundStyle(palette.muted)
                }
            }
            if let file = progress?.file {
                ProgressView(value: file.size == 0 ? 1 : Double(file.written) / Double(file.size))
                    .accessibilityLabel("Копирование файла")
                Text("Скопировано \(megabytes(file.written)) из \(megabytes(file.size)) МБ · Осталось \(megabytes(file.size - file.written)) МБ")
                    .font(.caption.monospacedDigit()).foregroundStyle(palette.muted)
            } else if let progress, progress.total > 0, progress.completed > 0 {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    .accessibilityLabel("Ход операции")
            } else {
                ProgressView().accessibilityLabel(progress?.activity ?? placeholder)
            }
        }
        .progressViewStyle(.linear)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func megabytes(_ bytes: Int64) -> String {
        (Double(bytes) / 1_000_000).formatted(.number.locale(Locale(identifier: "ru_RU")).precision(.fractionLength(0...2)))
    }
}

private struct PrepareConflictSheet: View {
    let conflict: PrepareConflict
    let palette: Palette
    let decide: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Папка WBFS уже существует", systemImage: "folder.badge.questionmark")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(conflict.existing.lastPathComponent)
                .font(.system(size: 14, weight: .semibold))
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 7) {
                Text("Обновить папку — добавить новые игры и пропустить уже сохранённые.")
                Text("Создать копию — подготовить все игры в папку «\(conflict.next.lastPathComponent)».")
            }
            .foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Создать новую") { decide(false) }
                Button("Обновить папку") { decide(true) }
                    .buttonStyle(GlassButtonStyle(palette: palette))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(23)
        .frame(width: 505)
        .foregroundStyle(palette.ink)
        .background { ThemeBackdrop(palette: palette) }
    }
}

private struct GameDoctorSheet: View {
    let report: GameDoctorReport
    let palette: Palette
    let localization: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(localization ? "Отчёт о переводах" : "Отчёт о проверке")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(report.summary)
                    .font(.subheadline)
                    .foregroundStyle(palette.muted)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(GameDoctorFinding.Outcome.reportOrder, id: \.self) { outcome in
                        ForEach(report.findings.filter { $0.outcome == outcome }) { finding in
                            findingRow(finding)
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
            .background(palette.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.line))
            HStack {
                Text("Запуск и управление проверяются на Wii.")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                Spacer()
                Button("Готово") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 590, height: 455)
        .foregroundStyle(palette.ink)
        .background(palette.canvas)
    }

    private func findingRow(_ finding: GameDoctorFinding) -> some View {
        let (icon, label, tint): (String, String, Color) = switch finding.outcome {
        case .passed: ("checkmark.circle", "Проверено", palette.success)
        case .notes: ("info.circle", "С примечанием", palette.muted)
        case .skipped: ("minus.circle", "Пропущено", palette.warning)
        case .failed: ("exclamationmark.triangle", "Ошибка", palette.warning)
        }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(label, systemImage: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                Text(finding.title).font(.system(size: 14, weight: .semibold))
            }
            Text(finding.file)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.muted)
                .textSelection(.enabled)
            Text(finding.checks)
                .font(.system(size: 12))
                .textSelection(.enabled)
            ForEach(finding.notes, id: \.self) { note in
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
    }
}

private struct CardSpaceSheet: View {
    private enum Status: String, CaseIterable {
        case all = "Все игры"
        case pending = "К записи"
        case ready = "Уже на карте"
        case different = "Другой образ"

        init(_ game: CardGameChoice) {
            self = game.differentImage ? .different : (game.bytes > 0 ? .pending : .ready)
        }
    }

    private final class Selection: ObservableObject {
        @Published var ids: Set<String>
        @Published var query = ""
        @Published var status = Status.all
        @Published var showCovers = false
        @Published var names: [String: String] = [:]

        @MainActor func loadNames() async {
            guard showCovers, names.isEmpty, let url = URL(string: "https://www.gametdb.com/titles.txt?LANG=RU") else { return }
            let request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 10)
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8), !Task.isCancelled else { return }
            var result: [String: String] = [:]
            for line in text.split(whereSeparator: \.isNewline) {
                guard let separator = line.range(of: " = ") else { continue }
                let id = String(line[..<separator.lowerBound])
                let title = String(line[separator.upperBound...])
                if id != "TITLES", Batch.isGameID(id), !title.isEmpty, title.count <= 240 { result[id] = title }
            }
            names = result
        }

        func displayName(_ game: CardGameChoice) -> String {
            showCovers ? names[game.id] ?? game.title : game.title
        }

        init(_ ids: Set<String>) { self.ids = ids }
    }

    let prompt: CardSpacePrompt
    let palette: Palette
    let onContinue: (Set<String>) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var selection: Selection

    private var visibleGames: [CardGameChoice] {
        prompt.games.filter { game in
            (selection.status == .all || selection.status == Status(game)) &&
            (selection.query.isEmpty || "\(game.title) \(selection.displayName(game)) \(game.id) \(game.platform)".localizedCaseInsensitiveContains(selection.query))
        }
    }

    init(prompt: CardSpacePrompt, palette: Palette, onContinue: @escaping (Set<String>) -> Void) {
        self.prompt = prompt
        self.palette = palette
        self.onContinue = onContinue
        _selection = StateObject(wrappedValue: Selection(prompt.selected))
    }

    private var required: Int64 { prompt.required(for: selection.ids) }
    private var fits: Bool { required <= prompt.available }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.required(for: prompt.selected) > prompt.available ? "На карте не хватает места" : "Игры для переноса")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Выбери игры, которые хочешь перенести. Сними галочки с остальных.")
                .foregroundStyle(palette.muted)

            HStack {
                LabeledContent("Свободно", value: storage(prompt.available))
                Spacer(minLength: 24)
                LabeledContent("Выбрано", value: storage(required))
                    .foregroundStyle(fits ? palette.ink : palette.warning)
            }
            .font(.callout.monospacedDigit())

            HStack {
                TextField("Поиск по названию, ID или консоли", text: $selection.query)
                Toggle("Названия и обложки GameTDB", isOn: $selection.showCovers)
                    .toggleStyle(.checkbox)
                    .task(id: selection.showCovers) { await selection.loadNames() }
            }
            HStack {
                Picker("Показать", selection: $selection.status) {
                    ForEach(Status.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .accessibilityLabel("Статус переноса")
                .fixedSize()
                Button("Выбрать показанные") { selection.ids.formUnion(visibleGames.filter { !$0.differentImage }.map(\.id)) }
                Button("Снять показанные") { selection.ids.subtract(visibleGames.map(\.id)) }
                Spacer()
                Text("Выбрано игр: \(selection.ids.count)")
            }
            .font(.callout)

            List(visibleGames) { game in
                Toggle(isOn: Binding(
                    get: { selection.ids.contains(game.id) },
                    set: { checked in
                        if checked { selection.ids.insert(game.id) }
                        else { selection.ids.remove(game.id) }
                    }
                )) {
                    HStack {
                        if selection.showCovers {
                            let region = game.id.dropFirst(3).first
                            let language = region == "E" ? "US" : region == "J" ? "JA" : "EN"
                            AsyncImage(url: URL(string: "https://art.gametdb.com/wii/cover/\(language)/\(game.id).png")) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFit()
                                } else {
                                    Image(systemName: "opticaldisc").foregroundStyle(palette.muted)
                                }
                            }
                            .frame(width: 36, height: 50)
                            .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading) {
                            Text(selection.displayName(game))
                            Text("\(game.platform) · \(game.id)").font(.caption).foregroundStyle(palette.muted)
                        }
                        Spacer(minLength: 12)
                        Text(game.differentImage ? "Другой образ" : (game.bytes == 0 ? "Уже на карте" : storage(game.bytes)))
                            .monospacedDigit()
                            .foregroundStyle(palette.muted)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(game.differentImage)
                .padding(.vertical, 3)
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(palette.panel, in: RoundedRectangle(cornerRadius: palette.theme.corner))
            .frame(height: 290)
            .accessibilityLabel("Игры для переноса")
            .overlay {
                if visibleGames.isEmpty { Text("По этому запросу игр нет").foregroundStyle(palette.muted) }
            }

            if prompt.games.contains(where: \.differentImage) {
                Text("Игры с пометкой «Другой образ» можно заменить через «Игры на накопителе».")
                    .font(.callout).foregroundStyle(palette.muted)
            }

            HStack {
                if !fits {
                    Text("Сними игры ещё на \(storage(required - prompt.available)).")
                        .font(.callout)
                        .foregroundStyle(palette.warning)
                    Button("Подобрать по месту") {
                        selection.ids = prompt.fittingGames(from: selection.ids)
                    }
                }
                Spacer()
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Далее") { onContinue(selection.ids) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.ids.isEmpty || !fits)
            }
        }
        .padding(24)
        .frame(width: 590)
        .foregroundStyle(palette.ink)
        .background(palette.canvas)
    }

    private func storage(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct PlaceButton: View {
    let title: String
    let detail: String?
    let icon: String
    let active: Bool
    let palette: Palette
    let action: () -> Void
    private var hoverState = SwiftUI.State(wrappedValue: false)
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(active ? palette.accent : palette.muted)
                    .frame(width: 19)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .lineLimit(1).truncationMode(.middle)
                    if let detail {
                        Text(detail).font(.system(size: 10))
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 33)
            .background(active || hoverState.wrappedValue ? palette.subtleAccent : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? palette.accent : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onHover { hoverState.wrappedValue = $0 }
        .help(title)
    }
}
