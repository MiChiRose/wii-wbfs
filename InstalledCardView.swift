import Foundation
import SwiftUI

private struct CardGame: Decodable, Identifiable {
    let key, folder, kind, code, title: String
    let bytes: Int64
    var id: String { key }
}

private struct CardContents: Decodable {
    let token: String
    let games: [CardGame]
    let free: Int64
    let issues: [String]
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
                Picker("Карта", selection: Binding(get: { card.cardID ?? "" }, set: { id in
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
                if contents.games.isEmpty && !loading { Text("На карте пока нет образов в папках games и wbfs.") }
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
            Text("С карты «\(card.name)» будут удалены файлы этой игры (\(size(game.bytes))). Сохранения и плитка в меню Wii останутся.")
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
