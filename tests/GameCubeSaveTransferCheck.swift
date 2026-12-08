import Foundation

// Compile with Batch, GameCubeMemoryCards, GameCubeBanner, RussianPatches and WiiTiles.
// Pass a FAT32 mount to exercise its rename semantics. Only fresh test directories are used.
@main struct GameCubeSaveTransferCheck {
    static func main() throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dest = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dest) }

        let disc = scratch.appendingPathComponent("games/I-Ninja [GNJEAF]/game.iso")
        try fm.createDirectory(at: disc.deletingLastPathComponent(), withIntermediateDirectories: true)
        var image = Data(count: 1 << 16)
        image.replaceSubrange(0..<6, with: "GNJEAF".utf8)
        image.replaceSubrange(28..<32, with: [0xc2, 0x33, 0x9f, 0x3d])
        try image.write(to: disc)
        let raw = "saves/GNJE.raw"
        let sourceSave = scratch.appendingPathComponent(raw)
        let targetSave = dest.appendingPathComponent(raw)
        let card = GameCubeMemoryCard(id: "GNJEAF", target: sourceSave, disc: disc, byteCount: 512 * 1024)
        _ = try card.install(in: scratch)
        var progress = try Data(contentsOf: sourceSave)
        // Mark one directory entry as occupied, and update its directory checksum.
        let base = 0x4000
        progress.replaceSubrange(base..<(base + 6), with: "GNJEAF".utf8)
        var sum = 0, inverse = 0
        for offset in stride(from: base, to: base + 0x1ffc, by: 2) {
            let word = Int(progress[offset]) << 8 | Int(progress[offset+1])
            sum += word
            inverse += word ^ 0xffff
        }
        for (i, checksum) in [sum,inverse].enumerated() {
            let low = checksum & 0xffff, word = low == 0xffff ? 0 : low
            let offset = base + 0x1ffc + 2*i
            progress[offset] = UInt8(truncatingIfNeeded: word >> 8)
            progress[offset+1] = UInt8(truncatingIfNeeded: word)
        }

        func run(_ mode: BatchMode = .sync, choose: @escaping @Sendable (SaveOffer) throws -> SaveSource?) throws -> BatchResult {
            let transfer = GameCubeSaveTransfer(roots: [scratch, dest], choose: choose)
            let batch = Batch(tool: URL(fileURLWithPath: "/usr/bin/false"), saveTransfer: transfer)
            return try batch.run(source: scratch, parent: dest, mode: mode, selectedGames: ["GNJEAF"],
                                 inputImages: mode == .sync ? [disc] : nil) { _ in }
        }
        func verify(_ condition: Bool, _ name: String) throws {
            guard condition else { throw BatchIssue("Failed: " + name) }
        }

        let blank = try run { _ in throw BatchIssue("Empty card offered") }
        try verify(blank.memoryCardsCreated == 1 && blank.savesCopied == 0, "empty source")
        try progress.write(to: sourceSave)
        _ = try run { offer in
            guard !offer.conflict else { throw BatchIssue("Unused target was treated as progress") }
            return nil
        }
        try fm.removeItem(at: targetSave)
        let added = try run { offer in
            guard !offer.conflict, offer.candidates.count == 1 else { throw BatchIssue("New save offer") }
            return offer.candidates[0]
        }
        try verify(added.savesCopied == 1 && added.saveBackups.isEmpty, "copy")
        try verify(try Data(contentsOf: targetSave) == progress, "copied bytes")
        _ = try run { _ in throw BatchIssue("Identical save offered") }
        var previous = progress
        previous[0xb000] = 77
        try previous.write(to: targetSave)
        _ = try run(.transfer) { offer in
            guard offer.conflict else { throw BatchIssue("Conflict expected") }
            return nil
        }
        try verify(try Data(contentsOf: targetSave) == previous, "keep destination")
        let replaced = try run(.transfer) { $0.candidates[0] }
        try verify(replaced.savesCopied == 1 && replaced.saveBackups.count == 1, "backup count")
        try verify(try Data(contentsOf: dest.appendingPathComponent(replaced.saveBackups[0])) == previous, "backup bytes")
        try verify(try Data(contentsOf: targetSave) == progress, "new progress")
        try verify(try Data(contentsOf: sourceSave) == progress, "source preserved")
        try previous.write(to: targetSave)
        do {
            _ = try run { offer in
                try Data("newer save".utf8).write(to: targetSave)
                return offer.candidates[0]
            }
            throw BatchIssue("Stale choice was applied")
        } catch let error as BatchIssue where error.localizedDescription.contains("изменилось") {}
        try verify(try Data(contentsOf: targetSave) == Data("newer save".utf8), "concurrent change")
        print("PASS: blank, copy, identical, keep, backup, replace, changed target; sync and transfer")
    }
}
