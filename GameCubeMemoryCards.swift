import CryptoKit
import Darwin
import Foundation

/// Nintendont individual slot-A card. The first five 8 KiB blocks hold the
/// header, redundant directories and block allocation tables.
struct GameCubeMemoryCard {
    let id: String
    let target: URL
    let disc: URL
    let byteCount: Int
    var existingSize: Int = 0
    var incoming: GameCubeSaveCopy?
    var sourceWarnings: [String] = []
    var requiredSpace: Int64 {
        if let incoming { return Int64(incoming.source.bytes + existingSize) }
        return existingSize == 0 ? Int64(byteCount) : 0
    }

    /// Inspect both redundant directory and allocation-table copies without editing saves.
    static func inspect(_ url: URL) throws -> String {
        let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let sizes = (0...5).map { 1 << (19 + $0) }
        guard sizes.contains(length) else {
            throw BatchIssue("Необычный размер файла " + url.lastPathComponent + ": " + String(length) + " байт. Сохрани его копию перед восстановлением.")
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let data = try input.read(upToCount: 0xa000) ?? Data()
        guard data.count == 0xa000 else { throw BatchIssue("Не удалось прочитать заголовки карты памяти.") }
        func word(_ offset: Int) -> Int { Int(data[offset]) << 8 | Int(data[offset+1]) }
        func valid(_ range: Range<Int>, at offset: Int) -> Bool {
            var sum = 0, inverse = 0
            for i in stride(from: range.lowerBound, to: range.upperBound, by: 2) {
                let value = word(i)
                sum += value
                inverse += value ^ 0xffff
            }
            func stored(_ value: Int) -> Int { value & 0xffff == 0xffff ? 0 : value & 0xffff }
            return word(offset) == stored(sum) && word(offset+2) == stored(inverse)
        }
        guard word(0x22) == length >> 17, valid(0..<0x1fc, at: 0x1fc) else {
            throw BatchIssue("Повреждён заголовок " + url.lastPathComponent + ". Сохрани копию файла перед восстановлением.")
        }
        let directories = [0x2000, 0x4000].filter { valid($0..<($0+0x1ffc), at: $0+0x1ffc) }
        let tables = [0x6000, 0x8000].filter { valid(($0+4)..<($0+0x2000), at: $0) }
        guard directories.count == 2 && tables.count == 2 else {
            throw BatchIssue("Проверка " + url.lastPathComponent + ": исправных копий каталога "
                             + String(directories.count) + "/2, таблицы блоков " + String(tables.count) + "/2. Сохрани копию файла.")
        }
        return "Карта " + url.lastPathComponent + " · " + String(length / 8192 - 5)
                + " блоков. Заголовок и обе копии служебных таблиц прошли проверку."
    }

    private func image() throws -> Data {
        let input = try FileHandle(forReadingFrom: disc)
        defer { try? input.close() }
        try input.seek(toOffset: 0x458)
        guard let region = try input.read(upToCount: 4), region.count == 4 else {
            throw BatchIssue("Не удалось прочитать регион диска " + id + ".")
        }
        let japanese = region == Data([0, 0, 0, 0]) || region == Data([0, 0, 0, 4])
        var data = Data(count: byteCount)
        data.replaceSubrange(0..<0x6000, with: repeatElement(UInt8.max, count: 0x6000))
        data.resetBytes(in: 0..<0x26)
        func word(_ offset: Int, _ value: Int) {
            data[offset] = UInt8(truncatingIfNeeded: value >> 8)
            data[offset + 1] = UInt8(truncatingIfNeeded: value)
        }
        func checksum(_ range: Range<Int>, at offset: Int) {
            var sum = 0, inverse = 0
            for i in stride(from: range.lowerBound, to: range.upperBound, by: 2) {
                let value = Int(data[i]) << 8 | Int(data[i + 1])
                sum += value
                inverse += value ^ 0xffff
            }
            for (i, value) in [sum, inverse].enumerated() {
                let low = value & 0xffff
                word(offset + 2 * i, low == 0xffff ? 0 : low)
            }
        }
        word(0x14, 0x17ca)
        word(0x16, 0x2a85)
        word(0x1e, japanese ? 2 : 0)
        word(0x22, byteCount >> 17)
        word(0x24, japanese ? 1 : 0)
        checksum(0..<0x1fc, at: 0x1fc)
        for copy in 0...1 {
            let directory = (1 + copy) * 0x2000
            word(directory + 0x1ffa, copy)
            checksum(directory..<(directory + 0x1ffc), at: directory + 0x1ffc)
            let table = (3 + copy) * 0x2000
            word(table + 4, copy)
            word(table + 6, byteCount / 0x2000 - 5)
            word(table + 8, 4)
            checksum((table + 4)..<(table + 0x2000), at: table)
        }
        return data
    }

    func install(in staging: URL) throws -> Int64 {
        let manager = FileManager.default
        let content = try image()
        let temporary = staging.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: temporary) }
        try content.write(to: temporary, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: temporary)
        try writer.synchronize()
        try writer.close()
        guard try Data(contentsOf: temporary) == content else {
            throw BatchIssue("Ошибка проверки карты памяти для \(id).")
        }
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Reserve the name and lock the empty placeholder until the complete
        // image has been atomically published. An interrupted retry is safe.
        let fd = open(target.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw BatchIssue("Не удалось проверить файл \(target.lastPathComponent).")
        }
        guard info.st_size == 0 else { return 0 }
        guard rename(temporary.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return Int64(byteCount)
    }
}

extension Batch {
    func planMemoryCards(folders: [String: String], discNames: [String: String] = [:], root: URL) throws -> [GameCubeMemoryCard] {
        guard !folders.isEmpty else { return [] }

        func config(_ name: String) throws -> String {
            for prefix in [["apps", "usbloader_gx"], ["config"]] {
                let url = try checkedDestination(prefix + [name], in: root)
                if files.fileExists(atPath: url.path) {
                    return String(decoding: try Data(contentsOf: url), as: UTF8.self)
                }
            }
            return ""
        }
        func fields(_ values: [Substring], separator: Character) -> [String: Int] {
            var result: [String: Int] = [:]
            for field in values {
                let pair = field.split(separator: separator, maxSplits: 1)
                if pair.count == 2, let n = Int(pair[1].trimmingCharacters(in: .whitespacesAndNewlines)) {
                    result[pair[0].trimmingCharacters(in: .whitespacesAndNewlines)] = n
                }
            }
            return result
        }
        let global = fields(try config("GXGlobal.cfg").split(whereSeparator: \.isNewline), separator: "=")
        var games: [String: [String: Int]] = [:]
        for line in try config("GXGameSettings.cfg").split(whereSeparator: \.isNewline) where line.hasPrefix("game:") {
            let parts = line.dropFirst(5).split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                games[parts[0].trimmingCharacters(in: .whitespaces)] = fields(parts[1].split(separator: ";"), separator: ":")
            }
        }
        var result: [GameCubeMemoryCard] = []
        for (folder, id) in folders.sorted(by: { $0.key < $1.key }) {
            func setting(_ name: String, default fallback: Int) -> Int {
                if let local = games[id]?[name], local >= 0 { return local }
                return global[name] ?? fallback
            }
            guard setting("NINMCEmulation", default: 1) == 1 else { continue }
            let code = setting("NINMCSize", default: 2)
            guard (0...5).contains(code) else { throw BatchIssue("Неизвестный размер карты памяти для \(id).") }
            let target = try checkedDestination(["saves", String(id.prefix(4)) + ".raw"], in: root)
            let existing = files.fileExists(atPath: target.path) ? try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 : 0
            let disc = try checkedDestination(["games", folder, discNames[folder] ?? "game.iso"], in: root)
            result.append(GameCubeMemoryCard(id: id, target: target, disc: disc, byteCount: 1 << (19 + code), existingSize: existing))
        }
        return result
    }
}

struct SaveSource: Sendable {
    let root: URL
    let file: URL
    let bytes: Int
    let hash: Data
}

struct SaveOffer: Sendable {
    let title: String
    let destination: URL
    let conflict: Bool
    let candidates: [SaveSource]
}

struct GameCubeSaveTransfer: Sendable {
    let roots: [URL]
    let choose: @Sendable (SaveOffer) throws -> SaveSource?
}

struct GameCubeSaveCopy {
    let source: SaveSource
    let previousHash: Data?
    let destinationVolume: UInt64

    private static let limit = 16 * 1024 * 1024

    static func read(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_size <= limit else {
            throw BatchIssue("Неподходящий файл виртуальной карты: " + url.lastPathComponent)
        }
        let data = try reader.read(upToCount: limit + 1) ?? Data()
        guard data.count == s.st_size else { throw BatchIssue("Размер сохранения изменился. Повтори перенос.") }
        return data
    }

    static func hash(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    static func hasProgress(_ data: Data) -> Bool {
        guard data.count >= 0x6000 else { return false }
        func counter(_ offset: Int) -> UInt16 {
            (UInt16(data[offset + 0x1ffa]) << 8) | UInt16(data[offset + 0x1ffb])
        }
        let base = Int16(bitPattern: counter(0x4000) &- counter(0x2000)) > 0 ? 0x4000 : 0x2000
        return (0..<127).contains { data[base + $0 * 64] != 0xff }
    }

    static func volume(_ root: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        guard let device = attributes[.systemNumber] as? NSNumber else {
            throw BatchIssue("Накопитель недоступен.")
        }
        return device.uint64Value
    }

    func install(target: URL, staging: URL) throws -> (Int64, String?) {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        guard try Self.volume(folder.deletingLastPathComponent()) == destinationVolume,
              (try? fm.destinationOfSymbolicLink(atPath: folder.path)) == nil,
              (try? fm.destinationOfSymbolicLink(atPath: source.file.deletingLastPathComponent().path)) == nil else {
            throw BatchIssue("Накопитель изменился. Выбери его заново.")
        }
        let payload = try Self.read(source.file)
        guard Self.hash(payload) == source.hash else { throw BatchIssue("Исходное сохранение изменилось. Повтори перенос.") }
        let temporary = staging.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temporary) }
        try payload.write(to: temporary, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: temporary)
        try writer.synchronize()
        try writer.close()
        guard try Self.read(temporary) == payload else { throw BatchIssue("Ошибка проверки копии сохранения.") }
        _ = try GameCubeMemoryCard.inspect(temporary)
        if !fm.fileExists(atPath: folder.path) { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        // FAT32 has no exclusive rename. Reserve a new filename, or lock the
        // existing file, then publish the verified payload with a regular rename.
        let creating = previousHash == nil
        let flags = O_RDWR | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | (creating ? O_CREAT | O_EXCL : 0)
        let fd = open(target.path, flags, 0o600)
        guard fd >= 0 else { throw BatchIssue("Сохранение на накопителе изменилось или занято. Повтори перенос.") }
        func ownsTarget() -> Bool {
            var locked = stat(), current = stat()
            return fstat(fd, &locked) == 0 && lstat(target.path, &current) == 0 &&
                (current.st_mode & S_IFMT) == S_IFREG && locked.st_dev == current.st_dev && locked.st_ino == current.st_ino
        }
        var published = false
        defer {
            if creating && !published && ownsTarget() {
                var entry = stat()
                if fstat(fd, &entry) == 0 && entry.st_size == 0 { _ = unlink(target.path) }
            }
            close(fd)
        }
        let old = try Self.read(target)
        guard creating ? old.isEmpty : Self.hash(old) == previousHash else {
            throw BatchIssue("Сохранение на накопителе изменилось. Повтори перенос.")
        }
        var backup: String?
        if !old.isEmpty {
            let file = folder.appendingPathComponent(target.lastPathComponent + "." + UUID().uuidString + ".bak")
            try old.write(to: file, options: .withoutOverwriting)
            let output = try FileHandle(forWritingTo: file)
            try output.synchronize()
            try output.close()
            guard try Self.read(file) == old else { throw BatchIssue("Ошибка проверки резервной копии сохранения.") }
            backup = "saves/" + file.lastPathComponent
        }
        guard ownsTarget(), try Self.read(target) == old,
              rename(temporary.path, target.path) == 0 else {
            throw BatchIssue("Не удалось заменить сохранение. Прежняя копия сохранена на накопителе.")
        }
        published = true
        return (Int64(payload.count + old.count), backup)
    }
}

extension Batch {
    func offerGameCubeSaves(_ cards: inout [GameCubeMemoryCard], selected: Set<String>?, root: URL) throws {
        guard let saveTransfer else { return }
        let roots = Set(saveTransfer.roots.map { $0.resolvingSymlinksInPath().standardizedFileURL })
            .filter { $0.path != root.path }.sorted { $0.path < $1.path }
        guard !roots.isEmpty else { return }
        for i in cards.indices where selected?.contains(cards[i].id) ?? true {
            try cancellation.check()
            let file = cards[i].target, parts = ["saves", file.lastPathComponent]
            var candidates: [SaveSource] = []
            for other in roots {
                do {
                    let url = try checkedDestination(parts, in: other)
                    guard files.fileExists(atPath: url.path) else { continue }
                    let data = try GameCubeSaveCopy.read(url)
                    if data.isEmpty { continue }
                    _ = try GameCubeMemoryCard.inspect(url)
                    guard GameCubeSaveCopy.hasProgress(data) else { continue }
                    candidates.append(SaveSource(root: other, file: url, bytes: data.count, hash: GameCubeSaveCopy.hash(data)))
                } catch { cards[i].sourceWarnings.append(other.lastPathComponent + " · " + file.lastPathComponent + ": " + BatchIssue.explain(error)) }
            }
            guard !candidates.isEmpty else { continue }
            let previous: Data?
            do { previous = try files.fileExists(atPath: file.path) ? GameCubeSaveCopy.read(file) : nil }
            catch {
                cards[i].sourceWarnings.append("Сохранение на приёмнике оставлено на месте. " + BatchIssue.explain(error))
                continue
            }
            let previousHash = previous.map(GameCubeSaveCopy.hash)
            candidates.removeAll { $0.hash == previousHash }
            guard !candidates.isEmpty else { continue }
            let title = cards[i].disc.deletingLastPathComponent().lastPathComponent
            // A formatted card can exist before the game has made its first save.
            // Treat unknown or damaged data as an existing save for confirmation.
            let conflict = previous.map { data in
                !data.isEmpty && (GameCubeSaveCopy.hasProgress(data) || (try? GameCubeMemoryCard.inspect(file)) == nil)
            } ?? false
            let offer = SaveOffer(title: title, destination: root, conflict: conflict, candidates: candidates)
            let volume = try GameCubeSaveCopy.volume(root)
            if let choice = try saveTransfer.choose(offer) {
                cards[i].incoming = GameCubeSaveCopy(source: choice, previousHash: previousHash, destinationVolume: volume)
            }
        }
    }
}
