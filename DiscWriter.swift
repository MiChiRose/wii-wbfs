import AppKit
import DiscRecording
import SwiftUI
import UniformTypeIdentifiers

struct DiscRequest: Identifiable {
    let id = UUID()
    var library: URL?
    var title = ""
    var code = ""
    var images: [URL] = []
}

struct PreparedDisc: Sendable {
    let file: URL
    let id: String
    let gameCube: Bool
    let bytes: Int64
    let title: String
    var summary: String {
        "\(gameCube ? "GameCube" : "Wii") · \(id) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal))"
    }
    func removeTemporaryCopy() {
        let folder = file.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix("WiiDVD-"),
              folder.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}

extension Batch {
    func prepareDisc(_ input: URL, expected: String = "",
                     report: @Sendable (String) -> Void = { _ in }) throws -> PreparedDisc {
        try cancellation.check()
        let source = input.resolvingSymlinksInPath()
        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw BatchIssue("Выбери файл игры.")
        }
        let ext = source.pathExtension.lowercased()
        let id: String
        let header: GameHeader?
        switch ext {
        case "wbfs":
            try checkDiscWBFS(source)
            try cancellation.check()
            report("Проверяю код игры…")
            id = try imageID(source)
            header = nil
        case "iso", "rvz":
            let h = try GameHeader(file: source)
            header = h
            id = h.id
        default: throw BatchIssue("Выбери ISO, RVZ или первую часть WBFS.")
        }
        guard expected.isEmpty || expected == id else { throw BatchIssue("На этом месте уже другая игра. Обнови список.") }
        let isGC = header?.gameCube == true
        let required: Int64 = isGC ? 1_459_978_240 : 4_699_979_776
        let tmp = files.temporaryDirectory.appendingPathComponent("WiiDVD-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keep = false
        defer { if !keep { try? files.removeItem(at: tmp) } }
        let output = tmp.appendingPathComponent(id + ".iso")
        let tooLarge = BatchIssue("Образ больше однослойного DVD. Выбери другую игру.")
        let inputBytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if ext == "iso" && inputBytes > required || (header?.rvzISOSize ?? 0) > required { throw tooLarge }
        if let free = try tmp.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           Int64(free) < required + 128 * 1024 * 1024 {
            throw BatchIssue("Освободи место на Mac для временной копии ISO. Нужно до 5 ГБ.")
        }
        switch ext {
        case "wbfs":
            report("Собираю ISO из всех частей WBFS…")
            _ = try invoke(["COPY", "--iso", "--esc=", "--disc-size", "4699979776b", source.path, output.path])
        case "rvz":
            report("Распаковываю RVZ…")
            if let header { try decodeRVZ(source, to: output, header: header) }
        default:
            report("Готовлю копию ISO…")
            try files.copyItem(at: source, to: output)
        }
        try cancellation.check()
        let result = try GameHeader(file: output)
        guard result.id == id, result.gameCube == isGC else { throw BatchIssue("Код игры в ISO отличается от исходного.") }
        let bytes = Int64(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard bytes <= required else { throw tooLarge }
        guard bytes == required else { throw BatchIssue("Для DVD нужен полноразмерный ISO. Проверь исходный образ.") }
        if isGC {
            report("Проверяю загрузочный файл и таблицу файлов GameCube…")
            try verifyGameCube(output)
        } else {
            report("Проверяю контрольные суммы раздела Wii…")
            try verifyWiiData(output)
        }
        try cancellation.check()
        keep = true
        return PreparedDisc(file: output, id: id, gameCube: isGC, bytes: bytes, title: result.title)
    }
}

struct BlankDVD: Equatable, Sendable {
    let drive: String
    let format: String
    let capacity: Int64

    static func validate(drive: String, media: String?, blank: Bool, sectors: Int64, bytes: Int64) throws -> Self {
        guard let media else { throw BatchIssue("Вставь чистый DVD-R или DVD+R и подожди, пока привод его распознает.") }
        guard blank else { throw BatchIssue("На диске уже есть данные. Вставь чистый DVD. Стирание отключено.") }
        let name: String
        switch media {
        case DRDeviceMediaTypeDVDR: name = "DVD-R"
        case DRDeviceMediaTypeDVDPlusR: name = "DVD+R"
        default: throw BatchIssue("Подойдёт чистый однослойный DVD-R или DVD+R на 4,7 ГБ.")
        }
        guard sectors > 0, sectors <= Int64(UInt32.max), sectors * 2048 >= bytes else {
            throw BatchIssue("Недостаточно места на DVD или привод ещё определяет его ёмкость.")
        }
        return Self(drive: drive, format: name, capacity: sectors * 2048)
    }

    static func current(for disc: PreparedDisc) throws -> Self {
        let drives = DRDevice.devices() as? [DRDevice] ?? []
        guard let drive = drives.first else { throw BatchIssue("Подключи пишущий DVD-привод. Можно также сохранить ISO для другого Mac.") }
        guard drives.count == 1 else { throw BatchIssue("Оставь подключённым только нужный DVD-привод.") }
        let media = drive.status()[DRDeviceMediaInfoKey] as? [String: Any]
        let frames = (media?[DRDeviceMediaFreeSpaceKey] as? DRMSF)?.frames() ?? 0
        return try validate(drive: drive.displayName() ?? "DVD", media: media?[DRDeviceMediaTypeKey] as? String,
                            blank: media?[DRDeviceMediaIsBlankKey] as? Bool == true, sectors: Int64(frames), bytes: disc.bytes)
    }

    static func arguments(for file: URL) -> [String] {
        ["burn", "-noaddpmap", "-nosynth", "-noskipfinalfree", "-nooptimizeimage",
         "-imagekey", "diskimage-class=CRawDiskImage", "-verifyburn", "-eject", file.path]
    }

    func write(_ disc: PreparedDisc) throws {
        guard try Self.current(for: disc) == self else { throw BatchIssue("Привод или диск изменился. Проверь DVD ещё раз.") }
        let tool = URL(fileURLWithPath: "/usr/bin/hdiutil")
        _ = try Batch(tool: tool).invoke(Self.arguments(for: disc.file))
    }
}

@MainActor
private final class DiscSession: ObservableObject {
    @Published var ready: PreparedDisc?
    @Published var tested = false
    @Published var busy = false
    @Published var message = ""
    @Published var failure = ""
    @Published var confirmation: BlankDVD?
    @Published var cancellation: BatchCancellation?
    private var dismissed = false

    func clear() {
        ready?.removeTemporaryCopy()
        ready = nil
        confirmation = nil
        tested = false
        message = ""
        failure = ""
    }

    func close() {
        dismissed = true
        cancellation?.cancel()
        if !busy { clear() }
    }

    private func run(_ status: String, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = status
        failure = ""
        Task {
            defer {
                cancellation = nil
                busy = false
                if dismissed { clear() }
            }
            do { try await action() }
            catch is CancellationError { message = "Подготовка отменена." }
            catch { failure = BatchIssue.explain(error); message = "" }
        }
    }

    func prepare(_ file: URL, code: String) {
        guard !busy else { return }
        clear()
        let signal = BatchCancellation()
        cancellation = signal
        run("Читаю образ…") { [self] in
            guard let tool = Bundle.main.url(forAuxiliaryExecutable: "wit") else { throw BatchIssue("В приложении отсутствует WIT.") }
            ready = try await Task.detached(priority: .userInitiated) { [self] in
                try Batch(tool: tool, cancellation: signal).prepareDisc(file, expected: code) { status in
                    Task { @MainActor in
                        if self.cancellation === signal { self.message = status }
                    }
                }
            }.value
            message = "ISO подготовлен и проверен."
        }
    }

    func save() {
        guard let disc = ready, !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Сохранить ISO"
        panel.message = "Выбери папку для \(disc.file.lastPathComponent)"
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let target = parent.appendingPathComponent(disc.file.lastPathComponent)
        run("Сохраняю ISO…") { [self] in
            try await Task.detached {
                guard !FileManager.default.fileExists(atPath: target.path) else {
                    throw BatchIssue("В этой папке уже есть \(target.lastPathComponent). Выбери другую папку.")
                }
                if disc.bytes > 4_294_967_295, let type = try parent.resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey]).volumeLocalizedFormatDescription,
                   type.uppercased().contains("FAT32") {
                    throw BatchIssue("ISO игры Wii больше лимита FAT32. Выбери папку на Mac или диск exFAT.")
                }
                try FileManager.default.copyItem(at: disc.file, to: target)
            }.value
            message = "ISO сохранён в папку «\(parent.lastPathComponent)»."
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
    }

    func checkDrive() {
        guard tested, let disc = ready else { return }
        run("Проверяю привод и чистый DVD…") { [self] in
            confirmation = try await Task.detached { try BlankDVD.current(for: disc) }.value
            message = ""
        }
    }

    func burn(_ dvd: BlankDVD) {
        guard tested, let disc = ready else { return }
        run("Запись и проверка DVD. Оставь привод подключённым до извлечения диска.") { [self] in
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Запись DVD")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            tested = false
            try await Task.detached { try dvd.write(disc) }.value
            message = "DVD записан и проверен. Теперь проверь игру в Disc Channel на Wii."
        }
    }
}

struct DiscWriterView: View {
    @State private var request: DiscRequest
    @State private var choices: [DiscRequest] = []
    @State private var libraryNote = ""
    private let library: URL?
    @StateObject private var session = DiscSession()
    @State private var source: URL?
    @Environment(\.dismiss) private var dismiss

    init(request: DiscRequest) {
        library = request.library
        _request = State(initialValue: request)
        _source = State(initialValue: request.images.first)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["iso", "wbfs", "rvz"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Для игры из нескольких частей выбери файл .wbfs"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.clear()
        source = url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Label("Запись дисков", systemImage: "opticaldisc").font(.title.bold())
            if !choices.isEmpty {
                Picker("Мои игры", selection: Binding(get: { request.images.contains(where: { $0 == source }) ? request.id : nil }, set: { (key: UUID?) in
                    guard let item = choices.first(where: { $0.id == key }) else { return }
                    session.clear()
                    request = item
                    source = item.images.first
                })) {
                    Text("Выбери игру…").tag(nil as UUID?).disabled(true)
                    ForEach(choices) { item in
                        Text(item.title + " · " + item.code).tag(Optional(item.id))
                    }
                }.disabled(session.busy)
            } else if !libraryNote.isEmpty {
                Text(libraryNote).foregroundStyle(.secondary).font(.callout)
            }
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(source.map { request.images.contains($0) ? request.title : $0.lastPathComponent } ?? "Выбери игру Wii или GameCube")
                        .font(.headline).lineLimit(2)
                    Text(source?.path ?? "ISO, RVZ или WBFS со всеми частями в одной папке")
                        .foregroundStyle(.secondary).font(.callout).truncationMode(.middle).lineLimit(1)
                        .help(source?.path ?? "")
                }
                Spacer()
                Button("Выбрать файл…", action: choose)
            }.disabled(session.busy)
            if request.images.count > 1 {
                Picker("Диск игры", selection: Binding(get: { source }, set: { session.clear(); source = $0 })) {
                    ForEach(request.images, id: \.self) { url in
                        Text(url.lastPathComponent).tag(Optional(url))
                    }
                    if let source, !request.images.contains(source) { Text(source.lastPathComponent).tag(Optional(source)) }
                }.disabled(session.busy)
            }
            Divider()
            if let disc = session.ready {
                Label(disc.summary, systemImage: "checkmark.circle.fill").font(.headline)
                Toggle("Я проверил эту версию игры на Wii с SD или USB", isOn: $session.tested)
                    .disabled(session.busy)
                Text("Даже после проверки на SD запуск с DVD зависит от привода Wii и совместимости образа. Для переведённых игр это особенно важно.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Программа подготовит временный ISO на Mac и проверит игру. Затем можно сохранить ISO или записать его на чистый DVD-R или DVD+R.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Оставь до 5 ГБ свободного места на Mac. Исходная игра и сохранения останутся на месте.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !session.failure.isEmpty {
                ScrollView { Text(session.failure).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 60).foregroundStyle(.red)
            } else if !session.message.isEmpty {
                Text(session.message).fixedSize(horizontal: false, vertical: true)
            }
            if session.busy { ProgressView().progressViewStyle(.linear) }
            Divider()
            HStack {
                if let signal = session.cancellation {
                    Button("Отменить подготовку") { signal.cancel() }
                } else {
                    Button("Закрыть") { dismiss() }.disabled(session.busy).keyboardShortcut(.cancelAction)
                }
                Spacer()
                if session.ready != nil {
                    Button("Сохранить ISO…", action: session.save).disabled(session.busy)
                    Button("Записать DVD…", action: session.checkDrive).buttonStyle(.borderedProminent)
                        .disabled(!session.tested || session.busy)
                } else {
                    Button("Подготовить ISO") {
                        if let source { session.prepare(source, code: request.images.contains(source) ? request.code : "") }
                    }.buttonStyle(.borderedProminent).disabled(source == nil || session.busy)
                }
            }
        }
        .padding(24).frame(width: 560)
        .interactiveDismissDisabled(session.busy)
        .task {
            guard let library else { return }
            libraryNote = "Читаю библиотеку…"
            do {
                choices = try await DiscRequest.libraryChoices(at: library)
                libraryNote = choices.isEmpty ? "Библиотека пуста. Можно открыть игру из любой папки." : ""
            } catch { libraryNote = "Библиотека недоступна. Выбери файл вручную." }
        }
        .onDisappear { session.close() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in session.close() }
        .alert("Записать игру на диск?", isPresented: Binding(get: { session.confirmation != nil },
               set: { if !$0 { session.confirmation = nil } }), presenting: session.confirmation) { dvd in
            Button("Отмена", role: .cancel) {}
            Button("Записать", role: .destructive) { session.burn(dvd) }
        } message: { dvd in
            Text("\(session.ready?.title ?? "") · \(session.ready?.id ?? "")\n\(dvd.drive) · \(dvd.format)\nЗапись одноразовая. После записи Mac проверит и извлечёт диск.")
        }
    }
}
