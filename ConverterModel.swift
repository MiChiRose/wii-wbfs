import AppKit
import Combine
import Foundation

struct MountedDrive: Identifiable, Equatable, Sendable {
    let url: URL
    let name: String
    let freeBytes: Int?
    let readOnly: Bool
    let network: Bool

    var id: String { url.path }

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
            return MountedDrive(url: url, name: values?.volumeName ?? url.lastPathComponent,
                                freeBytes: values?.volumeAvailableCapacity,
                                readOnly: values?.volumeIsReadOnly == true,
                                network: values?.volumeIsLocal == false)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@MainActor
final class ConverterModel: ObservableObject {
    enum Status {
        case idle
        case running(BatchProgress?)
        case cancelling
        case cancelled
        case done(BatchResult)
        case error(String)
    }

    @Published private(set) var source: URL?
    @Published private(set) var parent: URL?
    @Published private(set) var output: URL?
    @Published private(set) var status: Status = .idle
    @Published private(set) var keyFile: URL?
    @Published private(set) var drives: [MountedDrive] = []
    @Published private(set) var driveScanInProgress = false
    @Published private(set) var hasScannedDrives = false
    @Published private(set) var customDestination = false
    @Published var createTiles: Bool {
        didSet {
            preferences.set(createTiles, forKey: "createWiiTiles")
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
        createTiles = preferences.object(forKey: "createWiiTiles") as? Bool ?? true
        keyFile = preferences.string(forKey: "wiiKeyFilePath").map { URL(fileURLWithPath: $0) }
    }

    var busy: Bool { runID != nil }
    var hasKeyFile: Bool { keyFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    var canConvert: Bool { source != nil && parent != nil && !busy }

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
            title: "Выбери папку с играми", start: location ?? source, canCreate: false
        ) else { return }
        setSource(selected)
    }

    func selectParent(startingAt location: URL? = nil) {
        guard !busy, let selected = pickFolder(
            title: "Выбери, куда сохранить копию", start: location ?? parent, canCreate: true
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
        parent = selected
        customDestination = true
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
        if !busy { status = .idle }
    }

    func selectKey() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Выбери keys.bin"
        panel.message = "Файл keys.bin лежит рядом с nand.bin в резервной копии BootMii."
        panel.prompt = "Выбрать"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = keyFile?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do {
            _ = try WiiTileBuilder.readSharedKey(file)
            preferences.set(file.path, forKey: "wiiKeyFilePath")
            keyFile = file
            clearMessage()
        } catch {
            status = .error(BatchIssue.explain(error))
        }
    }

    func convert() {
        guard !busy, let source, let parent else { return }
        clearMessage()
        guard let tool else {
            status = .error("В приложении отсутствует конвертер Wiimms ISO Tools.")
            return
        }
        if createTiles && !hasKeyFile {
            selectKey()
            guard hasKeyFile else { return }
        }
        let selectedKey = createTiles ? keyFile : nil
        let assets = tileAssets
        if selectedKey != nil && assets == nil {
            status = .error("В приложении отсутствует генератор плиток.")
            return
        }

        let id = UUID()
        let signal = BatchCancellation()
        runID = id
        cancellation = signal
        status = .running(nil)

        Task { [self] in
            let result: Status
            do {
                let batchResult = try await Task.detached(priority: .userInitiated) { [weak self] in
                    try Batch.validateFolders(source: source, parent: parent)
                    try signal.check()
                    let builder: WiiTileBuilder?
                    if let selectedKey, let assets {
                        builder = try WiiTileBuilder(keyFile: selectedKey, assets: assets)
                    } else {
                        builder = nil
                    }
                    return try Batch(tool: tool, cancellation: signal)
                        .run(source: source, parent: parent, tileBuilder: builder) { progress in
                            Task { @MainActor [weak self] in
                                guard let self, self.runID == id, !signal.wasRequested else { return }
                                self.status = .running(progress)
                            }
                        }
                }.value
                result = .done(batchResult)
            } catch is CancellationError {
                result = .cancelled
            } catch {
                result = signal.wasRequested ? .cancelled : .error(BatchIssue.explain(error))
            }
            runID = nil
            cancellation = nil
            updateOutputPlan()
            status = result
        }
    }

    func cancel() {
        guard let cancellation, !cancellation.wasRequested else { return }
        status = .cancelling
        cancellation.cancel()
    }

    private func updateOutputPlan() {
        if let source, let parent {
            output = Batch.outputPlan(for: source, in: parent)
        } else {
            output = nil
        }
    }

    private func pickFolder(title: String, start: URL?, canCreate: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = title
        panel.prompt = "Выбрать"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = canCreate
        panel.allowsMultipleSelection = false
        panel.directoryURL = start
        return panel.runModal() == .OK ? panel.url : nil
    }
}
