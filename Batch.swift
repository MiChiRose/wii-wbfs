import CryptoKit
import Foundation

struct BatchIssue: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static func explain(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: ns.code) {
            case .fileWriteOutOfSpace:
                return "На диске назначения закончилось место. Выбери другой диск или освободи место и повтори."
            case .fileWriteVolumeReadOnly, .fileWriteNoPermission:
                return "В выбранную папку нельзя записать файлы. Проверь защиту карты или выбери другое место."
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return "Файл или папка стали недоступны. Проверь подключение накопителя и повтори."
            case .fileReadNoPermission:
                return "Нет доступа для чтения. Проверь разрешения macOS или выбери другую папку."
            default: break
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch POSIXErrorCode(rawValue: Int32(ns.code)) {
            case .ENOSPC: return "На диске назначения закончилось место. Выбери другой диск или освободи место."
            case .EROFS, .EACCES, .EPERM: return "Запись недоступна. Проверь защиту накопителя или выбери другое место."
            case .ENODEV, .ENXIO, .ENOENT: return "Накопитель или папка недоступны. Подключи диск и обнови список."
            default: break
            }
        }
        return error.localizedDescription
    }
}

final class BatchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var process: Process?

    var wasRequested: Bool { lock.withLock { stopped } }

    func check() throws {
        if wasRequested { throw CancellationError() }
    }

    func cancel() {
        lock.withLock {
            stopped = true
            if let process, process.isRunning { process.terminate() }
        }
    }

    func start(_ command: Process) throws {
        try lock.withLock {
            if stopped { throw CancellationError() }
            try command.run()
            process = command
        }
    }

    func finished() {
        lock.withLock { process = nil }
    }
}

struct BatchProgress: Sendable {
    let total: Int
    let completed: Int
    let activity: String
    var file: FileCopy? = nil

    struct FileCopy: Sendable {
        let written: Int64
        let size: Int64
    }
}

enum BatchMode: String, CaseIterable, Sendable {
    case prepare
    case tilesOnly
    case transfer
    case sync
    case doctor
    case localize

    var selectsImages: Bool { self == .doctor || self == .localize }
    var writesToCard: Bool { self == .transfer || self == .sync }
}

struct MissingTileKey: LocalizedError {
    var errorDescription: String? { "Выбери keys.bin из резервной копии BootMii, чтобы создать недостающие плитки." }
}

struct CardGameChoice: Identifiable, Sendable {
    let id: String
    let title: String
    let platform: String
    var bytes: Int64
    let differentImage: Bool
}

struct CardSpacePrompt: Error, Sendable, Identifiable {
    let id = UUID()
    let games: [CardGameChoice]
    let available: Int64
    let additional: Int64
    let selected: Set<String>

    func required(for selection: Set<String>) -> Int64 {
        additional + games.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }

    func fittingGames(from selection: Set<String>) -> Set<String> {
        var remaining = available - additional
        var kept = Set<String>()
        for game in games.sorted(by: { ($0.bytes, $0.id) < ($1.bytes, $1.id) })
            where selection.contains(game.id) && !game.differentImage && game.bytes <= remaining {
            kept.insert(game.id)
            remaining -= game.bytes
        }
        return kept
    }
}

struct GameDoctorFinding: Identifiable, Sendable {
    enum Outcome: Sendable {
        case passed
        case notes
        case skipped
        case failed

        static let reportOrder: [Self] = [.failed, .skipped, .notes, .passed]
    }

    let id = UUID()
    let title: String
    let file: String
    let outcome: Outcome
    let checks: String
    let notes: [String]
}

struct GameDoctorReport: Identifiable, Sendable {
    let id = UUID()
    let findings: [GameDoctorFinding]

    var failed: Int { findings.filter { $0.outcome == .failed }.count }
    var withNotes: Int { findings.filter { $0.outcome == .notes }.count }
    var skipped: Int { findings.filter { $0.outcome == .skipped }.count }
    var summary: String {
        "Образов: \(findings.count) · Примечаний: \(withNotes) · Ошибок: \(failed)" +
            (skipped > 0 ? " · Пропущено: \(skipped)" : "")
    }
}

struct GameDoctorFailure: Error, Sendable {
    let report: GameDoctorReport
}

enum PrepareDestination: Sendable {
    case new(URL)
    case update(URL)
}

struct PrepareConflict: Identifiable, Sendable {
    let existing: URL
    let next: URL

    var id: URL { existing }
}

struct BatchResult: Sendable {
    let folder: URL
    let converted: Int
    let copiedWii: Int
    let gameCube: Int
    let other: Int
    let bytes: Int64
    let tiles: WiiTileReport?
    var verification: GameDoctorReport? = nil
    var savesCopied = 0
    var saveBackups: [String] = []
    var memoryCardsCreated = 0
    var memoryCardWarnings: [String] = []
    var skippedExisting = 0
}

struct GameHeader {
    let id: String
    let title: String
    let gameCube: Bool
    let disc: UInt8
    let rvzISOSize: Int64?

    init(file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        if file.pathExtension.lowercased() == "rvz" {
            // Dolphin's WIA/RVZ format stores the original disc header inside the second header.
            let prefix = [UInt8](try handle.read(upToCount: 0x58) ?? Data())
            guard prefix.count == 0x58, prefix.prefix(4).elementsEqual([0x52, 0x56, 0x5A, 0x01]),
                  Insecure.SHA1.hash(data: Data(prefix[..<0x34])).elementsEqual(prefix[0x34..<0x48]),
                  prefix[0x2C..<0x34].reduce(UInt64(0), { ($0 << 8) | UInt64($1) }) == (try handle.seekToEnd()) else {
                throw BatchIssue("Повреждён или неполон заголовок RVZ в «\(file.lastPathComponent)».")
            }
            let length = prefix[0x24..<0x2C].reduce(UInt64(0), { ($0 << 8) | UInt64($1) })
            guard (0x440...8_511_160_320).contains(length) else {
                throw BatchIssue("Недопустимый размер образа RVZ в «\(file.lastPathComponent)».")
            }
            rvzISOSize = Int64(length)
            try handle.seek(toOffset: 0x58)
        } else {
            rvzISOSize = nil
        }
        let header = [UInt8](try handle.read(upToCount: 96) ?? Data())
        guard header.count == 96,
              let id = String(bytes: header.prefix(6), encoding: .ascii),
              Batch.isGameID(id) else {
            throw BatchIssue("Не удалось прочитать заголовок образа «\(file.lastPathComponent)».")
        }
        self.id = id
        disc = header[6]
        title = String(decoding: header[32...].prefix(while: { $0 != 0 }), as: UTF8.self)
        if header[24..<28].elementsEqual([0x5D, 0x1C, 0x9E, 0xA3]) {
            gameCube = false
        } else if header[28..<32].elementsEqual([0xC2, 0x33, 0x9F, 0x3D]) {
            gameCube = true
        } else {
            throw BatchIssue("«\(file.lastPathComponent)» не распознан как образ диска Wii или GameCube.")
        }
    }
}

struct Batch {
    let tool: URL
    let saveTransfer: GameCubeSaveTransfer?
    let rvzTool: URL?
    let splitSize: String
    let fileLimit: Int64
    let cancellation: BatchCancellation

    init(tool: URL, rvzTool: URL? = Bundle.main.url(forAuxiliaryExecutable: "nodtool"),
         splitSize: String = "4000M", fileLimit: Int64 = 4_294_967_295,
         cancellation: BatchCancellation = BatchCancellation(), saveTransfer: GameCubeSaveTransfer? = nil) {
        self.saveTransfer = saveTransfer
        self.tool = tool
        self.rvzTool = rvzTool
        self.splitSize = splitSize
        self.fileLimit = fileLimit
        self.cancellation = cancellation
    }

    let files = FileManager.default

    private enum Job {
        case convert(URL, id: String)
        case copyGame([URL], names: [String])
        case copyOther(URL)
    }

    private struct Work {
        let label: String
        let folder: [String]
        let job: Job

        var gameID: String? {
            switch job {
            case let .convert(_, id): return id
            case let .copyGame(_, names):
                if folder.first == "wbfs", let name = names.first { return String(name.prefix(6)).uppercased() }
                return nil
            case .copyOther: return nil
            }
        }
    }

    static func isGameID(_ value: String) -> Bool {
        value.utf8.count == 6 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0)
        }
    }

    static func defaultParent(for source: URL) -> URL {
        let parent = source.deletingLastPathComponent()
        if parent.path == "/Volumes" {
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        }
        return parent
    }

    static func primaryOutput(for source: URL, in parent: URL) -> URL {
        let name = limitedFilename(source.resolvingSymlinksInPath().lastPathComponent, maxBytes: 230) + " WBFS"
        return parent.appendingPathComponent(name, isDirectory: true)
    }

    static func outputPlan(for source: URL, in parent: URL) -> URL {
        let first = primaryOutput(for: source, in: parent)
        var candidate = first
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) ||
                (try? FileManager.default.destinationOfSymbolicLink(atPath: candidate.path)) != nil {
            candidate = parent.appendingPathComponent("\(first.lastPathComponent) \(index)", isDirectory: true)
            index += 1
        }
        return candidate
    }

    static func prepareConflict(for source: URL, in parent: URL) -> PrepareConflict? {
        let existing = primaryOutput(for: source, in: parent)
        guard let values = try? existing.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        return PrepareConflict(existing: existing, next: outputPlan(for: source, in: parent))
    }

    private func directoryIdentity(_ folder: URL) throws -> [UInt64] {
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw BatchIssue("Папка WBFS для обновления недоступна.")
        }
        let attributes = try files.attributesOfItem(atPath: folder.path)
        guard let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw BatchIssue("Не удалось проверить папку WBFS перед обновлением.")
        }
        return [device.uint64Value, inode.uint64Value]
    }

    private static func limitedFilename(_ name: String, maxBytes: Int) -> String {
        var used = 0
        return String(name.prefix(while: {
            used += String($0).utf8.count
            return used <= maxBytes
        }))
    }

    static func validateFolders(source: URL, parent: URL, mode: BatchMode = .prepare) throws {
        let source = source.resolvingSymlinksInPath().standardizedFileURL
        let parent = parent.resolvingSymlinksInPath().standardizedFileURL
        guard source.path != "/", mode == .tilesOnly ||
                (parent.path != source.path && !parent.path.hasPrefix(source.path + "/")) else {
            throw BatchIssue("Выбери место сохранения за пределами исходной папки.")
        }
        var directory: ObjCBool = false
        let files = FileManager.default
        guard files.fileExists(atPath: source.path, isDirectory: &directory), directory.boolValue else {
            throw BatchIssue("Папка с играми недоступна. Подключи накопитель или выбери папку заново.")
        }
        guard files.fileExists(atPath: parent.path, isDirectory: &directory), directory.boolValue else {
            throw BatchIssue("Место сохранения недоступно. Подключи накопитель или выбери другое место.")
        }
        guard files.isReadableFile(atPath: source.path) else {
            throw BatchIssue("macOS не даёт прочитать папку с играми. Проверь её разрешения в Finder.")
        }
        guard (try? parent.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) != true,
              files.isWritableFile(atPath: parent.path) else {
            throw BatchIssue("Место сохранения доступно только для чтения. Проверь защиту карты или выбери другое место.")
        }
    }

    func run(
        source: URL, parent: URL, mode: BatchMode = .prepare, tileBuilder: (any WiiTileBuilding)? = nil,
        syncTileBuilder: (() throws -> any WiiTileBuilding)? = nil, tileStorage: WiiTileStorage = .sd,
        selectedGames: Set<String>? = nil,
        cardCapacity: Int64? = nil, verifyPrepared: Bool = false, prepareDestination: PrepareDestination? = nil,
        inputImages: [URL]? = nil, progress: (BatchProgress) -> Void
    ) throws -> BatchResult {
        guard !mode.selectsImages else { throw BatchIssue("Эта операция запускается отдельно от подготовки игр.") }
        let source = source.resolvingSymlinksInPath().standardizedFileURL
        let parent = parent.resolvingSymlinksInPath().standardizedFileURL
        try cancellation.check()
        let importingLibrary = mode == .prepare && inputImages != nil
        if !importingLibrary {
            try Self.validateFolders(source: source, parent: parent, mode: mode)
        }
        if mode == .tilesOnly || mode == .transfer {
            return try runPrepared(source: source, parent: parent, mode: mode, tileBuilder: tileBuilder,
                                   cardTileBuilder: syncTileBuilder, tileStorage: tileStorage, selectedGames: selectedGames,
                                   cardCapacity: cardCapacity, progress: progress)
        }
        let sync = mode == .sync
        let createsTiles = tileBuilder != nil || syncTileBuilder != nil
        if sync { try validateTransferSource(source, destination: parent) }
        var mergeTarget: URL?
        var mergeIdentity: [UInt64]?
        if importingLibrary {
            mergeIdentity = try directoryIdentity(parent)
            mergeTarget = parent
        } else if mode == .prepare, case let .update(selection) = prepareDestination {
            let target = parent.appendingPathComponent(selection.lastPathComponent, isDirectory: true)
            guard target.lastPathComponent == Self.primaryOutput(for: source, in: parent).lastPathComponent,
                  selection.deletingLastPathComponent().resolvingSymlinksInPath().path == parent.path,
                  source.path != target.path, !source.path.hasPrefix(target.path + "/"),
                  !target.path.hasPrefix(source.path + "/") else {
                throw BatchIssue("Выбери папку WBFS за пределами исходной папки.")
            }
            mergeIdentity = try directoryIdentity(target)
            mergeTarget = target
        }
        let card: CardGames
        if let mergeTarget {
            card = try cardGames(in: mergeTarget, readGameCubeDiscs: true)
        } else {
            card = try sync ? cardGames(in: parent) : CardGames()
        }
        let input: [URL]
        if let inputImages {
            guard (sync || importingLibrary), !inputImages.isEmpty else { throw BatchIssue("Выбери файлы для добавления на карту.") }
            input = try selectedImageFiles(inputImages, destination: sync ? parent : nil)
        } else {
            input = try listFiles(in: source)
        }
        let sourceWii = try sync || mergeTarget != nil ? Dictionary(uniqueKeysWithValues: input
            .filter { $0.pathExtension.lowercased() == "wbfs" }.map { ($0, try imageID($0)) }) : [:]
        let readyIDs = Set(sourceWii.values)
        let sourceTiles = sync ? Set(input.compactMap { file -> String? in
            let path = relativePath(of: file, in: source)
            guard tileStorageForWAD(path) == tileStorage else { return nil }
            return tileGameID(file.deletingPathExtension().lastPathComponent)
        }) : []
        let splitParts = Dictionary(grouping: input.filter { partNumber($0) != nil }, by: groupKey)
        let bases = Set(input.filter { $0.pathExtension.lowercased() == "wbfs" }.map(groupKey))
        if let orphan = splitParts.first(where: { !bases.contains($0.key) })?.value.first {
            throw BatchIssue("Для части «\(orphan.lastPathComponent)» нужен основной файл .wbfs в той же папке.")
        }
        var work: [Work] = []
        var usedWii: [String: String] = [:]
        var gameCubeNames: [String: String] = [:]
        var usedGameCube = Set<String>()
        var skippedGames = Set<String>()
        var tiles: [WiiTile] = []
        var cubeIDByFolder: [String: String] = [:]
        var converted = 0
        var copiedWii = 0
        var gameCube = 0
        var other = 0

        for inputFile in input {
            try cancellation.check()
            let name = inputFile.lastPathComponent
            switch inputFile.pathExtension.lowercased() {
            case "iso", "rvz":
                let header = try GameHeader(file: inputFile)
                let title = gameName(inputFile, id: header.id, fallback: header.title)
                if header.gameCube {
                    guard header.disc == 0 || header.disc == 1 else {
                        throw BatchIssue("Не поддерживается номер диска \(header.disc + 1) в «\(name)».")
                    }
                    guard usedGameCube.insert("\(header.id):\(header.disc)").inserted else {
                        throw BatchIssue("В папке есть два одинаковых диска GameCube с ID \(header.id).")
                    }
                    if mergeTarget != nil, card.cubeDiscs[header.id]?.contains(header.disc) == true {
                        skippedGames.insert("gc:\(header.id)")
                        continue
                    }
                    let folderName = gameCubeNames[header.id] ?? card.cube[header.id] ?? title
                    gameCubeNames[header.id] = folderName
                    cubeIDByFolder[folderName] = header.id
                    let discName = header.disc == 0 ? "game.iso" : "disc2.iso"
                    work.append(Work(label: name, folder: ["games", folderName],
                                     job: .copyGame([inputFile], names: [discName])))
                    if header.disc == 0 {
                        tiles.append(WiiTile(id: header.id, title: displayTitle(of: inputFile, id: header.id, fallback: header.title),
                                             folderName: folderName, gameCube: true))
                    }
                    gameCube += 1
                } else {
                    if mergeTarget != nil, card.wii[header.id] != nil {
                        skippedGames.insert("wii:\(header.id)")
                        continue
                    }
                    if readyIDs.contains(header.id) { continue }
                    try register(header.id, as: name, in: &usedWii)
                    let folderName = card.wii[header.id] ?? title
                    work.append(Work(label: name, folder: ["wbfs", folderName], job: .convert(inputFile, id: header.id)))
                    tiles.append(WiiTile(id: header.id, title: displayTitle(of: inputFile, id: header.id, fallback: header.title),
                                         folderName: folderName, gameCube: false))
                    converted += 1
                }
            case "wbfs":
                let id = try sourceWii[inputFile] ?? imageID(inputFile)
                if mergeTarget != nil, card.wii[id] != nil {
                    skippedGames.insert("wii:\(id)")
                    continue
                }
                let parts = (splitParts[groupKey(inputFile)] ?? []).sorted {
                    partNumber($0)! < partNumber($1)!
                }
                for (index, part) in parts.enumerated() where partNumber(part) != index + 1 {
                    throw BatchIssue("В наборе «\(name)» отсутствует часть .wbf\(index + 1). Все части должны быть вместе.")
                }
                try register(id, as: name, in: &usedWii)
                let title = card.wii[id] ?? gameName(inputFile, id: id, fallback: id)
                tiles.append(WiiTile(id: id, title: displayTitle(of: inputFile, id: id, fallback: title),
                                     folderName: title, gameCube: false))
                let payload = [inputFile] + parts
                let tooLarge = try payload.contains { try size($0) > fileLimit }
                if tooLarge {
                    work.append(Work(label: name, folder: ["wbfs", title], job: .convert(inputFile, id: id)))
                    converted += 1
                } else {
                    let names = ["\(id).wbfs"] + parts.indices.map { "\(id).wbf\($0 + 1)" }
                    work.append(Work(label: name, folder: ["wbfs", title], job: .copyGame(payload, names: names)))
                    copiedWii += 1
                }
            case "wfbs", "vbfs":
                throw BatchIssue("Проверь расширение «\(name)». Для готовых игр Wii используется .wbfs.")
            default:
                guard partNumber(inputFile) == nil else { continue }
                let relativeParent = relativePath(of: inputFile.deletingLastPathComponent(), in: source)
                let path = relativeParent + [name]
                let media = tileStorageForWAD(path)
                if sync {
                    guard let media, !createsTiles || media == tileStorage else { continue }
                    let filename = tileGameID(inputFile.deletingPathExtension().lastPathComponent)
                        .flatMap { card.tiles[media]?[$0] } ?? name
                    work.append(Work(label: name, folder: media.path, job: .copyGame([inputFile], names: [filename])))
                    continue
                }
                if let mergeTarget {
                    if let media {
                        let id = tileGameID(inputFile.deletingPathExtension().lastPathComponent)
                        if id.flatMap({ card.tiles[media]?[$0] }) != nil || (createsTiles && media == tileStorage) { continue }
                    }
                    let existing = try checkedDestination(path, in: mergeTarget)
                    if files.fileExists(atPath: existing.path) { continue }
                }
                if tileBuilder != nil && relativeParent.prefix(2).map({ $0.lowercased() }) == tileStorage.path.map({ $0.lowercased() }) {
                    continue
                }
                work.append(Work(label: name, folder: relativeParent, job: .copyOther(inputFile)))
                other += 1
            }
        }

        if let missingFirst = gameCubeNames.keys.sorted().first(where: {
            !usedGameCube.contains("\($0):0") && card.cubeDiscs[$0]?.contains(0) != true
        }) {
            throw BatchIssue("Для второго диска GameCube с ID \(missingFirst) добавь первый диск в исходную папку.")
        }
        let writtenGames = converted + copiedWii + gameCube
        guard writtenGames > 0 || !skippedGames.isEmpty else {
            throw BatchIssue("В выбранной папке нет игр .iso, .wbfs или .rvz.")
        }

        let indexURL = try sync ? checkedDestination(Self.syncPath, in: parent) : nil
        let oldIndex = try indexURL.map { try loadSyncIndex(at: $0) } ?? [:]
        let eligibleTiles = tiles.filter { !tileStorage.usesCFG || !$0.gameCube }
        let missing = sync || mergeTarget != nil
            ? eligibleTiles.filter { card.tiles[tileStorage]?[$0.id] == nil && !sourceTiles.contains($0.id) } : eligibleTiles
        var memoryCards = try sync ? planMemoryCards(folders: cubeIDByFolder, root: parent) : []
        var conversionDigests: [String: String] = [:]
        var reusableConversions = Set<String>()
        if sync {
            progress(BatchProgress(total: 0, completed: 0, activity: "Проверяю свободное место на карте"))
            var costs: [String: Int64] = [:]
            var overhead: Int64 = 0
            let knownIDs = Set(tiles.map(\.id))
            for item in work {
                try cancellation.check()
                let id = syncGameID(item, cubeIDByFolder: cubeIDByFolder)
                let cost: Int64
                switch item.job {
                case let .convert(file, id):
                    let checksum = try digest(file)
                    conversionDigests[id] = checksum
                    let target = try checkedDestination(item.folder + ["\(id).wbfs"], in: parent)
                    if let record = oldIndex[id], record.source == checksum, record.folder == item.folder[1],
                       try currentRecordMatches(record, destination: target) {
                        reusableConversions.insert(id)
                        cost = 0
                    } else {
                        cost = try estimatedWBFSSize(file)
                    }
                case let .copyGame(payload, names):
                    cost = try zip(payload, names).reduce(Int64(0)) { total, entry in
                        let (file, name) = entry
                        let target = try checkedDestination(item.folder + [name], in: parent)
                        if file.pathExtension.lowercased() == "rvz", let length = try GameHeader(file: file).rvzISOSize {
                            return total + (try matchingDecodedImage(file, at: target, length: length) ? 0 : allocatedSize(length))
                        }
                        return total + (try equalFiles(file, target) ? 0 : allocatedSize(try size(file)))
                    }
                case .copyOther: cost = 0
                }
                if let id, knownIDs.contains(id) { costs[id, default: 0] += cost } else { overhead += cost }
            }
            for card in memoryCards { costs[card.id, default: 0] += card.requiredSpace }
            // A file selection already identifies the games. Keep the review for existing
            // games and let the capacity check reopen it if the new games do not fit.
            let onlyNewImages = inputImages != nil && tiles.allSatisfy {
                card.wii[$0.id] == nil && card.cube[$0.id] == nil
            }
            let reviewedGames = selectedGames ?? (onlyNewImages ? knownIDs : nil)
            try checkCardCapacity(tiles, costs: costs, additional: overhead, root: parent, limit: cardCapacity,
                                  selected: reviewedGames, generatedTiles: syncTileBuilder != nil || tileBuilder != nil ? missing : [], memoryCards: &memoryCards)
            if let selectedGames {
                work = work.filter { item in
                    guard let id = syncGameID(item, cubeIDByFolder: cubeIDByFolder), knownIDs.contains(id) else { return true }
                    return selectedGames.contains(id)
                }
            }
            let cubeDiscs = Dictionary(grouping: work.filter { $0.folder.first == "games" }, by: \.folder)
            var scheduled = Set<[String]>()
            work = work.compactMap { item in
                guard let discs = cubeDiscs[item.folder], discs.count > 1 else { return item }
                guard scheduled.insert(item.folder).inserted else { return nil }
                let filesByName = discs.flatMap { disc -> [(URL, String)] in
                    guard case let .copyGame(files, names) = disc.job else { return [] }
                    return Array(zip(files, names))
                }.sorted { $0.1 == "game.iso" && $1.1 != "game.iso" }
                return Work(label: item.folder[1], folder: item.folder,
                            job: .copyGame(filesByName.map(\.0), names: filesByName.map(\.1)))
            }
        }
        let missingTiles = missing.filter { selectedGames?.contains($0.id) ?? true }
        let builder = if sync || mergeTarget != nil, !missingTiles.isEmpty, let syncTileBuilder { try syncTileBuilder() } else { tileBuilder }
        let staging = parent.appendingPathComponent(".wii-wbfs-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        var retainStaging = false
        defer { if !retainStaging { try? files.removeItem(at: staging) } }
        var bytes: Int64 = 0
        var writtenBytes: Int64 = 0
        let total = work.count + (builder == nil ? 0 : missingTiles.count)
        var syncIndex = oldIndex
        var syncConverted = 0
        var syncWii = 0
        var syncCube = 0
        var syncTiles = 0

        for (index, item) in work.enumerated() {
            try cancellation.check()
            progress(BatchProgress(total: total, completed: index, activity: item.label))
            let transaction = sync ? staging.appendingPathComponent(".game-\(index)", isDirectory: true) : staging
            defer { if sync && !retainStaging { try? files.removeItem(at: transaction) } }
            let folder = item.folder.reduce(transaction) { $0.appendingPathComponent($1, isDirectory: true) }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let indexBeforeGame = syncIndex
            var obsoleteParts: [[String]] = []
            do {
                switch item.job {
                case let .convert(inputFile, id):
                    let output = folder.appendingPathComponent("\(id).wbfs")
                    if reusableConversions.contains(id) { continue }
                    let sourceDigest = conversionDigests[id]
                    let destination = try sync ? checkedDestination(item.folder + [output.lastPathComponent], in: parent) : nil
                    guard !files.fileExists(atPath: output.path) else {
                        throw BatchIssue("Файл назначения уже существует.")
                    }
                    try withDecodedImage(inputFile) { image in
                        _ = try invoke(["COPY", "--wbfs", "--esc=", "--split-size", splitSize, image.path, output.path])
                    }
                    guard try imageID(output) == id else {
                        throw BatchIssue("Код игры в копии не совпадает с исходным.")
                    }
                    let parts = try imageParts(at: output)
                    guard !parts.isEmpty else { throw BatchIssue("Конвертер не создал образ.") }
                    for part in parts {
                        let length = try size(part)
                        guard length > 0 && length <= fileLimit else {
                            throw BatchIssue("Размер выходной части не подходит для FAT32.")
                        }
                        bytes += length
                    }
                    if inputFile.pathExtension.lowercased() == "rvz", !verifyPrepared {
                        try verifyWiiData(output)
                    }
                    if let sourceDigest, let destination {
                        let expected = Set(parts.map(\.lastPathComponent))
                        obsoleteParts += try outdatedParts(for: destination, folder: item.folder, keeping: expected)
                        let digests = try Dictionary(uniqueKeysWithValues: parts.map { ($0.lastPathComponent, try digest($0)) })
                        syncIndex[id] = SyncRecord(source: sourceDigest, folder: item.folder[1], files: digests)
                        syncConverted += 1
                    }
                case let .copyGame(payload, names):
                    if sync, item.folder[0] == "wbfs", let name = names.first {
                        let destination = try checkedDestination(item.folder + [name], in: parent)
                        obsoleteParts += try outdatedParts(for: destination, folder: item.folder, keeping: Set(names))
                        syncIndex.removeValue(forKey: destination.deletingPathExtension().lastPathComponent)
                    }
                    var copied = false
                    for (source, name) in zip(payload, names) {
                        try cancellation.check()
                        let target = folder.appendingPathComponent(name)
                        if source.pathExtension.lowercased() == "rvz" {
                            let header = try GameHeader(file: source)
                            guard let length = header.rvzISOSize, header.gameCube, length <= fileLimit else {
                                throw BatchIssue("Размер распакованного образа GameCube не подходит для FAT32.")
                            }
                            if sync {
                                let installed = try checkedDestination(item.folder + [name], in: parent)
                                if try matchingDecodedImage(source, at: installed, length: length) { continue }
                            }
                            try decodeRVZ(source, to: target, header: header)
                            bytes += length
                            copied = true
                            continue
                        }
                        let length = try size(source)
                        guard length <= fileLimit else {
                            throw BatchIssue("Образ GameCube превышает лимит размера файла FAT32.")
                        }
                        if sync {
                            let target = try checkedDestination(item.folder + [name], in: parent)
                            if try equalFiles(source, target) { continue }
                        }
                        try copyGameFile(source, to: target, size: length, toCard: sync,
                                         total: total, completed: index, progress: progress)
                        bytes += length
                        copied = true
                    }
                    if sync, copied {
                        switch item.folder[0] {
                        case "wbfs": syncWii += 1
                        case "games": syncCube += 1
                        default: syncTiles += 1
                        }
                    }
                case let .copyOther(file):
                    try files.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
                    bytes += try size(file)
                }
                if sync {
                    progress(BatchProgress(total: total, completed: index, activity: "Сохраняю \(item.label) на накопителе"))
                    var additional: [ReadyFile] = []
                    if indexBeforeGame != syncIndex {
                        let file = transaction.appendingPathComponent(Self.syncPath[0])
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = .sortedKeys
                        try encoder.encode(syncIndex).write(to: file, options: .atomic)
                        additional.append(ReadyFile(url: file, path: Self.syncPath))
                    }
                    writtenBytes += try publishPrepared(from: transaction, to: parent, updating: true,
                                                        additional: additional, removals: obsoleteParts,
                                                        gameFolder: item.folder,
                                                        retainStaging: { retainStaging = true })
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw BatchIssue("«\(item.label)»\n\(BatchIssue.explain(error))")
            }
        }

        let verification = verifyPrepared && mode == .prepare && writtenGames > 0 ? try diagnose(source: staging, progress: progress) : nil
        if let verification, verification.failed > 0 { throw GameDoctorFailure(report: verification) }

        var tileReport: WiiTileReport?
        if let builder, !missingTiles.isEmpty {
            let entries = missingTiles.map { tile in
                let path = tile.gameCube ? "games/\(tile.folderName)/game.iso" : "wbfs/\(tile.folderName)/\(tile.id).wbfs"
                let written = staging.appendingPathComponent(path)
                let disc: URL
                if sync, !tile.gameCube, let ready = sourceWii.first(where: { $0.value == tile.id })?.key {
                    disc = ready
                } else if sync && !files.fileExists(atPath: written.path) {
                    disc = parent.appendingPathComponent(path)
                } else {
                    disc = written
                }
                return TileInput(tile: tile, disc: disc)
            }
            let batch = try makeTiles(entries, in: staging, builder: builder, storage: tileStorage,
                                      completed: work.count, total: total, progress: progress,
                                      errorName: sync || mergeTarget != nil ? "Ошибки плиток \(UUID().uuidString.prefix(8)).txt" : "Ошибки плиток.txt")
            tileReport = batch.report
            bytes += batch.bytes
        }

        progress(BatchProgress(total: total, completed: total, activity: sync ? "Обновляю карту" : "Сохраняю готовую папку"))
        try cancellation.check()
        if sync {
            let saves = try installMemoryCards(memoryCards, selected: selectedGames, staging: staging, progress: progress)
            writtenBytes += saves.bytes
            writtenBytes += try publishPrepared(from: staging, to: parent,
                                                retainStaging: { retainStaging = true })
            builder?.saveChannelIDs()
            let report = WiiTileReport(installedFiles: syncTiles + (tileReport?.installedFiles ?? 0),
                                       standardBanners: tileReport?.standardBanners ?? 0, errors: tileReport?.errors ?? [])
            return BatchResult(folder: parent, converted: syncConverted, copiedWii: syncWii, gameCube: syncCube,
                               other: 0, bytes: writtenBytes, tiles: report, savesCopied: saves.copied, saveBackups: saves.backups, memoryCardsCreated: saves.count, memoryCardWarnings: saves.warnings)
        }
        try cancellation.check()
        let target: URL
        if let mergeTarget {
            guard try directoryIdentity(mergeTarget) == mergeIdentity else {
                throw BatchIssue("Папка WBFS изменилась во время подготовки. Запусти обновление ещё раз.")
            }
            target = mergeTarget
            bytes = try publishPrepared(from: staging, to: target, retainStaging: { retainStaging = true })
        } else {
            if case let .new(selection) = prepareDestination {
                target = parent.appendingPathComponent(selection.lastPathComponent, isDirectory: true)
                let base = Self.primaryOutput(for: source, in: parent).lastPathComponent
                let name = target.lastPathComponent
                let suffix = name.dropFirst(base.count + 1)
                guard selection.deletingLastPathComponent().resolvingSymlinksInPath().path == parent.path,
                      name == base || (name.hasPrefix(base + " ") && (Int(suffix) ?? 0) >= 2) else {
                    throw BatchIssue("Место сохранения изменилось. Выбери папку ещё раз.")
                }
            } else {
                target = Self.outputPlan(for: source, in: parent)
            }
            guard !files.fileExists(atPath: target.path),
                  (try? files.destinationOfSymbolicLink(atPath: target.path)) == nil else {
                throw BatchIssue("Папка «\(target.lastPathComponent)» уже появилась. Запусти подготовку ещё раз.")
            }
            try files.moveItem(at: staging, to: target)
        }
        builder?.saveChannelIDs()
        return BatchResult(folder: target, converted: converted, copiedWii: copiedWii,
                           gameCube: gameCube, other: other, bytes: bytes, tiles: tileReport,
                           verification: verification, skippedExisting: skippedGames.count)
    }

    private struct TileInput {
        let tile: WiiTile
        let disc: URL
    }

    private struct ReadyFile {
        let url: URL
        let path: [String]
    }

    private struct CardGames {
        var wii: [String: String] = [:]
        var cube: [String: String] = [:]
        var cubeDiscs: [String: Set<UInt8>] = [:]
        var tiles: [WiiTileStorage: [String: String]] = [:]
    }

    private struct SyncRecord: Codable, Equatable {
        let source: String
        let folder: String
        let files: [String: String]
    }

    private static let syncPath = [".wii-wbfs-sync.json"]

    private func tileGameID(_ name: String) -> String? {
        guard name.hasSuffix("]"), name.count >= 9 else { return nil }
        let tail = name.suffix(9)
        let id = String(tail.dropFirst(2).dropLast()).uppercased()
        return tail.hasPrefix(" [") && Self.isGameID(id) ? id : nil
    }

    private func tileStorageForWAD(_ path: [String]) -> WiiTileStorage? {
        guard path.count == 3, path[0].lowercased() == "wad", path[2].lowercased().hasSuffix(".wad") else { return nil }
        return WiiTileStorage.allCases.first { path[1].caseInsensitiveCompare($0.folderName) == .orderedSame }
    }

    private func validateTransferSource(_ source: URL, destination: URL) throws {
        if source.path.hasPrefix(destination.path + "/"),
           let directory = source.pathComponents.dropFirst(destination.pathComponents.count).first,
           ["wbfs", "games", "wad"].contains(directory.lowercased()) {
            throw BatchIssue("Выбери накопитель, на котором исходная папка находится за пределами wbfs, games и wad.")
        }
    }

    private func cardGames(in root: URL, readGameCubeDiscs: Bool = false) throws -> CardGames {
        var result = CardGames()
        for kind in ["wbfs", "games", "wad"] {
            let start = try checkedDestination([kind, ".wii-wbfs-check"], in: root).deletingLastPathComponent()
            guard files.fileExists(atPath: start.path) else { continue }
            for file in try listFiles(in: start) {
                let path = relativePath(of: file, in: root)
                guard path.count == 3 else { continue }
                if kind == "wbfs", file.pathExtension.lowercased() == "wbfs" {
                    let name = file.deletingPathExtension().lastPathComponent.uppercased()
                    let id = readGameCubeDiscs && !Self.isGameID(name) ? try imageID(file) : name
                    guard Self.isGameID(id) else { continue }
                    if result.wii.updateValue(path[1], forKey: id) != nil {
                        throw BatchIssue("На карте несколько образов Wii с кодом \(id).")
                    }
                } else if kind == "games", readGameCubeDiscs,
                          ["game.iso", "disc2.iso"].contains(path[2].lowercased()) {
                    let header = try GameHeader(file: file)
                    guard header.gameCube, header.disc == (path[2].lowercased() == "game.iso" ? 0 : 1),
                          result.cube[header.id].map({ $0 == path[1] }) ?? true,
                          result.cubeDiscs[header.id, default: []].insert(header.disc).inserted else {
                        throw BatchIssue("Неверный или повторный диск GameCube в «\(path.joined(separator: "/"))».")
                    }
                    result.cube[header.id] = path[1]
                } else if kind == "games", path[2].lowercased() == "game.iso",
                          let id = tileGameID(path[1]) {
                    if result.cube.updateValue(path[1], forKey: id) != nil {
                        throw BatchIssue("На карте несколько папок GameCube с кодом \(id).")
                    }
                } else if let storage = tileStorageForWAD(path), let id = tileGameID(file.deletingPathExtension().lastPathComponent) {
                    if result.tiles[storage, default: [:]].updateValue(path[2], forKey: id) != nil {
                        throw BatchIssue("На карте несколько файлов плиток с кодом \(id).")
                    }
                }
            }
        }
        return result
    }

    private func loadSyncIndex(at url: URL) throws -> [String: SyncRecord] {
        guard files.fileExists(atPath: url.path) else { return [:] }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) <= 16 * 1024 * 1024 else {
            throw BatchIssue("Служебный список Wii WBFS на карте недоступен или слишком велик.")
        }
        return (try? JSONDecoder().decode([String: SyncRecord].self, from: Data(contentsOf: url))) ?? [:]
    }

    private func digest(_ url: URL) throws -> String {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var hash = SHA256()
        while let data = try reader.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
            try cancellation.check()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func imageParts(at base: URL) throws -> [URL] {
        let parent = base.deletingLastPathComponent()
        guard files.fileExists(atPath: parent.path) else { return [] }
        let contents = try files.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isRegularFileKey])
        return contents.filter {
            $0.lastPathComponent.caseInsensitiveCompare(base.lastPathComponent) == .orderedSame ||
                (partNumber($0) != nil &&
                 $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(
                    base.deletingPathExtension().lastPathComponent
                 ) == .orderedSame)
        }
    }

    private func currentRecordMatches(_ record: SyncRecord, destination: URL) throws -> Bool {
        let parts = try imageParts(at: destination)
        guard !record.files.isEmpty, Set(parts.map(\.lastPathComponent)) == Set(record.files.keys) else { return false }
        for part in parts {
            let values = try part.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true,
                  try digest(part) == record.files[part.lastPathComponent] else { return false }
        }
        return true
    }

    private func outdatedParts(for base: URL, folder: [String], keeping names: Set<String>) throws -> [[String]] {
        let lowercased = Set(names.map { $0.lowercased() })
        return try imageParts(at: base).filter {
            partNumber($0) != nil && !lowercased.contains($0.lastPathComponent.lowercased())
        }.map { folder + [$0.lastPathComponent] }
    }

    private func runPrepared(
        source: URL, parent: URL, mode: BatchMode, tileBuilder: (any WiiTileBuilding)?,
        cardTileBuilder: (() throws -> any WiiTileBuilding)?, tileStorage: WiiTileStorage,
        selectedGames: Set<String>?, cardCapacity: Int64?,
        progress: (BatchProgress) -> Void
    ) throws -> BatchResult {
        if mode == .tilesOnly && (source.path != parent.path || tileBuilder == nil) {
            throw BatchIssue("Для создания плиток в папке с играми нужен ключ BootMii.")
        }
        if mode == .transfer { try validateTransferSource(source, destination: parent) }

        let input = try listFiles(in: source).map {
            ReadyFile(url: $0, path: relativePath(of: $0, in: source))
        }
        let wii = input.filter {
            $0.path.count >= 2 && $0.path[0].lowercased() == "wbfs" &&
                ($0.url.pathExtension.lowercased() == "wbfs" || partNumber($0.url) != nil)
        }
        let wiiBases = wii.filter { $0.url.pathExtension.lowercased() == "wbfs" }
        let parts = Dictionary(grouping: wii.filter { partNumber($0.url) != nil }, by: { groupKey($0.url) })
        let baseKeys = Set(wiiBases.map { groupKey($0.url) })
        for (base, pieces) in parts {
            guard baseKeys.contains(base),
                  pieces.compactMap({ partNumber($0.url) }).sorted() == Array(1...pieces.count) else {
                throw BatchIssue("Проверь полный набор частей WBFS для «\(pieces[0].url.lastPathComponent)».")
            }
        }
        let cube = input.filter {
            $0.path.count == 3 && $0.path[0].lowercased() == "games" &&
                ["game.iso", "disc2.iso"].contains($0.path[2].lowercased())
        }
        let cubeFirst = cube.filter { $0.path[2].lowercased() == "game.iso" }
        let cubeFolders = Set(cubeFirst.map { $0.url.deletingLastPathComponent() })
        for file in cube where !cubeFolders.contains(file.url.deletingLastPathComponent()) {
            throw BatchIssue("В папке «\(file.path[1])» нужен первый диск game.iso.")
        }
        guard !wiiBases.isEmpty || !cubeFirst.isEmpty else {
            throw BatchIssue("Выбери готовую папку, внутри которой находятся wbfs или games.")
        }

        let createsTiles = tileBuilder != nil || cardTileBuilder != nil
        if mode == .tilesOnly && tileStorage.usesCFG && wiiBases.isEmpty {
            throw BatchIssue("В папке только игры GameCube. Для их плиток выбери USB Loader GX.")
        }
        let existingTiles = input.filter { file in
            guard let media = tileStorageForWAD(file.path) else { return false }
            return !createsTiles || media == tileStorage
        }
        let knownTileNames = Set(existingTiles.map { $0.path[2].lowercased() })
        let knownTileIDs = Set(existingTiles.compactMap { tileGameID($0.url.deletingPathExtension().lastPathComponent) })
        var entries: [TileInput] = []
        var choices: [WiiTile] = []
        var wiiIDs: [String: String] = [:]
        var cubeIDs: [String: String] = [:]
        var usedIDs: [String: String] = [:]
        for file in wiiBases + cubeFirst {
            try cancellation.check()
            let gameCube = file.path[0].lowercased() == "games"
            let header = gameCube ? try GameHeader(file: file.url) : nil
            if let header, !header.gameCube || header.disc != 0 {
                throw BatchIssue("«\(file.url.lastPathComponent)» не является первым диском GameCube.")
            }
            let id = try header?.id ?? imageID(file.url)
            try register(id, as: file.url.lastPathComponent, in: &usedIDs)
            if gameCube {
                cubeIDs[file.path[1]] = id
            } else {
                wiiIDs[groupKey(file.url)] = id
            }
            let name = gameName(file.url, id: id, fallback: header?.title ?? id)
            let tile = WiiTile(id: id, title: displayTitle(of: file.url, id: id, fallback: header?.title ?? name),
                               folderName: name, gameCube: gameCube)
            choices.append(tile)
            guard createsTiles, !gameCube || !tileStorage.usesCFG else { continue }
            let tileFilename = name + ".wad"
            // In explicit tile-only mode refresh the matching GameCube shortcut in place.
            // Other files and shortcuts with a custom filename remain user-owned.
            let refresh = mode == .tilesOnly && gameCube && knownTileNames.contains(tileFilename.lowercased())
            if !refresh && (knownTileIDs.contains(id) || knownTileNames.contains(tileFilename.lowercased())) { continue }
            let destination = try checkedDestination(tileStorage.path + [tileFilename], in: parent)
            if !refresh && files.fileExists(atPath: destination.path) { continue }
            entries.append(TileInput(tile: tile, disc: file.url))
        }

        func gameID(for file: ReadyFile) -> String? {
            switch file.path[0].lowercased() {
            case "wbfs": wiiIDs[groupKey(file.url)]
            case "games": cubeIDs[file.path[1]]
            default: tileGameID(file.url.deletingPathExtension().lastPathComponent)
            }
        }

        let discNames = Dictionary(uniqueKeysWithValues: cubeFirst.map { ($0.path[1], $0.path[2]) })
        var memoryCards = try mode == .transfer ? planMemoryCards(folders: cubeIDs, discNames: discNames, root: parent) : []
        let transferFiles = mode == .transfer ? wii + cube + existingTiles : []
        let knownIDs = Set(choices.map(\.id))
        var toCopy: [ReadyFile] = []
        var replaceableTiles = Set<[String]>()
        var differentImages = Set<String>()
        var costs: [String: Int64] = [:]
        var overhead: Int64 = 0
        if mode == .transfer {
            progress(BatchProgress(total: 0, completed: 0, activity: "Проверяю свободное место на карте"))
            for file in transferFiles {
                try cancellation.check()
                let id = gameID(for: file).flatMap { knownIDs.contains($0) ? $0 : nil }
                let length = try size(file.url)
                guard length <= fileLimit else {
                    throw BatchIssue("«\(file.url.lastPathComponent)» превышает лимит FAT32. Сначала используй режим «Подготовить игры».")
                }
                let root = file.path[0].lowercased()
                let path = if let media = tileStorageForWAD(file.path) {
                    media.path + [file.path[2]]
                } else {
                    [root] + file.path.dropFirst()
                }
                let canonical = ReadyFile(url: file.url, path: path)
                let target = try checkedDestination(path, in: parent)
                if root == "wad", let id, cubeIDs.values.contains(id),
                   files.fileExists(atPath: target.path), try !equalFiles(file.url, target),
                   length <= 32 * 1024 * 1024, try size(target) <= 32 * 1024 * 1024,
                   try WiiTileBuilder.sameShortcut(Data(contentsOf: target), Data(contentsOf: file.url)) {
                    replaceableTiles.insert(path)
                } else if let id, root != "wad", files.fileExists(atPath: target.path) {
                    if try !equalFiles(file.url, target) {
                        guard selectedGames?.contains(id) != true else {
                            throw BatchIssue("На накопителе другой образ \(id). Для замены выбери «Игры на накопителе».")
                        }
                        differentImages.insert(id)
                    }
                    continue
                } else if try !needsCopy(canonical, to: parent) {
                    continue
                }
                if let id {
                    costs[id, default: 0] += allocatedSize(length)
                    if selectedGames?.contains(id) ?? true { toCopy.append(canonical) }
                } else {
                    overhead += allocatedSize(length)
                    toCopy.append(canonical)
                }
            }
            for card in memoryCards { costs[card.id, default: 0] += card.requiredSpace }
            try checkCardCapacity(choices, costs: costs, additional: overhead, root: parent,
                                  limit: cardCapacity, selected: selectedGames, generatedTiles: entries.map(\.tile),
                                  differentImages: differentImages, memoryCards: &memoryCards)
        }
        if let selectedGames { entries.removeAll { !selectedGames.contains($0.tile.id) } }
        let builder = if !entries.isEmpty, let cardTileBuilder { try cardTileBuilder() } else { tileBuilder }

        let staging = parent.appendingPathComponent(".wii-wbfs-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        var retainStaging = false
        defer { if !retainStaging { try? files.removeItem(at: staging) } }

        let total = toCopy.count + entries.count
        var bytes: Int64 = 0
        var copiedWii = 0
        var copiedCube = 0
        var copiedTiles = 0
        let groups = Dictionary(grouping: toCopy, by: transferGroup)
        var processed = Set<[String]>()
        var completed = 0
        for file in toCopy {
            let group = transferGroup(file)
            guard processed.insert(group).inserted, let members = groups[group] else { continue }
            try cancellation.check()
            let folder = file.path.first == "wad" ? nil : Array(file.path.dropLast())
            let transaction = staging.appendingPathComponent(".game-\(completed)", isDirectory: true)
            defer { if !retainStaging { try? files.removeItem(at: transaction) } }
            for member in members {
                let target = try checkedDestination(member.path, in: transaction)
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try copyGameFile(member.url, to: target, size: size(member.url), toCard: true,
                                 total: total, completed: completed, progress: progress)
                completed += 1
            }
            let name = group.last ?? file.url.lastPathComponent
            progress(BatchProgress(total: total, completed: completed - 1, activity: "Сохраняю \(name) на накопителе"))
            bytes += try publishPrepared(from: transaction, to: parent, updating: replaceableTiles.contains(file.path), gameFolder: folder,
                                         retainStaging: { retainStaging = true })
            switch group.first {
            case "wbfs": copiedWii += 1
            case "games": copiedCube += 1
            default: copiedTiles += members.count
            }
        }

        let saves = try installMemoryCards(memoryCards, selected: selectedGames, staging: staging, progress: progress)
        bytes += saves.bytes
        var tileReport: WiiTileReport?
        if let builder, !entries.isEmpty {
            let generated = try makeTiles(entries, in: staging, builder: builder, storage: tileStorage,
                                          completed: toCopy.count, total: total, progress: progress,
                                          errorName: "Ошибки плиток \(UUID().uuidString.prefix(8)).txt",
                                          refreshing: mode == .tilesOnly ? parent : nil)
            let report = generated.report
            tileReport = WiiTileReport(installedFiles: copiedTiles + report.installedFiles,
                                       standardBanners: report.standardBanners, errors: report.errors)
            bytes += generated.bytes
        } else if mode == .tilesOnly || !existingTiles.isEmpty {
            tileReport = WiiTileReport(installedFiles: copiedTiles, standardBanners: 0, errors: [])
        }

        progress(BatchProgress(total: total, completed: total, activity: "Сохраняю результат"))
        try publishPrepared(from: staging, to: parent, updating: mode == .tilesOnly, retainStaging: { retainStaging = true })
        builder?.saveChannelIDs()
        let tileFolder = tileStorage.path.reduce(parent) { $0.appendingPathComponent($1, isDirectory: true) }
        let resultFolder = mode == .tilesOnly && files.fileExists(atPath: tileFolder.path) ? tileFolder : parent
        return BatchResult(folder: resultFolder, converted: 0, copiedWii: copiedWii, gameCube: copiedCube,
                           other: 0, bytes: bytes, tiles: tileReport, savesCopied: saves.copied, saveBackups: saves.backups, memoryCardsCreated: saves.count, memoryCardWarnings: saves.warnings)
    }

    private func installMemoryCards(_ cards: [GameCubeMemoryCard], selected: Set<String>?, staging: URL,
                                    progress: (BatchProgress) -> Void) throws -> (count: Int, bytes: Int64, warnings: [String], copied: Int, backups: [String]) {
        var warnings: [String] = []
        var count = 0
        var bytes: Int64 = 0
        var copied = 0
        var backups: [String] = []
        let active = cards.filter { selected?.contains($0.id) ?? true }
        for (index, card) in active.enumerated() {
            try cancellation.check()
            progress(BatchProgress(total: active.count, completed: index, activity: "Карта памяти GameCube · " + card.id))
            warnings += card.sourceWarnings
            if let copy = card.incoming {
                let (written, backup) = try copy.install(target: card.target, staging: staging)
                bytes += written
                copied += 1
                if let backup { backups.append(backup) }
                continue
            }
            if card.existingSize > 0 {
                do { _ = try GameCubeMemoryCard.inspect(card.target) }
                catch { warnings.append(BatchIssue.explain(error)) }
                continue
            }
            let written = try card.install(in: staging)
            if written > 0 { count += 1 }
            bytes += written
        }
        return (count, bytes, warnings, copied, backups)
    }

    private func transferGroup(_ file: ReadyFile) -> [String] {
        if file.path.first == "wad" { return file.path }
        if file.path.count == 2 {
            return [file.path[0], file.url.deletingPathExtension().lastPathComponent.lowercased()]
        }
        return Array(file.path.dropLast())
    }

    private func copyGameFile(_ source: URL, to target: URL, size: Int64, toCard: Bool,
                              total: Int, completed: Int, progress: (BatchProgress) -> Void) throws {
        func report(_ written: Int64) {
            progress(BatchProgress(total: total, completed: completed, activity: source.lastPathComponent,
                                   file: .init(written: written, size: size)))
        }
        try cancellation.check()
        report(0)
        // Keep same-volume library imports cheap on filesystems that support cloning.
        if !toCard, clonefile(source.path, target.path, 0) == 0 {
            report(size)
            return
        }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let descriptor = try target.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw POSIXError(.EINVAL) }
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return descriptor
        }
        let writer = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? writer.close() }
        var copiedHash = SHA256()
        var written: Int64 = 0
        var lastUpdate: TimeInterval = 0
        while let data = try reader.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
            try cancellation.check()
            guard Int64(data.count) <= size - written else { throw cardSourceChanged(source) }
            if toCard { copiedHash.update(data: data) }
            try writer.write(contentsOf: data)
            written += Int64(data.count)
            let now = ProcessInfo.processInfo.systemUptime
            if written == size || now - lastUpdate >= 0.15 {
                report(written)
                lastUpdate = now
            }
        }
        guard written == size else { throw cardSourceChanged(source) }
        try cancellation.check()
        if !toCard {
            try writer.close()
            guard copyfile(source.path, target.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return
        }
        progress(BatchProgress(total: total, completed: completed, activity: "Проверяю запись · " + source.lastPathComponent))
        try writer.synchronize()
        try writer.close()
        let expected = copiedHash.finalize().map { String(format: "%02x", $0) }.joined()
        guard try digest(target) == expected else {
            throw BatchIssue("Ошибка проверки записи «\(source.lastPathComponent)». Повтори перенос.")
        }
    }

    private func cardSourceChanged(_ source: URL) -> BatchIssue {
        BatchIssue("Размер «\(source.lastPathComponent)» изменился во время копирования.")
    }

    private func makeTiles(
        _ entries: [TileInput], in staging: URL, builder: any WiiTileBuilding,
        storage: WiiTileStorage, completed: Int, total: Int, progress: (BatchProgress) -> Void,
        errorName: String = "Ошибки плиток.txt", refreshing root: URL? = nil
    ) throws -> (report: WiiTileReport, bytes: Int64) {
        let folder = storage.path.reduce(staging) { $0.appendingPathComponent($1, isDirectory: true) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var succeeded = 0
        var standard = 0
        var bytes: Int64 = 0
        var problems: [String] = []
        for (index, entry) in entries.enumerated() {
            try cancellation.check()
            let tile = entry.tile
            progress(BatchProgress(total: total, completed: completed + index, activity: "Плитка для \(tile.title)"))
            do {
                let banner = try? extractBanner(from: entry.disc, in: staging)
                try cancellation.check()
                let result = try builder.make(tile, gameBanner: banner)
                try cancellation.check()
                let target = folder.appendingPathComponent(tile.folderName + ".wad")
                if let root, tile.gameCube {
                    let existing = try checkedDestination(storage.path + [target.lastPathComponent], in: root)
                    if files.fileExists(atPath: existing.path) {
                        guard !result.standardBanner, try size(existing) <= 32 * 1024 * 1024,
                              try WiiTileBuilder.sameShortcut(Data(contentsOf: existing), result.wad) else {
                            throw BatchIssue("Старая плитка сохранена. Проверь картинку игры, код канала и выбор SD или USB.")
                        }
                    }
                }
                guard !files.fileExists(atPath: target.path) else {
                    throw BatchIssue("WAD с таким именем уже есть среди исходных файлов.")
                }
                try result.wad.write(to: target, options: [.atomic])
                bytes += Int64(result.wad.count)
                succeeded += 1
                if result.standardBanner { standard += 1 }
            } catch {
                try cancellation.check()
                problems.append("\(tile.title) [\(tile.id)]\n\(BatchIssue.explain(error))")
            }
        }
        if !problems.isEmpty {
            try problems.joined(separator: "\n\n").write(
                to: folder.appendingPathComponent(errorName), atomically: true, encoding: .utf8
            )
        }
        return (WiiTileReport(installedFiles: succeeded, standardBanners: standard, errors: problems), bytes)
    }

    func checkedDestination(_ path: [String], in root: URL) throws -> URL {
        var current = root
        for (index, component) in path.enumerated() {
            current.appendPathComponent(component)
            var directory: ObjCBool = false
            if (try? files.destinationOfSymbolicLink(atPath: current.path)) != nil ||
                (files.fileExists(atPath: current.path, isDirectory: &directory) &&
                 directory.boolValue != (index < path.count - 1)) {
                throw BatchIssue("На месте «\(path.joined(separator: "/"))» уже есть несовместимый файл, папка или ссылка.")
            }
        }
        return current
    }

    private func equalFiles(_ first: URL, _ second: URL) throws -> Bool {
        guard files.fileExists(atPath: second.path) else { return false }
        let existing = try second.resourceValues(forKeys: [.isRegularFileKey])
        guard existing.isRegularFile == true, try size(first) == size(second) else { return false }
        return files.contentsEqual(atPath: first.path, andPath: second.path)
    }

    private func needsCopy(_ file: ReadyFile, to root: URL) throws -> Bool {
        let target = try checkedDestination(file.path, in: root)
        guard files.fileExists(atPath: target.path) else { return true }
        guard try equalFiles(file.url, target) else {
            throw BatchIssue("«\(file.path.joined(separator: "/"))» уже есть в месте назначения и отличается. Существующий файл сохранён.")
        }
        return false
    }

    @discardableResult
    private func publishPrepared(
        from staging: URL, to root: URL, updating: Bool = false, additional: [ReadyFile] = [],
        removals: [[String]] = [], gameFolder: [String]? = nil, retainStaging: () -> Void = {}
    ) throws -> Int64 {
        try cancellation.check()
        let staged = try listFiles(in: staging).map { url in
            ReadyFile(url: url, path: relativePath(of: url, in: staging))
        }
        let pending = try (staged + additional).filter { file in
            if !updating { return try needsCopy(file, to: root) }
            return try !equalFiles(file.url, checkedDestination(file.path, in: root))
        }
        let removable = try removals.map { try checkedDestination($0, in: root) }
        let backupFolder = staging.appendingPathComponent(".previous", isDirectory: true)
        if updating { try files.createDirectory(at: backupFolder, withIntermediateDirectories: false) }
        var backups: [(original: URL, saved: URL)] = []
        var moved: [(source: URL, target: URL)] = []
        var created: [URL] = []
        var bytes: Int64 = 0

        func preserve(_ target: URL) throws {
            guard updating, files.fileExists(atPath: target.path) else { return }
            let values = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw BatchIssue("«\(target.lastPathComponent)» нельзя заменить.")
            }
            let relative = relativePath(of: target, in: root)
            let saved = relative.reduce(backupFolder) { $0.appendingPathComponent($1) }
            try files.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: target, to: saved)
            backups.append((target, saved))
        }

        func createParents(of path: [String]) throws {
            var parent = root
            for part in path.dropLast() {
                parent.appendPathComponent(part, isDirectory: true)
                if !files.fileExists(atPath: parent.path) {
                    try files.createDirectory(at: parent, withIntermediateDirectories: false)
                    created.append(parent)
                }
            }
        }

        do {
            var promotedFolder: [String]?
            if let gameFolder, gameFolder.count == 2, ["games", "wbfs"].contains(gameFolder[0]),
               !staged.isEmpty, staged.allSatisfy({ Array($0.path.dropLast()) == gameFolder }) {
                let target = try checkedDestination(gameFolder + [".wii-wbfs-check"], in: root).deletingLastPathComponent()
                if !files.fileExists(atPath: target.path) {
                    try cancellation.check()
                    let source = gameFolder.reduce(staging) { $0.appendingPathComponent($1, isDirectory: true) }
                    let length = try staged.reduce(Int64(0)) { try $0 + size($1.url) }
                    try createParents(of: gameFolder)
                    try files.moveItem(at: source, to: target)
                    moved.append((source, target))
                    promotedFolder = gameFolder
                    bytes += length
                }
            }
            for file in pending {
                if let promotedFolder, Array(file.path.dropLast()) == promotedFolder { continue }
                try cancellation.check()
                let target = try checkedDestination(file.path, in: root)
                try createParents(of: file.path)
                bytes += try size(file.url)
                try preserve(target)
                try files.moveItem(at: file.url, to: target)
                moved.append((file.url, target))
            }
            for file in removable {
                try cancellation.check()
                try preserve(file)
            }
        } catch {
            var restorationFailed = false
            for file in moved.reversed() {
                do { try files.moveItem(at: file.target, to: file.source) }
                catch { restorationFailed = true }
            }
            for backup in backups.reversed() {
                do { try files.moveItem(at: backup.saved, to: backup.original) }
                catch { restorationFailed = true }
            }
            for folder in created.reversed() {
                if (try? files.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
                    try? files.removeItem(at: folder)
                }
            }
            if restorationFailed {
                retainStaging()
                throw BatchIssue("Не удалось полностью откатить перенос. Проверь сохранённые файлы в «\(staging.path)».\n\(BatchIssue.explain(error))")
            }
            throw error
        }
        return bytes
    }

    func imageCandidates(_ selection: URL) throws -> (URL, [URL], [String: [URL]]) {
        let source = selection.resolvingSymlinksInPath().standardizedFileURL
        var directory: ObjCBool = false
        guard files.fileExists(atPath: source.path, isDirectory: &directory),
              files.isReadableFile(atPath: source.path) else {
            throw BatchIssue("Папка или файл недоступны для чтения.")
        }
        let input: [URL]
        let root: URL
        if directory.boolValue {
            root = source
            input = try listFiles(in: root)
        } else {
            root = source.deletingLastPathComponent()
            let relatedWBFS = source.pathExtension.lowercased() == "wbfs" || partNumber(source) != nil
            if relatedWBFS {
                let base = source.deletingPathExtension().appendingPathExtension("wbfs")
                input = try imageParts(at: base).filter { part in
                    let values = try part.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    return values.isRegularFile == true && values.isSymbolicLink != true
                }
            } else {
                input = [source]
            }
        }
        let split = Dictionary(grouping: input.filter { partNumber($0) != nil }, by: groupKey)
        let bases = Set(input.filter { $0.pathExtension.lowercased() == "wbfs" }.map(groupKey))
        let imageExtensions = Set(["iso", "wbfs", "wfbs", "vbfs", "rvz", "gcz", "gcm", "ciso", "wdf", "wia"])
        let images = input.filter {
            imageExtensions.contains($0.pathExtension.lowercased()) ||
                (partNumber($0) != nil && !bases.contains(groupKey($0)))
        }
        guard !images.isEmpty else { throw BatchIssue("В выбранной папке нет образов игр Wii или GameCube.") }
        return (root, images, split)
    }

    func diagnose(source selection: URL, progress: (BatchProgress) -> Void) throws -> GameDoctorReport {
        let (root, images, split) = try imageCandidates(selection)
        var findings: [GameDoctorFinding] = []
        for (index, image) in images.enumerated() {
            try cancellation.check()
            let file = relativePath(of: image, in: root).joined(separator: "/")
            progress(BatchProgress(total: images.count, completed: index, activity: "Проверяю \(image.lastPathComponent)"))
            findings.append(try diagnoseImage(image, file: file, siblings: split[groupKey(image)] ?? []))
        }
        progress(BatchProgress(total: images.count, completed: images.count, activity: "Проверка завершена"))
        return GameDoctorReport(findings: findings)
    }

    private func diagnoseImage(_ image: URL, file: String, siblings: [URL]) throws -> GameDoctorFinding {
        var title = image.deletingPathExtension().lastPathComponent
        var notes: [String] = []
        let ext = image.pathExtension.lowercased()
        do {
            if ext == "rvz" {
                return try withDecodedImage(image) { decoded in
                    try diagnoseImage(decoded, file: file, siblings: [])
                }
            }
            if partNumber(image) != nil {
                throw BatchIssue("Отсутствует основной файл .wbfs. Все части должны лежать рядом.")
            }
            guard ext == "iso" || ext == "wbfs" || ext == "gcm" else {
                if ext == "wfbs" || ext == "vbfs" {
                    throw BatchIssue("Проверь расширение файла. Для образа Wii ожидается .wbfs.")
                }
                return GameDoctorFinding(title: title, file: file, outcome: .skipped,
                                         checks: "Формат \(ext.uppercased()) пропущен. Для проверки нужен ISO, WBFS, RVZ или GameCube GCM.",
                                         notes: [])
            }
            if image.lastPathComponent.lowercased().hasSuffix(".nkit.iso") {
                return GameDoctorFinding(title: title, file: file, outcome: .skipped,
                                         checks: "Образ NKit пропущен. Для этой проверки нужен восстановленный обычный ISO.",
                                         notes: [])
            }
            let checks: String
            if ext == "wbfs" {
                try checkWBFSParts(image, siblings: siblings)
                let id = try imageID(image)
                title = displayTitle(of: image, id: id, fallback: title)
                notes = doctorNotes(id: id)
                if try ([image] + siblings).contains(where: { try size($0) > fileLimit }) {
                    notes.append("Часть образа превышает 4 ГиБ. Перед копированием на FAT32 разбей её в режиме «Подготовить игры».")
                }
                try verifyWiiData(image)
                checks = "Wii · USB Loader GX. Контрольные суммы игрового раздела совпали."
            } else {
                let header = try GameHeader(file: image)
                title = displayTitle(of: image, id: header.id, fallback: header.title)
                notes = doctorNotes(id: header.id)
                if header.gameCube {
                    try verifyGameCube(image)
                    var cardCheck = ""
                    let folder = image.deletingLastPathComponent().deletingLastPathComponent()
                    if folder.lastPathComponent.lowercased() == "games" {
                        let volume = folder.deletingLastPathComponent()
                        let saves = volume.appendingPathComponent("saves")
                        if files.fileExists(atPath: saves.path) {
                            do {
                                let name = String(header.id.prefix(4)) + ".raw"
                                let raw = try checkedDestination(["saves", name], in: volume)
                                if files.fileExists(atPath: raw.path) {
                                    cardCheck = " " + (try GameCubeMemoryCard.inspect(raw))
                                } else {
                                    notes.append("Индивидуальная карта \(name) отсутствует. Для отдельной карты выбери Individual в USB Loader GX.")
                                }
                            } catch {
                                return GameDoctorFinding(title: title, file: file, outcome: .failed, checks: "Образ прочитан. " + BatchIssue.explain(error), notes: notes)
                            }
                        }
                    }
                    if ext == "gcm" {
                        notes.append("Nintendont читает GCM. Для переноса через это приложение используй расширение .iso.")
                    }
                    checks = "GameCube · Nintendont. Структура диска в порядке, файл прочитан целиком." + cardCheck
                } else {
                    guard ext == "iso" else { throw BatchIssue("Образы Wii должны иметь расширение .iso или .wbfs.") }
                    if try size(image) > fileLimit {
                        notes.append("ISO превышает 4 ГиБ. Для SD с FAT32 подготовь WBFS перед копированием.")
                    }
                    try verifyWiiData(image)
                    checks = "Wii · USB Loader GX. Контрольные суммы игрового раздела совпали."
                }
            }
            return GameDoctorFinding(title: title, file: file, outcome: notes.isEmpty ? .passed : .notes,
                                     checks: checks, notes: notes)
        } catch {
            try cancellation.check()
            return GameDoctorFinding(title: title, file: file, outcome: .failed,
                                     checks: BatchIssue.explain(error), notes: notes)
        }
    }

    private func doctorNotes(id: String) -> [String] {
        var notes: [String] = []
        let region = id.dropFirst(3).first
        if region == "E" || region == "J" || region == "K" {
            notes.append("Версия NTSC. На европейской Wii результат зависит от видеорежима загрузчика и поддержки телевизором.")
        }
        if id.hasPrefix("SOU") {
            notes.append("Для управления нужны Wii MotionPlus или Wii Remote Plus и Nunchuk.")
        } else if id.hasPrefix("RZT") || id.hasPrefix("SP2") {
            notes.append("Для Wii Sports Resort нужен Wii MotionPlus или Wii Remote Plus.")
        }
        return notes
    }

    private func wbfsExpectedSize(_ image: URL) throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: image)
        defer { try? handle.close() }
        let header = try imageRead(handle, offset: 0, count: 12)
        guard header.prefix(4).elementsEqual([0x57, 0x42, 0x46, 0x53]), (9...16).contains(header[8]) else {
            throw BatchIssue("Файл не содержит корректный заголовок WBFS.")
        }
        return int32(header, 4) << Int(header[8])
    }

    // A file selected in NSOpenPanel may be readable without directory enumeration.
    func checkDiscWBFS(_ image: URL) throws {
        let expected = try wbfsExpectedSize(image)
        var total = try size(image)
        var siblings: [URL] = []
        for index in 1...9 where total < expected {
            try cancellation.check()
            let stem = image.deletingPathExtension()
            let next = stem.appendingPathExtension("wbf" + String(index))
            let part = files.fileExists(atPath: next.path) ? next : stem.appendingPathExtension("WBF" + String(index))
            guard files.fileExists(atPath: part.path) else {
                throw BatchIssue("Для этой игры нужна часть «" + next.lastPathComponent + "». Помести её рядом с основным файлом.")
            }
            total += try size(part)
            siblings.append(part)
        }
        try checkWBFSParts(image, siblings: siblings)
    }

    func checkWBFSParts(_ image: URL, siblings: [URL]) throws {
        let allParts = [image] + siblings
        var numbers = Set<Int>()
        for part in siblings {
            if let number = partNumber(part), !numbers.insert(number).inserted {
                throw BatchIssue("Есть несколько файлов для одной части .wbf\(number).")
            }
        }
        if !siblings.isEmpty && numbers != Set(1...siblings.count) {
            throw BatchIssue("Нумерация частей WBFS прерывается. Добавь недостающие файлы .wbf1, .wbf2 и так далее.")
        }
        let expected = try wbfsExpectedSize(image)
        let lengths = try allParts.map(size)
        guard expected > 0, lengths.allSatisfy({ $0 > 0 }), lengths.reduce(0, +) >= expected else {
            throw BatchIssue("Образ WBFS неполный. Проверь загрузку и наличие всех частей в одной папке.")
        }
    }

    func verifyWiiData(_ image: URL) throws {
        let result: String
        do {
            result = try invoke(["VERIFY", "--psel", "DATA", "--limit", "3", image.path])
        } catch let error as BatchIssue {
            let codes = Set(error.message.split(whereSeparator: \.isNewline).compactMap {
                $0.split(whereSeparator: \.isWhitespace).first
            }).intersection(["!H0-ERR", "!H1-ERR", "!H2-ERR", "!H3-ERR", "!H4-ERR"])
            if !codes.isEmpty {
                throw BatchIssue("Контрольные суммы игрового раздела Wii не совпали (\(codes.sorted().joined(separator: ", "))).")
            }
            throw BatchIssue(error.message.replacingOccurrences(of: image.path, with: image.lastPathComponent))
        }
        guard result.split(whereSeparator: \.isNewline).contains(where: {
            $0.hasPrefix("+OK") && $0.split(whereSeparator: \.isWhitespace).contains("DATA")
        }) else {
            throw BatchIssue("Wiimms ISO Tools не подтвердил целостность игрового раздела DATA.")
        }
    }

    func verifyGameCube(_ image: URL) throws {
        let length = try size(image)
        let handle = try FileHandle(forReadingFrom: image)
        defer { try? handle.close() }
        let disc = try imageRead(handle, offset: 0, count: 0x440)
        let dolOffset = int32(disc, 0x420)
        let fstOffset = int32(disc, 0x424)
        let fstLength = int32(disc, 0x428)
        guard dolOffset >= 0x440, dolOffset + 0x100 <= length,
              fstOffset >= 0x440, (12...32 * 1024 * 1024).contains(fstLength),
              fstOffset + fstLength <= length else {
            throw BatchIssue("В образе обрезан или повреждён загрузочный файл либо таблица файлов.")
        }

        let dol = try imageRead(handle, offset: dolOffset, count: 0x100)
        var hasCode = false
        for section in 0..<18 {
            let offset = int32(dol, 4 * section)
            let count = int32(dol, 0x90 + 4 * section)
            guard count > 0 else { continue }
            guard offset >= 0x100, dolOffset + offset + count <= length else {
                throw BatchIssue("В образе отсутствует часть загрузочного файла GameCube.")
            }
            if section < 7 { hasCode = true }
        }
        guard hasCode else { throw BatchIssue("В загрузочном файле GameCube отсутствует исполняемый код.") }
        let fst = try imageRead(handle, offset: fstOffset, count: Int(fstLength))
        let count = Int(int32(fst, 8))
        guard fst[0] == 1, int32(fst, 4) == 0, count >= 1, count <= fst.count / 12 else {
            throw BatchIssue("У таблицы файлов GameCube повреждена корневая запись.")
        }

        var folders = [(index: 0, end: count)]
        let stringsStart = count * 12
        let lastTerminator = fst.lastIndex(of: 0) ?? 0
        for entry in 1..<count {
            if entry.isMultiple(of: 256) { try cancellation.check() }
            let base = entry * 12
            let kind = fst[base]
            let nameStart = stringsStart + Int(int32(fst, base) & 0x00FF_FFFF)
            let offset = int32(fst, base + 4)
            let end = int32(fst, base + 8)
            guard nameStart < lastTerminator else {
                throw BatchIssue("У записи \(entry) в таблице GameCube повреждено имя файла.")
            }
            while let folder = folders.last, entry >= folder.end { folders.removeLast() }
            guard let parent = folders.last else { throw BatchIssue("Повреждена структура папок GameCube.") }
            if kind == 1 {
                guard offset == parent.index, end > entry, end <= parent.end else {
                    throw BatchIssue("У папки \(entry) в таблице GameCube повреждены индексы.")
                }
                folders.append((index: entry, end: Int(end)))
            } else {
                guard kind == 0, end == 0 || offset + end <= length else {
                    throw BatchIssue("Файл \(entry) в таблице GameCube выходит за пределы образа.")
                }
            }
        }

        try handle.seek(toOffset: 0)
        var bytesRead: Int64 = 0
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            try cancellation.check()
            bytesRead += Int64(chunk.count)
        }
        guard bytesRead == length else { throw BatchIssue("Не удалось прочитать образ GameCube целиком.") }
    }

    private func imageRead(_ handle: FileHandle, offset: Int64, count: Int) throws -> [UInt8] {
        try handle.seek(toOffset: UInt64(offset))
        let bytes = [UInt8](try handle.read(upToCount: count) ?? Data())
        guard bytes.count == count else { throw BatchIssue("Образ обрывается раньше конца заголовка или таблицы.") }
        return bytes
    }

    private func int32(_ bytes: [UInt8], _ offset: Int) -> Int64 {
        (Int64(bytes[offset]) << 24) | (Int64(bytes[offset + 1]) << 16) |
            (Int64(bytes[offset + 2]) << 8) | Int64(bytes[offset + 3])
    }

    func storeCardImport(in library: URL, source: URL, images: [URL]?, createLibrary: Bool = true, progress: (BatchProgress) -> Void) throws -> [URL]? {
        let library = library.resolvingSymlinksInPath().standardizedFileURL
        let prefix = library.path + "/"
        if source.resolvingSymlinksInPath().standardizedFileURL == library && images == nil { return nil }
        let candidates = try images ?? listFiles(in: source).filter { ["rvz", "iso", "wbfs"].contains($0.pathExtension.lowercased()) }
        let incoming = candidates.filter { !$0.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(prefix) }
        guard !incoming.isEmpty else { return images }
        if createLibrary { try files.createDirectory(at: library, withIntermediateDirectories: true) }
        let before = try cardGames(in: library, readGameCubeDiscs: true)
        _ = try run(source: source, parent: library, verifyPrepared: true, inputImages: incoming, progress: progress)
        // Folder imports may also carry ready-made WAD files. Preserve that import path.
        guard let images else { return nil }
        let after = try cardGames(in: library, readGameCubeDiscs: true)
        return try images.map { image in
            if image.pathExtension.lowercased() == "rvz" || image.pathExtension.lowercased() == "iso" {
                let h = try GameHeader(file: image)
                if h.gameCube, before.cubeDiscs[h.id]?.contains(h.disc) != true, let folder = after.cube[h.id] {
                    return library.appendingPathComponent("games").appendingPathComponent(folder)
                        .appendingPathComponent(h.disc == 0 ? "game.iso" : "disc2.iso")
                }
                if !h.gameCube, before.wii[h.id] == nil, let folder = after.wii[h.id] {
                    return library.appendingPathComponent("wbfs").appendingPathComponent(folder).appendingPathComponent(h.id + ".wbfs")
                }
            }
            return image
        }
    }

    private func selectedImageFiles(_ images: [URL], destination: URL?) throws -> [URL] {
        var result = Set<URL>()
        for url in images {
            try cancellation.check()
            let file = url.standardizedFileURL
            guard ["iso", "rvz", "wbfs"].contains(file.pathExtension.lowercased()) else {
                throw BatchIssue("Выбери основной файл игры в формате RVZ, WBFS или ISO.")
            }
            if let destination { try validateTransferSource(file.resolvingSymlinksInPath(), destination: destination) }
            let parts = file.pathExtension.lowercased() == "wbfs"
                ? try imageParts(at: file).filter { partNumber($0) != nil } : []
            for item in [file] + parts {
                let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw BatchIssue("Выбери файл образа «" + item.lastPathComponent + "» напрямую.")
                }
                result.insert(item)
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    private func listFiles(in source: URL) throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var readError: Error?
        guard let walker = files.enumerator(at: source, includingPropertiesForKeys: keys,
                                            options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                            errorHandler: { _, error in readError = error; return false }) else {
            throw BatchIssue("Не удалось открыть исходную папку.")
        }
        var found: [URL] = []
        for case let url as URL in walker {
            try cancellation.check()
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                walker.skipDescendants()
            } else if values.isRegularFile == true {
                found.append(url)
            }
        }
        if let readError { throw readError }
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func relativePath(of file: URL, in root: URL) -> [String] {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let path = file.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return Array(path.dropFirst(base.count))
    }

    func groupKey(_ file: URL) -> String {
        let directory = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        return directory.path + "/" + file.deletingPathExtension().lastPathComponent.lowercased()
    }

    func partNumber(_ file: URL) -> Int? {
        let ext = file.pathExtension.lowercased()
        guard ext.hasPrefix("wbf"), let part = Int(ext.dropFirst(3)), part > 0 else { return nil }
        return part
    }

    private func size(_ file: URL) throws -> Int64 {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw BatchIssue("Не удалось узнать размер «\(file.lastPathComponent)».")
        }
        return Int64(size)
    }

    private func register(_ id: String, as name: String, in names: inout [String: String]) throws {
        if let first = names[id] {
            throw BatchIssue("«\(first)» и «\(name)» имеют один код игры \(id). Оставь в исходной папке издание, которое хочешь перенести.")
        }
        names[id] = name
    }

    private func gameName(_ file: URL, id: String, fallback: String) -> String {
        var name = file.deletingPathExtension().lastPathComponent
        if name.caseInsensitiveCompare(id) == .orderedSame || ["game", "disc2"].contains(name.lowercased()) {
            let parent = file.deletingLastPathComponent().lastPathComponent
            name = ["wbfs", "games"].contains(parent.lowercased()) ? fallback : parent
        }
        let idSuffix = " [\(id)]"
        if name.uppercased().hasSuffix(idSuffix.uppercased()) {
            name.removeLast(idSuffix.count)
        }
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        let clean = name.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let bounded = Self.limitedFilename(clean, maxBytes: 145)
        let displayName = bounded.isEmpty ? id : bounded
        return displayName + idSuffix
    }

    private static let familiarTitles: [String: String] = [
        "GNJEAF": "I-Ninja",
        "RLGP64": "LEGO Star Wars: The Complete Saga",
        "SC4P64": "LEGO Star Wars III: The Clone Wars",
        "RNSE69": "Need for Speed: Carbon",
        "GOWE69": "Need for Speed: Most Wanted",
        "GUGE69": "Need for Speed: Underground 2",
        "GNDE69": "Need for Speed: Underground",
        "SMNP01": "New Super Mario Bros. Wii",
        "RMGP01": "Super Mario Galaxy",
        "SB4P01": "Super Mario Galaxy 2",
        "GMSP01": "Super Mario Sunshine",
        "RZDE01": "The Legend of Zelda: Twilight Princess",
        "SOUP01": "The Legend of Zelda: Skyward Sword",
        "GZLP01": "The Legend of Zelda: The Wind Waker",
        "SF8P01": "Donkey Kong Country Returns",
        "SP2P01": "Wii Sports + Wii Sports Resort"
    ]

    private func displayTitle(of image: URL, id: String, fallback: String) -> String {
        if let title = Self.familiarTitles[id] { return title }
        let info = image.pathExtension.lowercased() == "rvz" ? nil : try? invoke(["LIST", "--sections", "--no-header", image.path])
        let embeddedName = info?.split(whereSeparator: \.isNewline).first { $0.hasPrefix("name=") }
            .map { String($0.dropFirst(5)) }
        var title = embeddedName ?? fallback
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { title = fallback }
        let suffix = " [\(id)]"
        if title.uppercased().hasSuffix(suffix) { title.removeLast(suffix.count) }
        title = title.replacingOccurrences(of: #"(?i)\s*(\(TM\)|™)|\s+for\s+(PAL|NTSC)\s*$"#,
                                           with: "", options: .regularExpression)
        if title == title.uppercased() && title != title.lowercased() {
            title = title.capitalized
        }
        while title.utf16.count > 41 { title.removeLast() }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func syncGameID(_ work: Work, cubeIDByFolder: [String: String]) -> String? {
        if let id = work.gameID { return id }
        if work.folder.first == "games" { return cubeIDByFolder[work.folder[1]] }
        if WiiTileStorage.allCases.contains(where: { $0.path == work.folder }) {
            return tileGameID(URL(fileURLWithPath: work.label).deletingPathExtension().lastPathComponent)
        }
        return nil
    }

    private func allocatedSize(_ length: Int64) -> Int64 {
        let block: Int64 = 128 * 1024
        return ((length + block - 1) / block) * block
    }

    private func estimatedWBFSSize(_ image: URL) throws -> Int64 {
        try withDecodedImage(image) { decoded in
            let output = try invoke(["ISOSIZE", "-ll", "--no-header", "--unit", "BYTES", decoded.path])
            for line in output.split(whereSeparator: \.isNewline) {
                let columns = line.split(whereSeparator: \.isWhitespace)
                if columns.count >= 5, let bytes = Int64(columns[2]), bytes > 0 {
                    return allocatedSize(bytes)
                }
            }
            // When WIT cannot estimate, reserve the decoded size plus room for the WBFS header.
            return allocatedSize(try size(decoded) + 4 * 1024 * 1024)
        }
    }

    private func withDecodedImage<Result>(_ image: URL, _ use: (URL) throws -> Result) throws -> Result {
        guard image.pathExtension.lowercased() == "rvz" else { return try use(image) }
        let header = try GameHeader(file: image)
        let temporary = files.temporaryDirectory.appendingPathComponent("wii-wbfs-rvz-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: temporary) }
        let decoded = temporary.appendingPathComponent("\(image.deletingPathExtension().lastPathComponent).iso")
        try decodeRVZ(image, to: decoded, header: header)
        return try use(decoded)
    }

    private func matchingDecodedImage(_ image: URL, at target: URL, length: Int64) throws -> Bool {
        guard files.fileExists(atPath: target.path), try size(target) == length else { return false }
        return try withDecodedImage(image) { try equalFiles($0, target) }
    }

    func decodeRVZ(_ image: URL, to output: URL, header: GameHeader) throws {
        guard let length = header.rvzISOSize, let rvzTool, files.isExecutableFile(atPath: rvzTool.path) else {
            throw BatchIssue("В приложении отсутствует конвертер RVZ. Установи полную сборку Wii WBFS.")
        }
        var arguments = ["convert"]
        if !header.gameCube { arguments.append("--encrypt") }
        arguments += [image.path, output.path]
        _ = try invoke(arguments, executable: rvzTool)
        let decoded = try GameHeader(file: output)
        guard decoded.id == header.id, decoded.gameCube == header.gameCube, decoded.disc == header.disc,
              try size(output) == length else {
            throw BatchIssue("Распакованный образ не совпадает с заголовком RVZ.")
        }
    }

    private func checkCardCapacity(
        _ tiles: [WiiTile], costs: [String: Int64], additional: Int64, root: URL, limit: Int64?,
        selected: Set<String>?, generatedTiles: [WiiTile], differentImages: Set<String> = [], memoryCards: inout [GameCubeMemoryCard]
    ) throws {
        let reported = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity.map(Int64.init)
        guard let available = limit ?? reported else {
            throw BatchIssue("Не удалось проверить свободное место на выбранном накопителе.")
        }
        let generated = Set(generatedTiles.map(\.id))
        var unique: [String: CardGameChoice] = [:]
        for tile in tiles {
            let written = costs[tile.id, default: 0]
            let pendingTile: Int64 = generated.contains(tile.id) ? 18 * 1024 * 1024 : 0
            let bytes = written + pendingTile
            unique[tile.id] = CardGameChoice(id: tile.id, title: tile.title,
                                            platform: tile.gameCube ? "GameCube" : "Wii", bytes: bytes > 0 ? bytes + 256 * 1024 : 0,
                                            differentImage: differentImages.contains(tile.id))
        }
        let games = unique.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let eligible = Set(unique.keys).subtracting(differentImages)
        let active = selected.map { $0.intersection(eligible) } ?? eligible
        let prompt = CardSpacePrompt(games: games, available: available, additional: additional, selected: active)
        if (selected == nil && !games.isEmpty) || prompt.required(for: active) > available { throw prompt }
        let originalCosts = memoryCards.map(\.requiredSpace)
        try offerGameCubeSaves(&memoryCards, selected: active, root: root)
        var withSaves = costs
        for (card, original) in zip(memoryCards, originalCosts) where card.incoming != nil {
            withSaves[card.id, default: 0] += card.requiredSpace - original
        }
        let updated = games.map { game in
            CardGameChoice(id: game.id, title: game.title, platform: game.platform,
                           bytes: game.bytes + (withSaves[game.id, default: 0] - costs[game.id, default: 0]),
                           differentImage: game.differentImage)
        }
        let final = CardSpacePrompt(games: updated, available: available, additional: additional, selected: active)
        if final.required(for: active) > available { throw final }

    }

    private func extractBanner(from disc: URL, in staging: URL) throws -> Data {
        let scratch = staging.appendingPathComponent(".banner-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }
        _ = try invoke(["EXTRACT", "--esc=", "--psel", "DATA", "--flat", "--files", "+/files/opening.bnr", disc.path, scratch.path])
        let file = scratch.appendingPathComponent("opening.bnr")
        guard try size(file) <= 16 * 1024 * 1024 else {
            throw BatchIssue("Баннер игры слишком большой.")
        }
        return try Data(contentsOf: file)
    }

    func imageID(_ input: URL) throws -> String {
        let response = try invoke(["ID6", input.path])
        let ids = response.split(whereSeparator: \.isWhitespace).map(String.init).filter(Self.isGameID)
        guard ids.count == 1, let id = ids.first else {
            throw BatchIssue("Не удалось определить единственный код игры в «\(input.lastPathComponent)».")
        }
        return id
    }

    func invoke(_ arguments: [String], executable: URL? = nil) throws -> String {
        let command = Process()
        command.executableURL = executable ?? tool
        command.arguments = arguments
        command.environment = [
            "HOME": FileManager.default.temporaryDirectory.path,
            "PATH": "/usr/bin:/bin",
            "TERM": "dumb",
            "LC_ALL": "C"
        ]
        let pipe = Pipe()
        command.standardOutput = pipe
        command.standardError = pipe
        try cancellation.start(command)
        defer { cancellation.finished() }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        try cancellation.check()
        let message = String(decoding: output, as: UTF8.self)
        guard command.terminationStatus == 0 else {
            if message.localizedCaseInsensitiveContains("no space left") {
                throw BatchIssue("На диске назначения закончилось место. Выбери другой диск или освободи место.")
            }
            let detail = message.split(whereSeparator: \.isNewline).suffix(5).joined(separator: "\n")
            throw BatchIssue(detail.isEmpty ? "\(executable?.lastPathComponent ?? "Wiimms ISO Tools") завершился с кодом \(command.terminationStatus)." : detail)
        }
        return message
    }
}
