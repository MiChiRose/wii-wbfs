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
}

struct BatchResult: Sendable {
    let folder: URL
    let converted: Int
    let copiedWii: Int
    let gameCube: Int
    let other: Int
    let bytes: Int64
    let tiles: WiiTileReport?
}

struct GameHeader {
    let id: String
    let title: String
    let gameCube: Bool
    let disc: UInt8

    init(file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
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
    let splitSize: String
    let fileLimit: Int64
    let cancellation: BatchCancellation

    init(tool: URL, splitSize: String = "4000M", fileLimit: Int64 = 4_294_967_295,
         cancellation: BatchCancellation = BatchCancellation()) {
        self.tool = tool
        self.splitSize = splitSize
        self.fileLimit = fileLimit
        self.cancellation = cancellation
    }

    private let files = FileManager.default

    private enum Job {
        case convert(URL, id: String)
        case copyGame([URL], names: [String])
        case copyOther(URL)
    }

    private struct Work {
        let label: String
        let folder: [String]
        let job: Job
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

    static func outputPlan(for source: URL, in parent: URL) -> URL {
        let name = limitedFilename(source.lastPathComponent, maxBytes: 230) + " WBFS"
        var candidate = parent.appendingPathComponent(name, isDirectory: true)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(name) \(index)", isDirectory: true)
            index += 1
        }
        return candidate
    }

    private static func limitedFilename(_ name: String, maxBytes: Int) -> String {
        var used = 0
        return String(name.prefix(while: {
            used += String($0).utf8.count
            return used <= maxBytes
        }))
    }

    static func validateFolders(source: URL, parent: URL) throws {
        let source = source.resolvingSymlinksInPath().standardizedFileURL
        let parent = parent.resolvingSymlinksInPath().standardizedFileURL
        guard parent.path != source.path, !parent.path.hasPrefix(source.path + "/"), source.path != "/" else {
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
        source: URL, parent: URL, tileBuilder: WiiTileBuilder? = nil, progress: (BatchProgress) -> Void
    ) throws -> BatchResult {
        let source = source.resolvingSymlinksInPath().standardizedFileURL
        let parent = parent.resolvingSymlinksInPath().standardizedFileURL
        try cancellation.check()
        try Self.validateFolders(source: source, parent: parent)

        let input = try listFiles(in: source)
        let splitParts = Dictionary(grouping: input.filter { partNumber($0) != nil }, by: groupKey)
        let bases = Set(input.filter { $0.pathExtension.lowercased() == "wbfs" }.map(groupKey))
        if let orphan = splitParts.first(where: { !bases.contains($0.key) })?.value.first {
            throw BatchIssue("Для части «\(orphan.lastPathComponent)» нужен основной файл .wbfs в той же папке.")
        }
        var work: [Work] = []
        var usedWii: [String: String] = [:]
        var gameCubeNames: [String: String] = [:]
        var usedGameCube = Set<String>()
        var tiles: [WiiTile] = []
        var converted = 0
        var copiedWii = 0
        var gameCube = 0
        var other = 0

        for inputFile in input {
            try cancellation.check()
            let name = inputFile.lastPathComponent
            switch inputFile.pathExtension.lowercased() {
            case "iso":
                let header = try GameHeader(file: inputFile)
                let title = gameName(inputFile, id: header.id, fallback: header.title)
                if header.gameCube {
                    guard header.disc == 0 || header.disc == 1 else {
                        throw BatchIssue("Не поддерживается номер диска \(header.disc + 1) в «\(name)».")
                    }
                    guard usedGameCube.insert("\(header.id):\(header.disc)").inserted else {
                        throw BatchIssue("В папке есть два одинаковых диска GameCube с ID \(header.id).")
                    }
                    let folderName = gameCubeNames[header.id] ?? title
                    gameCubeNames[header.id] = folderName
                    let discName = header.disc == 0 ? "game.iso" : "disc2.iso"
                    work.append(Work(label: name, folder: ["games", folderName],
                                     job: .copyGame([inputFile], names: [discName])))
                    if header.disc == 0 {
                        tiles.append(WiiTile(id: header.id, title: displayTitle(folderName, id: header.id),
                                             folderName: folderName, gameCube: true))
                    }
                    gameCube += 1
                } else {
                    try register(header.id, as: name, in: &usedWii)
                    work.append(Work(label: name, folder: ["wbfs", title], job: .convert(inputFile, id: header.id)))
                    tiles.append(WiiTile(id: header.id, title: displayTitle(title, id: header.id),
                                         folderName: title, gameCube: false))
                    converted += 1
                }
            case "wbfs":
                let parts = (splitParts[groupKey(inputFile)] ?? []).sorted {
                    partNumber($0)! < partNumber($1)!
                }
                for (index, part) in parts.enumerated() where partNumber(part) != index + 1 {
                    throw BatchIssue("В наборе «\(name)» отсутствует часть .wbf\(index + 1). Все части должны быть вместе.")
                }
                let id = try imageID(inputFile)
                try register(id, as: name, in: &usedWii)
                let title = gameName(inputFile, id: id, fallback: id)
                tiles.append(WiiTile(id: id, title: displayTitle(title, id: id),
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
                let relativeParent = Array(inputFile.deletingLastPathComponent().pathComponents.dropFirst(source.pathComponents.count))
                if tileBuilder != nil && relativeParent.prefix(2).map({ $0.lowercased() }) == ["wad", "wii game tiles"] {
                    continue
                }
                work.append(Work(label: name, folder: relativeParent, job: .copyOther(inputFile)))
                other += 1
            }
        }

        if let missingFirst = gameCubeNames.keys.sorted().first(where: {
            !usedGameCube.contains("\($0):0")
        }) {
            throw BatchIssue("Для второго диска GameCube с ID \(missingFirst) добавь первый диск в исходную папку.")
        }
        guard converted + copiedWii + gameCube > 0 else {
            throw BatchIssue("В выбранной папке нет игр .iso или .wbfs.")
        }

        let staging = parent.appendingPathComponent(".wii-wbfs-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        var bytes: Int64 = 0
        let total = work.count + (tileBuilder == nil ? 0 : tiles.count)

        for (index, item) in work.enumerated() {
            try cancellation.check()
            progress(BatchProgress(total: total, completed: index, activity: item.label))
            let folder = item.folder.reduce(staging) { $0.appendingPathComponent($1, isDirectory: true) }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                switch item.job {
                case let .convert(inputFile, id):
                    let output = folder.appendingPathComponent("\(id).wbfs")
                    guard !files.fileExists(atPath: output.path) else {
                        throw BatchIssue("Файл назначения уже существует.")
                    }
                    _ = try invoke(["COPY", "--wbfs", "--esc=", "--split-size", splitSize, inputFile.path, output.path])
                    guard try imageID(output) == id else {
                        throw BatchIssue("Код игры в копии не совпадает с исходным.")
                    }
                    let parts = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
                        $0 == output || (groupKey($0) == groupKey(output) && partNumber($0) != nil)
                    }
                    guard !parts.isEmpty else { throw BatchIssue("Конвертер не создал образ.") }
                    for part in parts {
                        let length = try size(part)
                        guard length > 0 && length <= fileLimit else {
                            throw BatchIssue("Размер выходной части не подходит для FAT32.")
                        }
                        bytes += length
                    }
                case let .copyGame(payload, names):
                    for (source, name) in zip(payload, names) {
                        try cancellation.check()
                        let length = try size(source)
                        guard length <= fileLimit else {
                            throw BatchIssue("Образ GameCube превышает лимит размера файла FAT32.")
                        }
                        try files.copyItem(at: source, to: folder.appendingPathComponent(name))
                        bytes += length
                    }
                case let .copyOther(file):
                    try files.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
                    bytes += try size(file)
                }
            } catch {
                try cancellation.check()
                throw BatchIssue("«\(item.label)»\n\(BatchIssue.explain(error))")
            }
        }

        var tileReport: WiiTileReport?
        if let tileBuilder {
            let tileFolder = staging.appendingPathComponent("wad", isDirectory: true)
                .appendingPathComponent("Wii Game Tiles", isDirectory: true)
            try files.createDirectory(at: tileFolder, withIntermediateDirectories: true)
            var succeeded = 0
            var standard = 0
            var problems: [String] = []
            for (index, tile) in tiles.enumerated() {
                try cancellation.check()
                progress(BatchProgress(total: total, completed: work.count + index, activity: "Плитка для \(tile.title)"))
                do {
                    let banner = tile.gameCube ? nil : try? extractBanner(for: tile, in: staging)
                    try cancellation.check()
                    let result = try tileBuilder.make(tile, gameBanner: banner)
                    try cancellation.check()
                    let wadFile = tileFolder.appendingPathComponent(tile.folderName + ".wad")
                    guard !files.fileExists(atPath: wadFile.path) else {
                        throw BatchIssue("WAD с таким именем уже есть среди исходных файлов.")
                    }
                    try result.wad.write(to: wadFile, options: [.atomic])
                    bytes += Int64(result.wad.count)
                    succeeded += 1
                    if result.standardBanner { standard += 1 }
                } catch {
                    try cancellation.check()
                    problems.append("\(tile.title) [\(tile.id)]\n\(BatchIssue.explain(error))")
                }
            }
            if !problems.isEmpty {
                try problems.joined(separator: "\n\n")
                    .write(to: tileFolder.appendingPathComponent("Ошибки плиток.txt"), atomically: true, encoding: .utf8)
            }
            tileReport = WiiTileReport(installedFiles: succeeded, standardBanners: standard, errors: problems)
        }

        progress(BatchProgress(total: total, completed: total, activity: "Сохраняю готовую папку"))
        try cancellation.check()
        let target = Self.outputPlan(for: source, in: parent)
        try files.moveItem(at: staging, to: target)
        tileBuilder?.saveChannelIDs()
        return BatchResult(folder: target, converted: converted, copiedWii: copiedWii,
                           gameCube: gameCube, other: other, bytes: bytes, tiles: tileReport)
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

    private func groupKey(_ file: URL) -> String {
        file.deletingLastPathComponent().path + "/" + file.deletingPathExtension().lastPathComponent.lowercased()
    }

    private func partNumber(_ file: URL) -> Int? {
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

    private func displayTitle(_ name: String, id: String) -> String {
        var title = String(name.dropLast((" [" + id + "]").count))
        while title.utf16.count > 41 { title.removeLast() }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func extractBanner(for tile: WiiTile, in staging: URL) throws -> Data {
        let disc = staging.appendingPathComponent("wbfs", isDirectory: true)
            .appendingPathComponent(tile.folderName, isDirectory: true)
            .appendingPathComponent(tile.id + ".wbfs")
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

    private func imageID(_ input: URL) throws -> String {
        let response = try invoke(["ID6", input.path])
        let ids = response.split(whereSeparator: \.isWhitespace).map(String.init).filter(Self.isGameID)
        guard ids.count == 1, let id = ids.first else {
            throw BatchIssue("Не удалось определить единственный код игры в «\(input.lastPathComponent)».")
        }
        return id
    }

    private func invoke(_ arguments: [String]) throws -> String {
        let command = Process()
        command.executableURL = tool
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
            throw BatchIssue(detail.isEmpty ? "Wiimms ISO Tools завершился с кодом \(command.terminationStatus)." : detail)
        }
        return message
    }
}
