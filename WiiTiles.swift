import CryptoKit
import Foundation
import JavaScriptCore

enum WiiTileStorage: String, CaseIterable, Sendable {
    case sd
    case usb

    case cfgSD = "cfg-sd"
    case cfgUSB = "cfg-usb"

    var usesCFG: Bool { self == .cfgSD || self == .cfgUSB }
    var usesUSB: Bool { self == .usb || self == .cfgUSB }
    static func route(cfg: Bool, usb: Bool) -> Self {
        cfg ? (usb ? .cfgUSB : .cfgSD) : (usb ? .usb : .sd)
    }
    var folderName: String {
        if usesCFG { return usesUSB ? "CFG USB" : "CFG SD" }
        return usesUSB ? "Wii Game Tiles USB" : "Wii Game Tiles"
    }
    var path: [String] { ["wad", folderName] }
    var forwarderName: String {
        if usesCFG { return "CFGUSBForwarder.dol" }
        return usesUSB ? "USBLoaderGXForwarder.dol" : "USBLoaderGXForwarderSD.dol"
    }
}

struct WiiTile {
    let id: String
    let title: String
    let folderName: String
    let gameCube: Bool
}

struct WiiTileReport: Sendable {
    let installedFiles: Int
    let standardBanners: Int
    let errors: [String]
}

protocol WiiTileBuilding {
    func make(_ tile: WiiTile, gameBanner: Data?) throws -> (wad: Data, standardBanner: Bool)
    func saveChannelIDs()
}

final class WiiTileBuilder: WiiTileBuilding {
    private let context: JSContext
    private let makeTile: JSValue
    private let checkBanner: JSValue
    private let base: String
    private let forwarder: String
    private let key: String
    private let genericBanner: String
    private let gameCubeTemplate: GameCubeBanner?
    private let storage: WiiTileStorage
    private var channelIDs: [String: String]
    private let preferences: UserDefaults

    init(keyFile: URL, assets: URL, storage: WiiTileStorage = .sd, preferences: UserDefaults = .standard) throws {
        let commonKey = try Self.readSharedKey(keyFile)
        guard let context = JSContext() else {
            throw BatchIssue("Не удалось запустить генератор плиток.")
        }
        let digest: @convention(block) (String, String) -> String = { algorithm, string in
            guard let data = Data(base64Encoded: string) else { return "" }
            switch algorithm {
            case "SHA-1": return Data(Insecure.SHA1.hash(data: data)).base64EncodedString()
            case "SHA-256": return Data(SHA256.hash(data: data)).base64EncodedString()
            default: return ""
            }
        }
        context.setObject(digest, forKeyedSubscript: "nativeDigest" as NSString)
        let script = assets.appendingPathComponent("tile-engine.js")
        context.evaluateScript(try String(contentsOf: script, encoding: .utf8), withSourceURL: script)
        guard let makeTile = context.objectForKeyedSubscript("makeWiiTile"), !makeTile.isUndefined,
              let checkBanner = context.objectForKeyedSubscript("checkWiiBanner"), !checkBanner.isUndefined else {
            throw BatchIssue("Генератор плиток не загрузился.")
        }
        self.context = context
        self.makeTile = makeTile
        self.checkBanner = checkBanner
        self.storage = storage
        key = commonKey.base64EncodedString()
        base = try Data(contentsOf: assets.appendingPathComponent("universal-base.wxd")).base64EncodedString()
        forwarder = try Data(contentsOf: assets.appendingPathComponent(storage.forwarderName)).base64EncodedString()
        let bannerWad = try Data(contentsOf: assets.appendingPathComponent("loader-banner.wad"))
        guard let prepareBanner = context.objectForKeyedSubscript("prepareWiiBanner"), !prepareBanner.isUndefined else {
            throw BatchIssue("Генератор стандартного баннера не загрузился.")
        }
        genericBanner = try Self.run(prepareBanner, in: context, arguments: [bannerWad.base64EncodedString(), key])
        gameCubeTemplate = Data(base64Encoded: genericBanner).flatMap(GameCubeBanner.init(template:))
        self.preferences = preferences
        channelIDs = preferences.dictionary(forKey: "wiiTileIDs") as? [String: String] ?? [:]
        guard checkBanner.call(withArguments: [genericBanner, "Wii"])?.toBool() == true else {
            throw BatchIssue("Проверка стандартного баннера для меню Wii не прошла.")
        }
    }

    func make(_ tile: WiiTile, gameBanner: Data?) throws -> (wad: Data, standardBanner: Bool) {
        guard !tile.gameCube || !storage.usesCFG else {
            throw BatchIssue("Для плиток GameCube выбери USB Loader GX.")
        }
        // These discs have banners known to cause trouble when used as channel banners.
        let candidate: String?
        if tile.gameCube {
            candidate = gameBanner.flatMap { gameCubeTemplate?.make(from: $0)?.base64EncodedString() }
        } else {
            candidate = ["SBL", "SSQ"].contains(String(tile.id.prefix(3))) ? nil : gameBanner?.base64EncodedString()
        }
        let banner = candidate.flatMap { encoded in
            checkBanner.call(withArguments: [encoded, tile.title])?.toBool() == true ? encoded : nil
        }
        let id = try channelID(for: tile.id)

        let encoded = try Self.run(makeTile, in: context,
                                   arguments: [tile.id, id, tile.title, banner ?? genericBanner, base, forwarder, key, storage.rawValue])
        guard let wad = Data(base64Encoded: encoded) else {
            throw BatchIssue("Не удалось получить готовый WAD.")
        }
        return (wad, banner == nil)
    }

    /// Only replace the artwork of an existing shortcut with the same channel
    /// title ID and launch code. The TMD identifies both without decrypting it.
    static func sameShortcut(_ first: Data, _ second: Data) -> Bool {
        func identity(_ data: Data) -> Data? {
            func integer(_ offset: Int, _ count: Int) -> Int {
                data[offset..<offset+count].reduce(0) { $0 << 8 | Int($1) }
            }
            guard data.count >= 32, integer(0, 4) == 32 else { return nil }
            func aligned(_ bytes: Int) -> Int { (bytes + 63) / 64 * 64 }
            let tmd = [0, 8, 12, 16].reduce(0) { $0 + aligned(integer($1, 4)) }
            let length = integer(20, 4)
            guard length >= 0x1e4, tmd + length <= data.count,
                  integer(tmd, 4) == 0x10001, integer(tmd+0x18c, 4) == 0x10001 else { return nil }
            let count = integer(tmd+0x1de, 2)
            guard count == 2, 0x1e4 + count*36 <= length else { return nil }
            for i in 0..<count {
                let record = tmd + 0x1e4 + 36*i
                if integer(record+4, 2) == 1 {
                    return data.subdata(in: tmd+0x18c..<tmd+0x194) + data.subdata(in: record+16..<record+36)
                }
            }
            return nil
        }
        guard let id = identity(first) else { return false }
        return id == identity(second)
    }

    private static func run(_ function: JSValue, in context: JSContext, arguments: [String]) throws -> String {
        var completed: Result<String, BatchIssue>?
        let callback: @convention(block) (String, String) -> Void = { encoded, error in
            if !error.isEmpty {
                completed = .failure(BatchIssue(error))
            } else if !encoded.isEmpty {
                completed = .success(encoded)
            } else {
                completed = .failure(BatchIssue("Генератор плиток вернул пустой результат."))
            }
        }
        context.setObject(callback, forKeyedSubscript: "tileFinished" as NSString)
        defer { context.setObject(NSNull(), forKeyedSubscript: "tileFinished" as NSString) }
        _ = function.call(withArguments: arguments)
        guard let completed else {
            throw BatchIssue("Генератор плитки завершился без результата.")
        }
        return try completed.get()
    }

    func saveChannelIDs() {
        preferences.set(channelIDs, forKey: "wiiTileIDs")
    }

    static func locateKey(
        on card: URL?, in source: URL?, saved: URL?, mountedVolumes: [URL] = [],
        validating: (URL) -> Bool = { (try? WiiTileBuilder.readSharedKey($0)) != nil }
    ) -> URL? {
        func keys(in folders: [URL]) -> [URL] {
            folders.flatMap { folder in
                [folder.appendingPathComponent("keys.bin"), folder.appendingPathComponent("bootmii/keys.bin")]
            }
        }
        let candidates = keys(in: [card, source].compactMap { $0 }) + [saved].compactMap { $0 } + keys(in: mountedVolumes)
        var checked = Set<String>()
        return candidates.first { checked.insert($0.standardizedFileURL.path).inserted && validating($0) }
    }

    static func readSharedKey(_ file: URL) throws -> Data {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size == 16 || size == 1024 else {
            throw BatchIssue("Выбери файл keys.bin из резервной копии обычной Wii (BootMii).")
        }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        try reader.seek(toOffset: size == 16 ? 0 : 0x114)
        let result = try reader.read(upToCount: 16) ?? Data()
        let fingerprint = SHA256.hash(data: result).map { String(format: "%02x", $0) }.joined()
        guard fingerprint == "de38aeab4fe0c36d828a47e6fd315100e7ce234d3b00aa25e6ad6f5ff2824af8" else {
            throw BatchIssue("Этот ключ не подходит. Выбери keys.bin из резервной копии BootMii для Wii.")
        }
        return result
    }

    private func channelID(for gameID: String) throws -> String {
        if let existing = channelIDs[gameID] { return existing }
        let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let digest = Array(SHA256.hash(data: Data(gameID.utf8)))
        let startingPoint = (Int(digest[0]) << 16 | Int(digest[1]) << 8 | Int(digest[2])) % 46_656
        let used = Set(channelIDs.values)
        for offset in 0..<46_656 {
            let n = (startingPoint + offset) % 46_656
            let candidate = "9" + String([digits[n / 1296], digits[n / 36 % 36], digits[n % 36]])
            if !used.contains(candidate) {
                channelIDs[gameID] = candidate
                return candidate
            }
        }
        throw BatchIssue("Не осталось свободных кодов плиток.")
    }
}
