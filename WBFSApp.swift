import AppKit
import Combine
import SwiftUI

@main
struct WBFSApp: App {
    var body: some Scene {
        Window("Wii WBFS", id: "main") {
            ConverterView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 925, height: 636)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

private struct Palette {
    let dark: Bool
    let highContrast: Bool

    var canvas: Color { dark ? Color(red: 0.075, green: 0.105, blue: 0.11) : Color(red: 0.973, green: 0.982, blue: 0.978) }
    var side: Color { dark ? Color(red: 0.10, green: 0.14, blue: 0.145) : Color(red: 0.921, green: 0.951, blue: 0.94) }
    var panel: Color { dark ? Color(red: 0.13, green: 0.17, blue: 0.175) : .white }
    var ink: Color { dark ? Color(red: 0.93, green: 0.97, blue: 0.96) : Color(red: 0.075, green: 0.16, blue: 0.145) }
    var muted: Color { highContrast ? ink : dark ? Color(red: 0.69, green: 0.77, blue: 0.75) : Color(red: 0.29, green: 0.37, blue: 0.35) }
    var line: Color { ink.opacity(highContrast ? 0.46 : dark ? 0.14 : 0.15) }
    var action: Color { Color(red: 0.09, green: 0.39, blue: 0.31) }
    var accent: Color { dark ? Color(red: 0.52, green: 0.86, blue: 0.72) : action }
    var subtleAccent: Color { accent.opacity(dark ? 0.13 : 0.085) }
    var warning: Color { dark ? Color(red: 1, green: 0.72, blue: 0.60) : Color(red: 0.62, green: 0.23, blue: 0.14) }
}

struct ConverterView: View {
    @StateObject private var model: ConverterModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(model: ConverterModel = ConverterModel()) {
        _model = StateObject(wrappedValue: model)
    }

    private var palette: Palette { Palette(dark: colorScheme == .dark, highContrast: contrast == .increased) }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 236)
            Rectangle().fill(palette.line).frame(width: 1)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 25) {
                        pageTitle
                        locations
                        tileOptions
                    }
                    .padding(.horizontal, 36)
                    .padding(.top, 42)
                    .padding(.bottom, 25)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                Rectangle().fill(palette.line).frame(height: 1)
                footer
            }
            .background(palette.canvas)
        }
        .foregroundStyle(palette.ink)
        .tint(palette.action)
        .frame(minWidth: 805, idealWidth: 925, minHeight: 550, idealHeight: 636)
        .onAppear { model.refreshDrives() }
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
                Image(systemName: "opticaldisc")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(palette.action, in: RoundedRectangle(cornerRadius: 11))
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
                                .foregroundStyle(palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(model.drives) { drive in
                                PlaceButton(
                                    title: drive.name, detail: drive.detail,
                                    icon: drive.network ? "network" : "externaldrive",
                                    active: sourceIsOn(drive.url), palette: palette
                                ) {
                                    model.selectSource(startingAt: drive.url)
                                }
                                .disabled(model.busy)
                                .contextMenu {
                                    Button("Выбрать папку с играми…") { model.selectSource(startingAt: drive.url) }
                                        .disabled(model.busy)
                                    Button("Выбрать место для копии…") { model.selectParent(startingAt: drive.url) }
                                        .disabled(drive.readOnly || model.busy)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 13)
        .padding(.top, 45)
        .padding(.bottom, 16)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(palette.side)
    }

    private func sidebarTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.muted)
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, 11)
    }

    private func place(_ title: String, icon: String, directory: FileManager.SearchPathDirectory) -> some View {
        let url = FileManager.default.urls(for: directory, in: .userDomainMask).first
        return PlaceButton(title: title, detail: nil, icon: icon,
                           active: url.map(sourceIsOn) ?? false, palette: palette) {
            model.selectSource(startingAt: url)
        }
        .disabled(model.busy)
    }

    private func sourceIsOn(_ root: URL) -> Bool {
        guard let path = model.source?.path else { return false }
        return path == root.path || path.hasPrefix(root.path + "/")
    }

    private var pageTitle: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Подготовка игр")
                .font(.system(size: 35, weight: .semibold))
                .tracking(-1.1)
                .accessibilityAddTraits(.isHeader)
            Text("Конвертация образов и создание плиток для меню Wii.")
                .font(.system(size: 14))
                .foregroundStyle(palette.muted)
        }
    }

    private var locations: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Папки")
            VStack(spacing: 0) {
                locationRow(
                    icon: "folder", label: "Исходная папка",
                    title: model.source?.lastPathComponent ?? "Папка с играми",
                    detail: model.source?.deletingLastPathComponent().path,
                    button: "Выбрать…", shortcut: true,
                    action: { model.selectSource() }
                )
                Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 59)
                locationRow(
                    icon: "folder.badge.plus", label: "Куда сохранить",
                    title: currentOutput?.lastPathComponent ?? "Готовая копия",
                    detail: model.parent?.path ?? "По умолчанию рядом с исходной папкой",
                    button: "Изменить…", shortcut: false,
                    action: { model.selectParent() }
                )
            }
            .background(palette.panel, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(palette.line))
            if model.customDestination && model.source != nil {
                Button("Вернуть расположение рядом с исходной папкой") { model.useSiblingFolder() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.accent)
                    .padding(.leading, 2)
            }
        }
        .disabled(model.busy)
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
                Button(button, action: action).keyboardShortcut("o", modifiers: .command)
            } else {
                Button(button, action: action)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 66)
    }

    private var tileOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Параметры")
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 13) {
                    iconBadge("square.grid.2x2")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Плитки для меню Wii").font(.system(size: 14, weight: .semibold))
                        Text("Отдельный ярлык для каждой игры.")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    }
                    Spacer(minLength: 10)
                    HStack(spacing: 8) {
                        Text(model.createTiles ? "Включено" : "Выключено")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(model.createTiles ? palette.accent : palette.muted)
                            .accessibilityHidden(true)
                        Toggle("Создать плитки для меню Wii", isOn: $model.createTiles)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel("Создать плитки для меню Wii")
                    }
                }
                .padding(14)
                if model.createTiles {
                    Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 59)
                    HStack {
                        Text(model.hasKeyFile ? "Ключ BootMii выбран" : "Выбери keys.bin из копии BootMii")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        Button(model.hasKeyFile ? "Заменить…" : "Выбрать keys.bin…") { model.selectKey() }
                    }
                    .padding(.leading, 59)
                    .padding(.trailing, 14)
                    .padding(.vertical, 10)
                }
            }
            .background(palette.panel, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(palette.line))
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
                if case let .done(result) = model.status {
                    Button("Показать в Finder") { NSWorkspace.shared.open(result.folder) }
                        .controlSize(.large)
                }
                if model.busy {
                    Button("Отменить") { model.cancel() }
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isCancelling)
                } else {
                    Button(action: model.convert) {
                        Label(retryTitle, systemImage: "arrow.right")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 7)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!model.canConvert)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 15)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(palette.panel)
    }

    private var isCancelling: Bool {
        if case .cancelling = model.status { return true }
        return false
    }

    private var retryTitle: String {
        if case .error = model.status { return "Повторить" }
        return "Преобразовать"
    }

    @ViewBuilder private var status: some View {
        switch model.status {
        case .idle:
            statusLine("checkmark.shield", "Готовые файлы подходят для FAT32. Исходники сохраняются.", tint: palette.muted)
        case let .running(progress):
            HStack(spacing: 9) {
                Text(progress?.activity ?? "Проверяю папки и файлы…")
                    .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let progress {
                    Text("\(progress.completed) из \(progress.total)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.muted)
                }
            }
            if let progress, progress.completed > 0 {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
            } else {
                ProgressView()
            }
        case .cancelling:
            statusLine("stop.circle", "Отменяю и убираю незавершённую копию…", tint: palette.muted)
        case .cancelled:
            statusLine("xmark.circle", "Отменено. Можно изменить папки или запустить заново.", tint: palette.muted)
        case let .done(result):
            let size = ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file)
            VStack(alignment: .leading, spacing: 4) {
                statusLine("checkmark.circle.fill", "Готово · \(size)", tint: palette.accent)
                let details = result.tiles.map { " · Плиток для YAWM: \($0.installedFiles)" } ?? ""
                Text("Преобразовано: \(result.converted) · Скопировано: \(result.copiedWii + result.gameCube + result.other)" + details)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                if let tiles = result.tiles, !tiles.errors.isEmpty {
                    statusLine("exclamationmark.circle", "Ошибок плиток: \(tiles.errors.count). Отчёт в папке WAD.", tint: palette.warning)
                }
            }
        case let .error(message):
            VStack(alignment: .leading, spacing: 4) {
                statusLine("exclamationmark.triangle.fill", "Копию не удалось подготовить", tint: palette.warning)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .lineLimit(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func statusLine(_ image: String, _ message: String, tint: Color) -> some View {
        Label(message, systemImage: image)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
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
