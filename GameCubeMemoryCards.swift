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
    var requiredSpace: Int64 { existingSize == 0 ? Int64(byteCount) : 0 }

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
