import AppKit
import Combine
import DiskArbitration
import Foundation

struct MountedDrive: Identifiable, Equatable, Sendable {
    let url: URL
    let name: String
    let freeBytes: Int?
    let readOnly: Bool
    let network: Bool

    var cardID: String? = nil
    var id: String { url.path }

    private static func cardIdentity(at url: URL, name: String, local: Bool) -> String? {
        guard local, let session = DASessionCreate(nil),
              let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL),
              let info = DADiskCopyDescription(disk) as? [String: Any] else { return nil }
        let media = [kDADiskDescriptionDeviceProtocolKey, kDADiskDescriptionDeviceModelKey,
                     kDADiskDescriptionMediaNameKey].compactMap { info[$0 as String] as? String }
            .joined(separator: " ").lowercased()
        let sd = media.contains("secure digital") || media.contains("card reader") || media.contains("sdxc") || media.contains("sdhc")
        let named = name.range(of: #"(?i)(^|[^a-z])(micro)?sd(hc|xc)?($|[^a-z])"#, options: .regularExpression) != nil
        let layout = ["games", "wbfs", "apps/nintendont", "apps/usbloader_gx"].contains { component in
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.appendingPathComponent(component).path, isDirectory: &dir) && dir.boolValue
        }
        guard sd || named || layout else { return nil }
        let uuid = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        guard let diskName = DADiskGetBSDName(disk) else { return nil }
        return (uuid ?? name) + ":" + String(cString: diskName)
    }

    var detail: String {
        if readOnly { return "Только чтение" }
        var parts = [String]()
        if network { parts.append("Сетевой диск") }
        if let freeBytes {
            let available = ByteCountFormatter.string(fromByteCount: Int64(freeBytes), countStyle: .file)
            parts.append("Свободно \(available)")
        }
        return parts.isEmpty ? "Внешний диск" : parts.joined(separator: " · ")
    }

    static func list() -> [MountedDrive] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeIsInternalKey, .volumeIsLocalKey,
            .volumeAvailableCapacityKey, .volumeIsReadOnlyKey
        ]
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []
        var seen = Set<String>()
        return volumes.compactMap { url -> MountedDrive? in
            let values = try? url.resourceValues(forKeys: keys)
            guard url.path != "/",
                  values?.volumeIsInternal != true,
                  url.path.hasPrefix("/Volumes/") || values?.volumeIsLocal == false,
                  seen.insert(url.path).inserted else { return nil }
            let name = values?.volumeName ?? url.lastPathComponent
            return MountedDrive(url: url, name: name,
                                freeBytes: values?.volumeAvailableCapacity,
                                readOnly: values?.volumeIsReadOnly == true,
                                network: values?.volumeIsLocal == false,
                                cardID: cardIdentity(at: url, name: name, local: values?.volumeIsLocal == true))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@MainActor
final class ConverterModel: ObservableObject {
    enum Status: Sendable {
        case idle
        case running(BatchProgress?)
        case cancelling
        case cancelled
        case done(BatchResult)
        case diagnosed(GameDoctorReport)
        case localized(LocalizationRun)
        case error(String)
    }

    @Published var mode: BatchMode = .prepare {
        didSet {
            if oldValue != mode { importingToCard = false }
            updateOutputPlan()
            clearMessage()
        }
    }
    @Published var cardWorking = false
    @Published private(set) var activeCardID: String?
    @Published private(set) var importingToCard = false
    var cards: [MountedDrive] { drives.filter { $0.cardID != nil } }
    var activeCard: MountedDrive? { cards.first { $0.cardID == activeCardID } }

    func focusCard(_ drive: MountedDrive) {
        guard !busy, drive.cardID != nil else { return }
        activeCardID = drive.cardID
        importingToCard = false
        mode = .sync
        setParent(drive.url)
    }

    func startCardImport(_ drive: MountedDrive) {
        guard !busy, activeCard?.cardID == drive.cardID, let picked = pickFolder(
            title: "Выбери папку с новыми играми", start: nil, canCreate: false
        ) else { return }
        setSource(picked)
        setParent(drive.url)
        importingToCard = true
    }

    func showInstalled() { if !busy { importingToCard = false; clearMessage() } }

    @Published var syncTiles = true {
        didSet { clearMessage() }
    }
    @Published var createMissingTiles = false {
        didSet { clearMessage() }
    }
    @Published private(set) var transferParent: URL?
    @Published private(set) var source: URL?
    @Published private(set) var parent: URL?
    @Published private(set) var output: URL?
    @Published private(set) var status: Status = .idle
    @Published var spacePrompt: CardSpacePrompt?
    @Published var prepareConflict: PrepareConflict?
    @Published var shownVerification: GameDoctorReport?
    @Published var applyRussianPatch = false {
        didSet { clearMessage() }
    }
    @Published private(set) var russianArchive: URL?
    @Published private(set) var keyFile: URL?
    @Published private(set) var drives: [MountedDrive] = []
    @Published private(set) var driveScanInProgress = false
    @Published private(set) var hasScannedDrives = false
    @Published private(set) var customDestination = false
    @Published var verifyPrepared: Bool {
        didSet {
            preferences.set(verifyPrepared, forKey: "verifyPreparedGames")
            clearMessage()
        }
    }
    @Published var createTiles: Bool {
        didSet {
            preferences.set(createTiles, forKey: "createWiiTiles")
            clearMessage()
        }
    }
    @Published var tileStorage: WiiTileStorage {
        didSet {
            preferences.set(tileStorage.rawValue, forKey: "wiiTileStorage")
            updateOutputPlan()
            clearMessage()
        }
    }

    private let preferences: UserDefaults
    private let tool: URL?
    private let tileAssets: URL?
    private let scan: @Sendable () -> [MountedDrive]
    private var runID: UUID?
    private var cancellation: BatchCancellation?
    private var needsAnotherScan = false

    init(preferences: UserDefaults = .standard,
         tool: URL? = Bundle.main.url(forAuxiliaryExecutable: "wit"),
         tileAssets: URL? = Bundle.main.resourceURL?.appendingPathComponent("Wii Tiles", isDirectory: true),
         scan: @escaping @Sendable () -> [MountedDrive] = MountedDrive.list) {
        self.preferences = preferences
        self.tool = tool
        self.tileAssets = tileAssets
        self.scan = scan
        verifyPrepared = preferences.object(forKey: "verifyPreparedGames") as? Bool ?? true
        createTiles = preferences.object(forKey: "createWiiTiles") as? Bool ?? true
        tileStorage = preferences.string(forKey: "wiiTileStorage").flatMap(WiiTileStorage.init(rawValue:)) ?? .sd
        keyFile = preferences.string(forKey: "wiiKeyFilePath").map { URL(fileURLWithPath: $0) }
    }

    var busy: Bool { runID != nil || cardWorking }
    var hasKeyFile: Bool {
        WiiTileBuilder.locateKey(on: mode.writesToCard ? transferParent : nil, in: source, saved: keyFile,
                                 mountedVolumes: drives.filter { !$0.network }.map(\.url)) != nil
    }
    var destination: URL? {
        switch mode {
        case .prepare: parent
        case .tilesOnly, .doctor: source
        case .localize: applyRussianPatch ? parent : source
        case .transfer, .sync: transferParent
        }
    }

    var needsTileBuilder: Bool {
        switch mode {
        case .prepare: createTiles
        case .tilesOnly: true
        case .transfer: createMissingTiles
        case .sync: syncTiles
        case .doctor, .localize: false
        }
    }

    var canConvert: Bool { source != nil && destination != nil && !busy }

    var verificationReport: GameDoctorReport? {
        switch status {
        case let .diagnosed(report): report
        case let .localized(result): result.report
        case let .done(result): result.verification
        default: nil
        }
    }

    func refreshDrives(clearError: Bool = false) {
        if clearError, case .error = status { clearMessage() }
        if driveScanInProgress {
            needsAnotherScan = true
            return
        }
        driveScanInProgress = true
        let scan = scan
        Task {
            let found = await Task.detached(priority: .userInitiated, operation: scan).value
            drives = found
            if activeCard == nil {
                activeCardID = cards.first?.cardID
                importingToCard = false
                if mode == .sync {
                    if runID != nil { cancel() }
                    if let card = activeCard { setParent(card.url) }
                    else { mode = .prepare }
                }
            }
            driveScanInProgress = false
            hasScannedDrives = true
            if !busy { updateOutputPlan() }
            if needsAnotherScan {
                needsAnotherScan = false
                refreshDrives()
            }
        }
    }

    func selectSource(startingAt location: URL? = nil) {
        guard !busy, let selected = pickFolder(
            title: mode.selectsImages ? "Выбери образ или папку с играми" : "Выбери папку с играми",
            start: location ?? source, canCreate: false, canChooseFiles: mode.selectsImages
        ) else { return }
        setSource(selected)
    }

    func selectParent(startingAt location: URL? = nil) {
        guard !busy, mode != .tilesOnly, mode != .doctor, let selected = pickFolder(
            title: mode.writesToCard ? "Выбери корень SD-карты или USB-флешки" : "Выбери, куда сохранить копию",
            start: location ?? destination, canCreate: !mode.writesToCard
        ) else { return }
        setParent(selected)
    }

    func setSource(_ selected: URL) {
        guard !busy else { return }
        source = selected
        if !customDestination { parent = Batch.defaultParent(for: selected) }
        updateOutputPlan()
        clearMessage()
    }

    func setParent(_ selected: URL) {
        guard !busy else { return }
        if mode.writesToCard {
            transferParent = selected
        } else {
            parent = selected
            customDestination = true
        }
        updateOutputPlan()
        clearMessage()
    }

    func useSiblingFolder() {
        guard !busy, let source else { return }
        parent = Batch.defaultParent(for: source)
        customDestination = false
        updateOutputPlan()
        clearMessage()
    }

    func clearMessage() {
        if !busy {
            status = .idle
            prepareConflict = nil
        }
    }

    @discardableResult
    func selectKey() -> Bool {
        guard !busy else { return false }
        let panel = NSOpenPanel()
        panel.title = "Выбери keys.bin"
        panel.message = "Выбери keys.bin с SD-карты или из резервной копии BootMii на Mac."
        panel.prompt = "Выбрать"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = keyFile?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let file = panel.url else { return false }
        do {
            _ = try WiiTileBuilder.readSharedKey(file)
            preferences.set(file.path, forKey: "wiiKeyFilePath")
            keyFile = file
            clearMessage()
            return true
        } catch {
            status = .error(BatchIssue.explain(error))
            return false
        }
    }

    func continueOnCard(with selected: Set<String>) {
        guard let prompt = spacePrompt, !selected.isEmpty, prompt.required(for: selected) <= prompt.available else { return }
        spacePrompt = nil
        convert(selectedGames: selected)
    }

    func resolvePrepareConflict(_ conflict: PrepareConflict, update: Bool) {
        guard prepareConflict?.id == conflict.id, mode == .prepare else { return }
        prepareConflict = nil
        convert(prepareDestination: update ? .update(conflict.existing) : .new(conflict.next))
    }

    func convert(selectedGames: Set<String>? = nil, prepareDestination: PrepareDestination? = nil) {
        guard !busy, let source, let parent = destination else { return }
        clearMessage()
        guard let tool else {
            status = .error("В приложении отсутствует конвертер Wiimms ISO Tools.")
            return
        }
        let mode = mode
        if mode == .prepare, prepareDestination == nil, let conflict = Batch.prepareConflict(for: source, in: parent) {
            prepareConflict = conflict
            return
        }
        let confirmedDestination: PrepareDestination? = mode == .prepare
            ? prepareDestination ?? .new(Batch.outputPlan(for: source, in: parent))
            : nil
        let merging: Bool = if case .update = confirmedDestination { true } else { false }
        let makeTiles = needsTileBuilder
        let verify = mode == .prepare && verifyPrepared
        let savedKey = keyFile
        let tileStorage = tileStorage
        let scan = scan
        let localizationParent = applyRussianPatch ? parent : nil
        let localArchive = russianArchive
        let assets = tileAssets

        let id = UUID()
        let signal = BatchCancellation()
        runID = id
        cancellation = signal
        status = .running(nil)

        Task { [self] in
            let result: Status
            do {
                result = try await Task.detached(priority: .userInitiated) { [weak self] () throws -> Status in
                    let activity = mode.writesToCard ? ProcessInfo.processInfo.beginActivity(
                        options: [.userInitiated, .automaticTerminationDisabled], reason: "Запись игр на накопитель"
                    ) : nil
                    defer { if let activity { ProcessInfo.processInfo.endActivity(activity) } }
                    func updateProgress(_ progress: BatchProgress) {
                        Task { @MainActor [weak self] in
                            guard let self, self.runID == id, !signal.wasRequested else { return }
                            self.status = .running(progress)
                        }
                    }
                    let batch = Batch(tool: tool, cancellation: signal)
                    try signal.check()
                    if mode == .doctor {
                        return .diagnosed(try batch.diagnose(source: source, progress: updateProgress))
                    }
                    if mode == .localize {
                        return .localized(try batch.localize(source: source, parent: localizationParent,
                                                             archive: localArchive, progress: updateProgress))
                    }
                    try Batch.validateFolders(source: source, parent: parent, mode: mode)
                    func makeBuilder() throws -> any WiiTileBuilding {
                        let key = WiiTileBuilder.locateKey(on: mode.writesToCard ? parent : nil, in: source,
                                                           saved: savedKey,
                                                           mountedVolumes: scan().filter { !$0.network }.map(\.url))
                        guard let key else { throw MissingTileKey() }
                        guard let assets else { throw BatchIssue("В приложении отсутствует генератор плиток.") }
                        return try WiiTileBuilder(keyFile: key, assets: assets, storage: tileStorage)
                    }
                    let deferredTiles = mode.writesToCard || merging
                    let builder = try makeTiles && !deferredTiles ? makeBuilder() : nil
                    let syncBuilder: (() throws -> any WiiTileBuilding)? = makeTiles && deferredTiles ? makeBuilder : nil
                    return .done(try batch.run(source: source, parent: parent, mode: mode, tileBuilder: builder,
                                               syncTileBuilder: syncBuilder, tileStorage: tileStorage, selectedGames: selectedGames,
                                               verifyPrepared: verify, prepareDestination: confirmedDestination,
                                               progress: updateProgress))
                }.value
            } catch let failure as GameDoctorFailure where !signal.wasRequested {
                result = .diagnosed(failure.report)
            } catch let prompt as CardSpacePrompt where !signal.wasRequested {
                runID = nil
                cancellation = nil
                status = .idle
                spacePrompt = prompt
                return
            } catch is MissingTileKey where !signal.wasRequested {
                runID = nil
                cancellation = nil
                status = .idle
                if selectKey() { convert(selectedGames: selectedGames, prepareDestination: prepareDestination) }
                return
            } catch is CancellationError {
                result = .cancelled
            } catch {
                result = .error(BatchIssue.explain(error))
            }
            runID = nil
            cancellation = nil
            updateOutputPlan()
            status = result
        }
    }

    func selectRussianArchive() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Выбери архив перевода Zelda64rus"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        russianArchive = file
        clearMessage()
    }

    func resetRussianArchive() {
        russianArchive = nil
        clearMessage()
    }

    func cancel() {
        guard let cancellation, !cancellation.wasRequested else { return }
        status = .cancelling
        cancellation.cancel()
    }

    private func updateOutputPlan() {
        switch mode {
        case .prepare:
            if let source, let parent {
                output = Batch.prepareConflict(for: source, in: parent)?.existing ?? Batch.outputPlan(for: source, in: parent)
            } else {
                output = nil
            }
        case .tilesOnly:
            output = source?.appendingPathComponent(tileStorage.path.joined(separator: "/"), isDirectory: true)
        case .transfer, .sync:
            output = transferParent
        case .doctor, .localize:
            output = nil
        }
    }

    private func pickFolder(title: String, start: URL?, canCreate: Bool, canChooseFiles: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = title
        panel.prompt = "Выбрать"
        panel.canChooseDirectories = true
        panel.canChooseFiles = canChooseFiles
        panel.canCreateDirectories = canCreate
        panel.allowsMultipleSelection = false
        panel.directoryURL = start.map { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() }
        return panel.runModal() == .OK ? panel.url : nil
    }
}
