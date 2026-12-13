import Foundation
import DiscRecording

// Run with the bundled WIT path and optionally a known complete Wii WBFS.
// All checks use files or simulated media. Never starts a burn.
@main struct DiscWriterCheck {
    static func rejects(_ action: () throws -> Void) {
        do { try action(); fatalError("Invalid input accepted") } catch {}
    }

    static func main() throws {
        let tool = URL(fileURLWithPath: CommandLine.arguments[1])
        let batch = Batch(tool: tool)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        func medium(_ type: String?, _ empty: Bool, _ count: Int64) throws -> BlankDVD {
            try BlankDVD.validate(drive: "Test", media: type, blank: empty, sectors: count, bytes: 4_699_979_776)
        }
        for type in [DRDeviceMediaTypeDVDR, DRDeviceMediaTypeDVDPlusR] {
            _ = try medium(type, true, 2_295_104)
            rejects { _ = try medium(type, false, 2_295_104) }
            rejects { _ = try medium(type, true, 1_000) }
        }
        rejects { _ = try medium(nil, true, 0) }
        rejects { _ = try medium(DRDeviceMediaTypeDVDRW, true, 2_295_104) }
        let file = dir.appendingPathComponent("Test game.iso")
        let args = BlankDVD.arguments(for: file)
        precondition(args.last == file.path && args.contains("-verifyburn") && args.contains("-eject"))
        precondition(!args.contains { $0.contains("erase") })
        let partial = dir.appendingPathComponent("TEST01.wbfs")
        try Data([87,66,70,83,0,0,16,0,9,21,1,0]).write(to: partial)
        rejects { _ = try batch.prepareDisc(partial) }
        try Data("bad".utf8).write(to: file)
        rejects { _ = try batch.prepareDisc(file) }

        // Sparse fixture with a GameCube header, one DOL section and a root directory.
        var data = Data(count: 0x3100)
        func word(_ off: Int, _ num: UInt32) {
            withUnsafeBytes(of: num.bigEndian) { data.replaceSubrange(off..<off+4, with: $0) }
        }
        data.replaceSubrange(0..<6, with: "GZZE01".utf8)
        word(28, 0xc2339f3d)
        word(0x420, 0x1000); word(0x424, 0x3000); word(0x428, 12)
        word(0x1000, 0x100); word(0x1090, 4)
        word(0x3000, 0x01000000); word(0x3008, 1)
        try data.write(to: file)
        let h = try FileHandle(forWritingTo: file)
        try h.truncate(atOffset: 1_459_978_240)
        try h.close()
        rejects { _ = try batch.prepareDisc(file, expected: "GYYE01") }
        let cube = try batch.prepareDisc(file)
        precondition(cube.gameCube && cube.id == "GZZE01")
        cube.removeTemporaryCopy()
        precondition(FileManager.default.fileExists(atPath: file.path))
        precondition(!FileManager.default.fileExists(atPath: cube.file.path))
        if CommandLine.arguments.count > 2 {
            let src = URL(fileURLWithPath: CommandLine.arguments[2])
            let wii = try batch.prepareDisc(src)
            defer { wii.removeTemporaryCopy() }
            precondition(!wii.gameCube && wii.bytes == 4_699_979_776)
            print("Wii ISO OK", wii.id, wii.bytes)
        }
        batch.cancellation.cancel()
        rejects { _ = try batch.prepareDisc(file) }
        print("DiscWriter checks OK")
    }
}
