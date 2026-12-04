import CryptoKit
import Foundation

struct LocalizationRun: Sendable {
    let report: GameDoctorReport
    let output: URL?
}

struct SkywardRussianPatch {
    static let page = URL(string: "https://shedevr.org.ru/zelda64rus/translations.html")!
    static let archive = URL(string: "https://shedevr.org.ru/zelda64rus/translations/ss_rus/ZeldaSS_RUS_1.1_PATCH.rar")!
    static let archiveHash = "8bc940b643c87860991764574894e784542d36d1cabb476fc314fb6c76bb31f6"
    static let archiveLimit = 20_000_000
    private static let directory = "ZeldaSS_RUS_1.1_PATCH"
    private static let dialogueHashes = [
        "7999ad5ed7616528d242d1794f1404f0f9ac69a472f43f842d7bb967c037ee70",
        "c25bb7e65c4ff44629ab75d1b37928ac43b7e3eaa4eb36336a2d70df6bf4288e"
    ]

    enum Language { case russian, latin, unclear }

    private static let russianWords: Set<String> = [
        "это", "здесь", "тебе", "тебя", "себя", "меня", "мне", "него", "она", "они",
        "когда", "если", "может", "можешь", "чтобы", "который", "только", "ещё", "уже",
        "хорошо", "пожалуйста", "сейчас", "очень", "теперь", "нужно", "просто", "почему",
        "спасибо", "смотри", "ничего", "потому", "куда", "эта", "знаешь", "могу", "есть"
    ]

    private static let latinWords: Set<String> = [
        "the", "and", "you", "your", "for", "this", "that", "with", "have", "what",
        "here", "will", "can", "are", "there", "from", "not", "when", "about", "them",
        "more", "one", "our", "just", "les", "des", "une", "vous", "nous", "avec",
        "pour", "dans", "pas", "sur", "est", "bien", "tout", "plus", "cette", "comme"
    ]

    // Glyph remapping from the authors' published Skyward Sword RUS TBL.
    // Older patches use Latin and Greek code points to draw Russian letters.
    private static let russianGlyphs: [UInt16: UInt16] = [
        0x0041: 0x0410, 0x0042: 0x0412, 0x0043: 0x0421, 0x0045: 0x0415, 0x0048: 0x041D, 0x004B: 0x041A,
        0x004D: 0x041C, 0x004F: 0x041E, 0x0050: 0x0420, 0x0054: 0x0422, 0x0058: 0x0425, 0x0061: 0x0430,
        0x0063: 0x0441, 0x0065: 0x0435, 0x006F: 0x043E, 0x0070: 0x0440, 0x0078: 0x0445, 0x0079: 0x0443,
        0x00C0: 0x0418, 0x00C1: 0x0419, 0x00C2: 0x041B, 0x00C3: 0x041F, 0x00C4: 0x0423, 0x00C5: 0x042F,
        0x00C8: 0x0411, 0x00CA: 0x0427, 0x00CB: 0x0401, 0x00D1: 0x0414, 0x00D2: 0x0424, 0x00D3: 0x0426,
        0x00D7: 0x042D, 0x00DB: 0x0449, 0x00DC: 0x042A, 0x00DD: 0x0444, 0x00DF: 0x0417, 0x00E0: 0x044C,
        0x00E1: 0x0431, 0x00E2: 0x0432, 0x00E3: 0x0447, 0x00E4: 0x044F, 0x00E6: 0x0436, 0x00E7: 0x0433,
        0x00E9: 0x0442, 0x00EA: 0x044D, 0x00EB: 0x0451, 0x00EF: 0x0437, 0x00F1: 0x042C, 0x00F2: 0x043A,
        0x00F3: 0x043F, 0x00F5: 0x0446, 0x00F8: 0x0434, 0x00F9: 0x0438, 0x00FA: 0x0439, 0x00FB: 0x043B,
        0x00FC: 0x043D, 0x00FD: 0x044A, 0x00FF: 0x0413, 0x0152: 0x0416, 0x0178: 0x044B, 0x0386: 0x0448,
        0x0389: 0x0428, 0x038C: 0x042E, 0x038E: 0x042B, 0x038F: 0x0429, 0x0397: 0x044E, 0x03C6: 0x043C,
    ]

    let id: String
    let region: String

    init?(id: String) {
        guard id == "SOUP01" || id == "SOUE01" else { return nil }
        self.id = id
        region = id == "SOUP01" ? "P" : "E"
    }

    var country: String { region == "P" ? "EU" : "US" }
    var locale: String { region == "P" ? "en_GB" : "en_US" }
    var signature: String { region == "P" ? "COPYDATE_LAST_2011-09-30_224451" : "COPYDATE_LAST_2011-09-28_153155" }
    var dialoguePaths: [String] {
        ["0-Common.arc", "1-Town.arc"].map { "\(country)/Object/\(locale)/\($0)" }
    }

    // These are the exact data entries the authors' PAL/NTSC patch installs.
    var replacements: [(entry: String, path: String)] {
        let fonts = ["normal_00.brfnt", "normal_02.brfnt", "special_00.brfnt"]
        let objects = ["0-Common.arc", "1-Town.arc", "2-Forest.arc", "3-Mountain.arc", "4-Desert.arc", "5-CenterField.arc"]
        let layouts = [
            "DemoTitle.arc", "DoButton.arc", "endFinish_03.arc", "EndRoll.arc", "FileSelect.arc",
            "GameOver.arc", "gameOver_01.arc", "Map2D.arc", "MenuPause.arc", "MiniGame.arc",
            "MiniGameTime.arc", "saveBanner\(region == "P" ? "J" : "U").arc", "SeekerStone.arc",
            "Shop.arc", "SoftwareKeyboard.arc", "strap\(region == "P" ? "E" : "U").arc", "System2D.arc", "Title2D.arc"
        ]
        return [(Self.directory + "/Root\(region)/rels.arc", "rels.arc")]
            + fonts.map { (Self.directory + "/Font/\($0)", "\(country)/Font/\(locale)/\($0)") }
            + objects.map { (Self.directory + "/Object/\($0)", "\(country)/Object/\(locale)/\($0)") }
            + layouts.map { (Self.directory + "/Layout\(region)/\($0)", "\(country)/Layout/\($0)") }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func language(in archives: [Data]) -> Language {
        if archives.map(digest) == dialogueHashes { return .russian }
        guard archives.count == dialogueHashes.count else { return .unclear }
        let evidence = archives.map { dialogueEvidence([UInt8]($0)) }
        let matchedWords = evidence.reduce(into: Set<String>()) { $0.formUnion($1.words) }
        if matchedWords.count >= 8 { return .russian }
        if evidence.allSatisfy({ $0.latin >= 200 && $0.cyrillic == 0 && $0.latinWords.count >= 8 }) {
            return .latin
        }
        return .unclear
    }

    private struct Evidence {
        var words: Set<String> = []
        var latinWords: Set<String> = []
        var latin = 0
        var cyrillic = 0
    }

    // Skyward Sword stores UTF-16BE message sections in uncompressed U8 containers.
    private static func dialogueEvidence(_ bytes: [UInt8]) -> Evidence {
        var result = Evidence()
        guard bytes.count >= 32, integer(bytes, 0) == 0x55AA382D else { return result }
        let root = integer(bytes, 4)
        guard root >= 32, root <= bytes.count - 12,
              integer(bytes, root) >> 24 == 1 else { return result }
        let count = integer(bytes, root + 8)
        guard count > 1, count <= (bytes.count - root) / 12 else { return result }
        for index in 1..<count {
            let node = root + index * 12
            guard bytes[node] == 0 else { continue }
            let start = integer(bytes, node + 4)
            let size = integer(bytes, node + 8)
            guard size >= 32, start <= bytes.count, size <= bytes.count - start,
                  bytes[start..<start+8].elementsEqual("MsgStdBn".utf8),
                  bytes[start+8] == 0xFE, bytes[start+9] == 0xFF, bytes[start+12] == 1 else { continue }
            readMessages(bytes, start: start, end: start + size, into: &result)
        }
        return result
    }

    private static func readMessages(_ bytes: [UInt8], start: Int, end: Int, into result: inout Evidence) {
        let sectionCount = Int(bytes[start+14]) * 256 + Int(bytes[start+15])
        var offset = start + 32
        for _ in 0..<sectionCount {
            guard offset <= end - 16 else { return }
            let length = integer(bytes, offset+4)
            let body = offset + 16
            guard length <= end - body else { return }
            if bytes[offset..<offset+4].elementsEqual("TXT2".utf8), length >= 8 {
                let count = integer(bytes, body)
                if count > 0, count <= (length - 4) / 4 {
                    let first = integer(bytes, body+4)
                    if first >= 4 + count * 4, first < length {
                        collectLetters(bytes, start: body + first, end: body + length, into: &result)
                    }
                }
            }
            offset = start + ((body + length - start + 15) & ~15)
        }
    }

    private static func collectLetters(_ bytes: [UInt8], start: Int, end: Int, into result: inout Evidence) {
        var units: [UInt16] = []
        func completeWord() {
            guard !units.isEmpty else { return }
            if units.count > 1, units.count <= 16 {
                let word = String(decoding: units, as: UTF16.self).lowercased()
                if russianWords.contains(word) { result.words.insert(word) }
                if latinWords.contains(word) { result.latinWords.insert(word) }
                let remapped = units.compactMap { russianGlyphs[$0] }
                if remapped.count == units.count {
                    let word = String(decoding: remapped, as: UTF16.self).lowercased()
                    if russianWords.contains(word) { result.words.insert(word) }
                }
            }
            units.removeAll(keepingCapacity: true)
        }
        var offset = start
        while offset + 1 < end {
            let unit = UInt16(bytes[offset]) << 8 | UInt16(bytes[offset+1])
            offset += 2
            if unit == 0x000E, offset + 5 < end {
                completeWord()
                let argumentLength = Int(bytes[offset+4]) * 256 + Int(bytes[offset+5])
                offset += 6 + argumentLength
                continue
            }
            if unit == 0x000F {
                completeWord()
                offset += 4
                continue
            }
            if (0x0400...0x052F).contains(unit) {
                result.cyrillic += 1
                units.append(unit)
            } else if (65...90).contains(unit) || (97...122).contains(unit) {
                result.latin += 1
                units.append(unit)
            } else if russianGlyphs[unit] != nil {
                units.append(unit)
            } else {
                completeWord()
            }
        }
        completeWord()
    }

    private static func integer(_ bytes: [UInt8], _ at: Int) -> Int {
        bytes[at..<at+4].reduce(0) { ($0 << 8) | Int($1) }
    }
}

extension Batch {
    func localize(source: URL, parent: URL?, archive localArchive: URL?,
                  progress: (BatchProgress) -> Void) throws -> LocalizationRun {
        let (root, images, split) = try imageCandidates(source)
        var findings: [GameDoctorFinding] = []
        var output: URL?
        let scratch = files.temporaryDirectory.appendingPathComponent("Wii-WBFS-language-" + UUID().uuidString)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }

        for (index, image) in images.enumerated() {
            try cancellation.check()
            let relative = relativePath(of: image, in: root).joined(separator: "/")
            let ext = image.pathExtension.lowercased()
            var title = image.deletingPathExtension().lastPathComponent
            func add(_ outcome: GameDoctorFinding.Outcome, _ checks: String, notes: [String] = []) {
                findings.append(.init(title: title, file: relative, outcome: outcome, checks: checks, notes: notes))
            }
            progress(.init(total: images.count, completed: index, activity: "Проверяю язык · " + image.lastPathComponent))
            do {
                if partNumber(image) != nil {
                    throw BatchIssue("Отсутствует основной файл WBFS. Все части должны лежать рядом.")
                }
                guard ["iso", "wbfs", "gcm"].contains(ext), !image.lastPathComponent.lowercased().hasSuffix(".nkit.iso") else {
                    add(.skipped, "Проверка языка доступна для ISO, WBFS и GCM.")
                    continue
                }
                let id: String
                if ext == "wbfs" {
                    try checkWBFSParts(image, siblings: split[groupKey(image)] ?? [])
                    id = try imageID(image)
                } else {
                    let header = try GameHeader(file: image)
                    id = header.id
                    if !header.title.isEmpty { title = header.title }
                }
                guard let profile = SkywardRussianPatch(id: id) else {
                    add(.skipped, "Язык не определён. Для \(id) пока нет проверенного способа распознать русский перевод.")
                    continue
                }
                title = "The Legend of Zelda: Skyward Sword"
                let sample = scratch.appendingPathComponent("sample-\(index)")
                let sourceFiles = ["+/files/" + profile.signature] + profile.dialoguePaths.map { "+/files/" + $0 }
                _ = try invoke(["EXTRACT", "--esc=", "--psel", "DATA"] +
                               sourceFiles.map { "--files=" + $0 } + [image.path, sample.path])
                let contents = sample.appendingPathComponent("files")
                let language = SkywardRussianPatch.language(in: try readDialogues(profile, from: contents))
                if language == .russian {
                    add(.passed, "Русский уже есть. Поиск и применение патча пропущены.")
                    continue
                }
                guard language == .latin,
                      files.fileExists(atPath: contents.appendingPathComponent(profile.signature).path) else {
                    add(.skipped, "Язык или версия образа не подтверждены. Автоматический поиск пропущен.")
                    continue
                }
                guard let parent else {
                    add(.notes, "Русский текст не найден. Доступен перевод Zelda64rus 1.1.",
                        notes: ["Включи «Применить найденный перевод» и повтори проверку, чтобы создать копию."])
                    continue
                }
                progress(.init(total: images.count, completed: index, activity: "Применяю перевод Zelda64rus · " + id))
                let patch = try prepareRussianArchive(localArchive, in: scratch)
                let destination = try saveLocalizedSkyward(image, profile: profile, patch: patch, parent: parent)
                output = destination.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                add(.passed, "Русифицированная копия сохранена. Исходный образ сохранён.", notes: [destination.path])
            } catch {
                try cancellation.check()
                add(.failed, BatchIssue.explain(error))
            }
        }
        progress(.init(total: images.count, completed: images.count, activity: "Проверка языка завершена"))
        return .init(report: .init(findings: findings), output: output)
    }

    private func readDialogues(_ profile: SkywardRussianPatch, from root: URL) throws -> [Data] {
        try profile.dialoguePaths.map { relative in
            let file = root.appendingPathComponent(relative)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0, size <= 8_000_000 else {
                throw BatchIssue("Нет читаемого файла диалогов для проверки русского языка.")
            }
            return try Data(contentsOf: file)
        }
    }

    private func prepareRussianArchive(_ localArchive: URL?, in scratch: URL) throws -> URL {
        let verified = scratch.appendingPathComponent("verified-skyward.rar")
        if files.fileExists(atPath: verified.path) { return verified }
        let staging = scratch.appendingPathComponent("download.rar")
        defer { try? files.removeItem(at: staging) }
        if let localArchive {
            let values = try localArchive.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0, size <= SkywardRussianPatch.archiveLimit else {
                throw BatchIssue("Выбери оригинальный архив ZeldaSS_RUS_1.1_PATCH.rar.")
            }
            try files.copyItem(at: localArchive, to: staging)
        } else {
            _ = try invoke(["--disable", "--fail", "--location", "--silent", "--show-error",
                            "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "15",
                            "--max-time", "120", "--max-filesize", String(SkywardRussianPatch.archiveLimit),
                            "--output", staging.path, SkywardRussianPatch.archive.absoluteString],
                           executable: URL(fileURLWithPath: "/usr/bin/curl"))
        }
        try cancellation.check()
        guard SkywardRussianPatch.digest(try Data(contentsOf: staging)) == SkywardRussianPatch.archiveHash else {
            throw BatchIssue("Контрольная сумма архива не совпала с проверенным переводом Zelda64rus 1.1.")
        }
        try files.moveItem(at: staging, to: verified)
        return verified
    }

    private func saveLocalizedSkyward(_ image: URL, profile: SkywardRussianPatch,
                                      patch: URL, parent: URL) throws -> URL {
        let root = parent.resolvingSymlinksInPath().standardizedFileURL
        let destination = root.appendingPathComponent("Skyward Sword RU [\(profile.id)]")
        let attributes = try root.resourceValues(forKeys: [.isDirectoryKey, .volumeAvailableCapacityKey])
        guard attributes.isDirectory == true, files.isWritableFile(atPath: root.path) else {
            throw BatchIssue("Выбери доступную для записи папку на Mac.")
        }
        guard !files.fileExists(atPath: destination.path) else {
            throw BatchIssue("Папка «\(destination.lastPathComponent)» уже есть. Выбери другое место для новой копии.")
        }
        if let available = attributes.volumeAvailableCapacity, available < 10 * 1024 * 1024 * 1024 {
            throw BatchIssue("Для распаковки игры и сборки WBFS нужно около 10 ГиБ свободного места.")
        }
        let stage = root.appendingPathComponent(".wii-russian-" + UUID().uuidString)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        let disc = stage.appendingPathComponent("disc")
        _ = try invoke(["EXTRACT", "--esc=", "--psel", "DATA", image.path, disc.path])
        let content = disc.appendingPathComponent("files")
        guard files.fileExists(atPath: content.appendingPathComponent(profile.signature).path) else {
            throw BatchIssue("Версия извлечённого образа не совпадает с версией перевода.")
        }
        let payload = stage.appendingPathComponent("patch")
        try files.createDirectory(at: payload, withIntermediateDirectories: false)
        _ = try invoke(["-xf", patch.path, "-C", payload.path] + profile.replacements.map(\.entry),
                       executable: URL(fileURLWithPath: "/usr/bin/tar"))
        for replacement in profile.replacements {
            try cancellation.check()
            let from = payload.appendingPathComponent(replacement.entry)
            let to = content.appendingPathComponent(replacement.path)
            let file = try from.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            let original = try to.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard file.isRegularFile == true, file.isSymbolicLink != true,
                  original.isRegularFile == true, original.isSymbolicLink != true else {
                throw BatchIssue("Не совпал файл в образе: \(replacement.path).")
            }
            try files.removeItem(at: to)
            try files.moveItem(at: from, to: to)
        }

        let prepared = stage.appendingPathComponent("result")
        let relative = "wbfs/The Legend of Zelda - Skyward Sword [\(profile.id)]"
        let folder = prepared.appendingPathComponent(relative)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let wbfs = folder.appendingPathComponent(profile.id + ".wbfs")
        _ = try invoke(["COPY", "--wbfs", "--esc=", "--split-size", splitSize, "--boot-id=" + profile.id,
                        "--disc-id=" + profile.id, "--tt-id=" + String(profile.id.prefix(4)), "--wbfs-id=" + profile.id,
                        "--name", "The Legend of Zelda Skyward Sword", disc.path, wbfs.path])
        guard try imageID(wbfs) == profile.id else { throw BatchIssue("Код игры изменился после сборки.") }
        let rebuilt = stage.appendingPathComponent("verify")
        _ = try invoke(["EXTRACT", "--esc=", "--psel", "DATA"] +
                       profile.dialoguePaths.map { "--files=+/files/" + $0 } + [wbfs.path, rebuilt.path])
        guard SkywardRussianPatch.language(in: try readDialogues(profile, from: rebuilt.appendingPathComponent("files"))) == .russian else {
            throw BatchIssue("После сборки не удалось подтвердить русский текст в копии.")
        }
        try verifyWiiData(wbfs)
        try cancellation.check()
        try files.moveItem(at: prepared, to: destination)
        return destination.appendingPathComponent(relative)
    }
}
