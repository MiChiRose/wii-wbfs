import AppKit
import UniformTypeIdentifiers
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
        let bus = (info[kDADiskDescriptionDeviceProtocolKey as String] as? String)?.lowercased()
        guard sd || bus == "usb" else { return nil }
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
            .volumeNameKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsLocalKey,
            .volumeAvailableCapacityKey, .volumeIsReadOnlyKey
        ]
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []
        var seen = Set<String>()
        return volumes.compactMap { url -> MountedDrive? in
            let values = try? url.resourceValues(forKeys: keys)
            guard url.path != "/",
                  values?.volumeIsInternal != true || values?.volumeIsRemovable == true,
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

    private static let desktopLibrary = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Nintendo wii games WBFS", isDirectory: true)
    @Published private(set) var libraryRoot: URL
    @Published private(set) var libraryAvailable = true
    private var libraryBookmark: Data?
    private var usesDefaultLibrary: Bool { preferences.string(forKey: "gamesLibraryPath") == nil }
    var libraryOfflineMessage: String { "Подключи диск с библиотекой или выбери другую папку.\n" + libraryRoot.path }

    private func restoreLibrary() {
        guard let savedPath = preferences.string(forKey: "gamesLibraryPath") else { return }
        var stale = false
        let resolved = libraryBookmark.flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting],
                     relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        let root = resolved ?? URL(fileURLWithPath: savedPath, isDirectory: true)
        let expected = preferences.string(forKey: "gamesLibraryVolume")
        var dir: ObjCBool = false
        let online = (resolved != nil || libraryBookmark == nil || expected != nil)
            && FileManager.default.fileExists(atPath: root.path, isDirectory: &dir) && dir.boolValue
            && (expected == nil || (try? root.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == expected)
        if root != libraryRoot { libraryRoot = root }
        if online != libraryAvailable { libraryAvailable = online }
        if online, resolved != nil, stale || savedPath != root.path { rememberLibrary(root) }
    }

    private func rememberLibrary(_ root: URL) {
        libraryBookmark = try? root.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        preferences.set(libraryBookmark, forKey: "gamesLibraryBookmark")
        preferences.set(root.path, forKey: "gamesLibraryPath")
        preferences.set(try? root.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString, forKey: "gamesLibraryVolume")
    }

    static func preparedRoot(_ folder: URL) -> URL? {
        func hasLayout(_ url: URL) -> Bool {
            ["games", "wbfs"].contains { name in
                var dir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &dir) && dir.boolValue
            }
        }
        if hasLayout(folder) { return folder }
        let parent = folder.deletingLastPathComponent()
        if ["games", "wbfs"].contains(folder.lastPathComponent.lowercased()), hasLayout(parent) { return parent }
        return nil
    }

    func selectLibraryFolder() {
        guard !busy, let folder = pickFolder(title: "Выбери библиотеку с папкой games или wbfs",
                                             start: libraryRoot, canCreate: false) else { return }
        guard let root = Self.preparedRoot(folder) else {
            status = .error("Выбери готовую папку с games или wbfs. Для отдельных образов нажми «Добавить в библиотеку…».")
            return
        }
        openLibrary(root)
    }

    private func openLibrary(_ root: URL) {
        rememberLibrary(root)
        libraryRoot = root
        libraryAvailable = true
        showingLibrary = true
        libraryRevision += 1
        clearMessage()
        refreshDrives()
    }

    func checkLibrary() {
        guard !busy, libraryAvailable else { return }
        mode = .doctor
        setSource(libraryRoot)
        showingLibrary = false
        convert()
    }

    @Published var showingLibrary = true
    @Published var libraryRevision = 0

    func installLibraryGame(_ files: [URL], on drive: MountedDrive) {
        guard !busy, !files.isEmpty, cards.contains(where: { $0.cardID == drive.cardID }) else { return }
        focusCard(drive)
        importFiles = files
        importingToCard = true
        syncTiles = true
    }

    @MainActor
    private static func askToCopySave(_ offer: SaveOffer) throws -> SaveSource? {
        let alert = NSAlert()
        alert.messageText = "Перенести сохранение «" + offer.title + "»?"
        let file = offer.candidates[0].file.lastPathComponent
        let destination = offer.destination.lastPathComponent
        let source = offer.candidates.count == 1 ? " с «" + offer.candidates[0].root.lastPathComponent + "»" : ""
        alert.informativeText = "Скопировать " + file + source + " на «" + destination + "», чтобы продолжить игру с того же места?"
            + (offer.conflict ? "\n\nНа «" + destination + "» уже есть другая виртуальная карта. При замене её копия останется в папке saves с расширением .bak." : "")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 28))
        if offer.candidates.count > 1 {
            picker.addItems(withTitles: offer.candidates.map { $0.root.path })
            alert.accessoryView = picker
        }
        alert.addButton(withTitle: offer.conflict ? "Оставить имеющееся" : "Скопировать сохранение")
        alert.addButton(withTitle: offer.conflict ? "Сохранить копию и заменить" : "Только игру")
        alert.addButton(withTitle: "Отменить перенос")
        let answer = alert.runModal()
        if answer == .alertThirdButtonReturn { throw CancellationError() }
        let copy = offer.conflict ? answer == .alertSecondButtonReturn : answer == .alertFirstButtonReturn
        return copy ? offer.candidates[max(0, picker.indexOfSelectedItem)] : nil
    }

    func selectLibraryFiles() {
        guard !busy, libraryAvailable else { return }
        let panel = NSOpenPanel()
        panel.title = "Добавить в библиотеку"
        panel.message = "Выбери образы RVZ, WBFS или ISO. Папка библиотеки: \(libraryRoot.path)"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ["rvz", "wbfs", "iso"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, !panel.urls.isEmpty, let tool else { return }
        let images = panel.urls, root = libraryRoot, signal = BatchCancellation()
        let createLibrary = usesDefaultLibrary
        let id = UUID()
        cancellation = signal
        runID = id
        status = .running(nil)
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    if createLibrary { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
                    return try Batch(tool: tool, cancellation: signal).run(source: images[0].deletingLastPathComponent(),
                            parent: root, verifyPrepared: true, inputImages: images) { progress in
                        DispatchQueue.main.async {
                            guard self.runID == id, !signal.wasRequested else { return }
                            self.status = .running(progress)
                        }
                    }
                }.value
                status = .done(result)
            } catch is CancellationError { status = .cancelled }
            catch { status = .error(BatchIssue.explain(error)) }
            runID = nil
            cancellation = nil
            libraryRevision += 1
        }
    }

    @Published var mode: BatchMode = .prepare {
        didSet {
            if oldValue != mode {
                importingToCard = false
                if mode == .prepare, let source, Self.preparedRoot(source) != nil { self.source = nil }
            }
            updateOutputPlan()
            clearMessage()
        }
    }
    @Published var cardWorking = false
    @Published var discRequest: DiscRequest?
    @Published private(set) var activeCardID: String?
    @Published private(set) var importingToCard = false
    @Published private(set) var importFiles: [URL] = []
    private var operationSource: URL? {
        if mode == .sync, importingToCard, let first = importFiles.first {
            return first.deletingLastPathComponent()
        }
        return source
    }
    var cards: [MountedDrive] {
        drives.filter { drive in
            drive.cardID != nil && (usesDefaultLibrary || !libraryRoot.standardizedFileURL.pathComponents.starts(with: drive.url.standardizedFileURL.pathComponents))
        }
    }
    var activeCard: MountedDrive? { cards.first { $0.cardID == activeCardID } }

    func chooseLibraryDrive(_ id: String) {
        guard !busy, cards.contains(where: { $0.cardID == id }) else { return }
        activeCardID = id
    }

    func focusCard(_ drive: MountedDrive) {
        guard !busy, cards.contains(drive) else { return }
        activeCardID = drive.cardID
        importingToCard = false
        showingLibrary = false
        mode = .sync
        setParent(drive.url)
    }

    func startCardImport(_ drive: MountedDrive) {
        guard !busy, activeCard?.cardID == drive.cardID else { return }
        let panel = NSOpenPanel()
        panel.title = "Добавить игры"
        panel.message = "Выбери файлы RVZ, WBFS или ISO с помощью ⌘ или Shift. Можно также выбрать одну папку целиком."
        panel.prompt = "Добавить"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ["rvz", "wbfs", "iso"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, !panel.urls.isEmpty,
              activeCard?.cardID == drive.cardID else { return }
        let picked = panel.urls
        if picked.contains(where: { $0.hasDirectoryPath }) {
            guard picked.count == 1 else {
                let alert = NSAlert()
                alert.messageText = "Выбери несколько файлов игр или одну папку целиком."
                alert.runModal()
                return
            }
            setSource(picked[0])
        } else {
            importFiles = picked
        }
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
        libraryRoot = Self.desktopLibrary
        libraryBookmark = preferences.data(forKey: "gamesLibraryBookmark")
        self.tool = tool
        self.tileAssets = tileAssets
        self.scan = scan
        verifyPrepared = preferences.object(forKey: "verifyPreparedGames") as? Bool ?? true
        createTiles = preferences.object(forKey: "createWiiTiles") as? Bool ?? true
        tileStorage = preferences.string(forKey: "wiiTileStorage").flatMap(WiiTileStorage.init(rawValue:)) ?? .sd
        keyFile = preferences.string(forKey: "wiiKeyFilePath").map { URL(fileURLWithPath: $0) }
        restoreLibrary()
    }

    var busy: Bool { runID != nil || cardWorking }
    var hasKeyFile: Bool {
        WiiTileBuilder.locateKey(on: mode.writesToCard ? transferParent : nil, in: operationSource, saved: keyFile,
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

    var canConvert: Bool { operationSource != nil && destination != nil && !busy }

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
            let removedDestination = transferParent.flatMap { destination in
                cards.first { $0.url.standardizedFileURL == destination.standardizedFileURL }
            }.map { previous in !found.contains { $0.cardID == previous.cardID } } ?? false
            restoreLibrary()
            drives = found
            if removedDestination {
                transferParent = nil
                spacePrompt = nil
                if mode.writesToCard, runID != nil { cancel() }
            }
            if activeCard == nil {
                activeCardID = cards.first?.cardID
                importingToCard = false
                if mode == .sync {
                    if runID != nil { cancel() }
                    if let card = activeCard { setParent(card.url) }
                    else { mode = .prepare }
                }
            }
            if mode == .transfer, cards.isEmpty {
                spacePrompt = nil
                if runID != nil { cancel() }
                mode = .prepare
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
        showingLibrary = false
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
        if mode == .prepare, let root = Self.preparedRoot(selected) {
            source = nil
            output = nil
            openLibrary(root)
            return
        }
        importFiles = []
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
        guard !busy, let source = operationSource, let parent = destination else { return }
        let images = mode == .sync && importingToCard && !importFiles.isEmpty ? importFiles : nil
        let paths = (images ?? [source]).map { $0.resolvingSymlinksInPath().path }
        let otherRoots = cards.map(\.url).filter { $0.standardizedFileURL != parent.standardizedFileURL }
        let sourceRoots = otherRoots.filter { root in
            paths.contains { $0 == root.path || $0.hasPrefix(root.path + "/") }
        }
        let saveTransfer = GameCubeSaveTransfer(roots: sourceRoots.isEmpty ? otherRoots : sourceRoots) { offer in
            try DispatchQueue.main.sync { try Self.askToCopySave(offer) }
        }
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
        let library = libraryRoot
        let keepInLibrary = mode == .sync && importingToCard
        if keepInLibrary && !libraryAvailable { status = .error(libraryOfflineMessage); return }
        let createLibrary = usesDefaultLibrary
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
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.runID == id, !signal.wasRequested else { return }
                            self.status = .running(progress)
                        }
                    }
                    let batch = Batch(tool: tool, cancellation: signal, saveTransfer: saveTransfer)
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
                    let copyImages = try keepInLibrary
                        ? batch.storeCardImport(in: library, source: source, images: images, createLibrary: createLibrary, progress: updateProgress)
                        : images
                    return .done(try batch.run(source: source, parent: parent, mode: mode, tileBuilder: builder,
                                               syncTileBuilder: syncBuilder, tileStorage: tileStorage, selectedGames: selectedGames,
                                               verifyPrepared: verify, prepareDestination: confirmedDestination, inputImages: copyImages,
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
