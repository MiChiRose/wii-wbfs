import Foundation
import SwiftUI

private struct CardGame: Decodable, Identifiable {
    @MainActor
    func discButton(_ model: ConverterModel, root: URL) -> some View {
        Button {
            model.discRequest = DiscRequest(title: title, code: code, images: images.map { root.appendingPathComponent($0) })
        } label: {
            Image(systemName: "opticaldisc").accessibilityLabel("Записать на диск " + title)
        }.disabled(model.busy || images.isEmpty).help("Подготовить ISO или записать игру на DVD")
    }

    let key, folder, kind, code, title: String
    let images: [String]
    let bytes: Int64
    var id: String { key }
}

private struct CardContents: Decodable {
    let token: String
    let games: [CardGame]
    let free: Int64
    let issues: [String]
}
extension DiscRequest {
    static func libraryChoices(at root: URL) async throws -> [DiscRequest] {
        let list = try await CardReader.call(CardContents.self, "list", at: root)
        return list.games.filter { !$0.images.isEmpty }.map { game in
            DiscRequest(title: game.title, code: game.code, images: game.images.map { root.appendingPathComponent($0) })
        }
    }
}

private struct CardMessage: Decodable { let text: String }
private struct CardPixels: Decodable { let w, h: Int; let data: Data }

private enum CardReader {
    static func call<T: Decodable & Sendable>(_ type: T.Type, _ action: String, at root: URL,
                                               args: [String: String] = [:]) async throws -> T {
        let signal = BatchCancellation()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) {
                guard let binary = Bundle.main.url(forAuxiliaryExecutable: "library-node"),
                      let resources = Bundle.main.resourceURL,
                      let wit = Bundle.main.url(forAuxiliaryExecutable: "wit") else {
                    throw BatchIssue("В приложении отсутствует модуль чтения карты.")
                }
                let options = try JSONEncoder().encode(args)
                let arguments = [resources.appendingPathComponent("Library/desk/card.cjs").path, action,
                                 root.path, String(decoding: options, as: UTF8.self), wit.path,
                                 resources.appendingPathComponent("Wii Tiles").path]
                let output = try Batch(tool: binary, cancellation: signal).invoke(arguments)
                return try JSONDecoder().decode(type, from: Data(output.utf8))
            }.value
        } onCancel: { signal.cancel() }
    }
}

struct InstalledCardView: View {
    @ObservedObject var model: ConverterModel
    let card: MountedDrive
    let palette: Palette
    @State private var contents: CardContents?
    @State private var reloadID = 0
    @State private var pendingRemoval: CardGame?
    @State private var checking: Task<Void, Never>?
    @State private var message = ""
    @State private var loading = true
    @State private var pictures = [String: CGImage]()
    @State private var isChecking = false

    private func size(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.cards.count > 1 {
                Picker("Накопитель", selection: Binding(get: { card.cardID ?? "" }, set: { id in
                    if let d = model.cards.first(where: { $0.cardID == id }) { model.focusCard(d) }
                })) {
                    ForEach(model.cards) { d in Text(d.name).tag(d.cardID ?? "") }
                }.disabled(model.busy)
            }
            HStack {
                if let contents {
                    Text("Игр: \(contents.games.count) · Свободно \(size(contents.free))").foregroundStyle(palette.muted)
                }
                Spacer()
                Button("Обновить список") { reloadID += 1 }.disabled(model.busy || loading)
                Button("Добавить игры…") { model.startCardImport(card) }.disabled(model.busy || card.readOnly)
            }
            if loading { ProgressView("Читаю список игр…").controlSize(.small) }
            if !message.isEmpty {
                Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if isChecking { Button("Остановить проверку") { checking?.cancel() } }
            }
            if let contents {
                if contents.games.isEmpty && !loading { Text("На накопителе пока нет образов в папках games и wbfs.") }
                ForEach(contents.issues, id: \.self) { Text($0).foregroundStyle(palette.muted) }
                ForEach(contents.games) { game in
                    HStack(spacing: 12) {
                        CardGameIcon(picture: pictures[game.key])
                        VStack(alignment: .leading, spacing: 3) {
                            Text(game.title).fontWeight(.semibold)
                            Text([game.kind == "gc" ? "GameCube" : "Wii", game.code, size(game.bytes)]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(palette.muted)
                        }
                        Spacer()
                        if game.kind == "gc", model.cards.contains(where: { $0.cardID != card.cardID && !$0.readOnly }) {
                            Menu("Скопировать на…") {
                                ForEach(model.cards.filter { $0.cardID != card.cardID && !$0.readOnly }) { drive in
                                    Button(drive.name) {
                                        model.installLibraryGame(game.images.map { card.url.appendingPathComponent($0) }, on: drive)
                                    }
                                }
                            }.fixedSize()
                        }
                        game.discButton(model, root: card.url)
                        Button("Проверить") { perform("check", game: game) }
                        Button(role: .destructive) { pendingRemoval = game } label: {
                            Image(systemName: "trash").accessibilityLabel("Удалить " + game.title)
                        }.help("Удалить образ " + game.title).disabled(card.readOnly)
                    }
                    .padding(10)
                    .background { RaisedSurface(palette: palette, radius: 10) }
                    .disabled(model.busy || loading)
                }
            }
        }
        .task(id: reloadID) {
            loading = true
            do {
                let list = try await CardReader.call(CardContents.self, "list", at: card.url)
                try Task.checkCancellation()
                contents = list
                loading = false
                let keys = Set(list.games.map(\.key))
                pictures = pictures.filter { keys.contains($0.key) }
                for game in list.games where pictures[game.key] == nil {
                    try Task.checkCancellation()
                    let pixels = try? await CardReader.call(CardPixels.self, "preview", at: card.url, args: [
                        "token": list.token, "key": game.key, "folder": game.folder
                    ])
                    try Task.checkCancellation()
                    pictures[game.key] = pixels?.image
                }
            } catch {
                if Task.isCancelled { return }
                contents = nil
                message = BatchIssue.explain(error)
            }
            loading = false
        }
        .onDisappear { checking?.cancel() }
        .alert("Удалить «\(pendingRemoval?.title ?? "")»?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { game in
            Button("Отмена", role: .cancel) {}
            Button("Удалить образ", role: .destructive) { perform("remove", game: game) }
        } message: { game in
            Text("С накопителя «\(card.name)» будут удалены файлы этой игры (\(size(game.bytes))). Сохранения и плитка в меню Wii останутся.")
        }
    }

    private func perform(_ action: String, game: CardGame) {
        guard !model.busy, let token = contents?.token, card.cardID == model.activeCardID else { return }
        model.cardWorking = true
        message = action == "check" ? "Игровой доктор проверяет «\(game.title)»…" : "Удаляю «\(game.title)»…"
        isChecking = action == "check"
        checking = Task {
            defer { model.cardWorking = false; isChecking = false }
            do {
                let result = try await CardReader.call(CardMessage.self, action, at: card.url, args: [
                    "token": token, "key": game.key, "folder": game.folder
                ])
                message = result.text
            } catch is CancellationError { message = "Проверка остановлена." }
            catch { message = BatchIssue.explain(error) }
            if action == "remove" {
                reloadID += 1
                model.refreshDrives()
            }
        }
    }
}

private struct CardGameIcon: View {
    let picture: CGImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.secondary.opacity(0.12))
            if let picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "opticaldisc").foregroundStyle(.secondary)
            }
        }
        .frame(width: 72, height: 49)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}

private extension CardPixels {
    var image: CGImage? {
        guard w > 0, h > 0, w <= 2048, h <= 2048, data.count == 4 * w * h,
              let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

struct LocalGamesView: View {
    @ObservedObject var model: ConverterModel
    let palette: Palette
    @State private var local: CardContents?
    @State private var installed: CardContents?
    @State private var loadedDriveID: String?
    @State private var localError = ""
    @State private var driveError = ""
    @State private var pictures = [String: CGImage]()
    @State private var reload = 0
    @State private var removal: Removal?

    private struct Removal: Identifiable {
        let game: CardGame
        let drive: MountedDrive
        let token: String
        var id: String { game.key }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Добавить в библиотеку…") { model.selectLibraryFiles() }.disabled(model.busy || !model.libraryAvailable)
                Menu("Библиотека") {
                    Button("Выбрать папку…") { model.selectLibraryFolder() }
                    Button("Проверить игры") { model.checkLibrary() }.disabled(local?.games.isEmpty != false || !model.libraryAvailable)
                }.fixedSize().disabled(model.busy)
                Button("Обновить") { reload += 1 }.disabled(model.busy)
                Spacer()
                if let local { Text("Игр: \(local.games.count)").foregroundStyle(palette.muted) }
            }
            if !model.cards.isEmpty {
                Picker("Накопитель", selection: Binding(get: { model.activeCardID ?? "" }, set: { model.chooseLibraryDrive($0) })) {
                    ForEach(model.cards) { d in Text(d.name).tag(d.cardID ?? "") }
                }.disabled(model.busy)
            } else {
                Text("Подключи SD-карту или USB-накопитель, чтобы перенести игры.").foregroundStyle(palette.muted)
            }
            switch model.status {
            case .running(let progress):
                HStack(spacing: 12) {
                    BatchProgressView(progress: progress, placeholder: "Добавляю игры…", palette: palette)
                    Button("Отменить") { model.cancel() }
                }
            case .done(let result):
                Text("Готово · добавлено: \(result.converted + result.copiedWii + result.gameCube), уже в библиотеке: \(result.skippedExisting)")
            case .error(let text): Text(text).textSelection(.enabled)
            case .cancelled: Text("Добавление отменено.")
            default: EmptyView()
            }
            if !localError.isEmpty { Text(localError) }
            if !driveError.isEmpty { Text(driveError) }
            if let local {
                ForEach(local.issues, id: \.self) { Text($0) }
                if local.games.isEmpty { Text("Добавь первый образ игры в библиотеку.") }
                ForEach(local.games) { game in
                    HStack(spacing: 12) {
                        CardGameIcon(picture: pictures[game.key])
                        VStack(alignment: .leading) {
                            Text(game.title).fontWeight(.semibold)
                            Text("\(game.kind == "gc" ? "GameCube" : "Wii") · \(game.code)").font(.caption)
                        }
                        Spacer()
                        game.discButton(model, root: model.libraryRoot)
                        if let drive = model.activeCard, loadedDriveID == drive.cardID, let installed {
                            let matches = installed.games.filter { !$0.code.isEmpty && $0.code == game.code && $0.kind == game.kind }
                            if let match = matches.first {
                                if game.kind == "gc", !Set(game.images.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() })
                                    .isSubset(of: Set(match.images.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() })) {
                                    Button("Дополнить диски") {
                                        model.installLibraryGame(game.images.map { model.libraryRoot.appendingPathComponent($0) }, on: drive)
                                    }.disabled(model.busy || drive.readOnly)
                                } else {
                                    Label("Установлена", systemImage: "checkmark.circle.fill").font(.caption)
                                }
                                Button("Удалить…") { removal = Removal(game: match, drive: drive, token: installed.token) }
                                    .disabled(model.busy || drive.readOnly || matches.count > 1)
                            } else if installed.issues.isEmpty {
                                Button("Добавить на накопитель") {
                                    model.installLibraryGame(game.images.map { model.libraryRoot.appendingPathComponent($0) }, on: drive)
                                }.disabled(model.busy || drive.readOnly)
                            }
                        }
                    }.padding(10).background { RaisedSurface(palette: palette, radius: 10) }
                }
            }
        }
        .task(id: "\(model.libraryRoot.path)-\(model.libraryAvailable)-\(reload)-\(model.libraryRevision)") {
            local = nil
            pictures.removeAll()
            localError = ""
            guard model.libraryAvailable else { localError = model.libraryOfflineMessage; return }
            do {
                let root = model.libraryRoot
                guard FileManager.default.fileExists(atPath: root.path) else {
                    local = nil; localError = "Добавь первый образ игры в библиотеку."; return
                }
                let list = try await CardReader.call(CardContents.self, "list", at: root)
                try Task.checkCancellation()
                local = list
                pictures = pictures.filter { key, _ in list.games.contains { $0.key == key } }
                for game in list.games where pictures[game.key] == nil {
                    try Task.checkCancellation()
                    let pixels = try? await CardReader.call(CardPixels.self, "preview", at: root,
                        args: ["token": list.token, "folder": game.folder, "key": game.key])
                    try Task.checkCancellation()
                    pictures[game.key] = pixels?.image
                }
            } catch { if !Task.isCancelled { local = nil; localError = BatchIssue.explain(error) } }
        }
        .task(id: "\(model.activeCardID ?? "")-\(reload)") {
            installed = nil; loadedDriveID = nil; driveError = ""
            guard let drive = model.activeCard else { return }
            do {
                let list = try await CardReader.call(CardContents.self, "list", at: drive.url)
                try Task.checkCancellation()
                installed = list; loadedDriveID = drive.cardID
                driveError = list.issues.joined(separator: "\n")
            } catch { if !Task.isCancelled { driveError = BatchIssue.explain(error) } }
        }
        .alert(item: $removal) { item in
            Alert(title: Text("Удалить «\(item.game.title)» с \(item.drive.name)?"),
                  message: Text("Образ на Mac и сохранения останутся."),
                  primaryButton: .destructive(Text("Удалить образ")) { remove(item) }, secondaryButton: .cancel(Text("Отмена")))
        }
    }

    private func remove(_ item: Removal) {
        guard !model.busy, model.activeCardID == item.drive.cardID,
              item.drive.url.resolvingSymlinksInPath() != model.libraryRoot.resolvingSymlinksInPath() else { return }
        model.cardWorking = true
        Task {
            defer { model.cardWorking = false }
            do {
                _ = try await CardReader.call(CardMessage.self, "remove", at: item.drive.url,
                    args: ["token": item.token, "folder": item.game.folder, "key": item.game.key])
                reload += 1
            } catch { driveError = BatchIssue.explain(error) }
        }
    }
}
