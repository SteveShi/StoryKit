import Foundation

/// Lightweight native macOS World & Settlement Library stored in
/// `~/Library/Application Support/StoryKit/Library/index.json` (replaces browser IndexedDB).
@MainActor
public final class NativeLibraryStore {
    public private(set) var entries: [LibraryEntry] = []
    public let directoryURL: URL
    private let fileURL: URL

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = appSupport.appendingPathComponent("StoryKit/Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.directoryURL = dir
        self.fileURL = dir.appendingPathComponent("index.json")
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([LibraryEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded.sorted { $0.savedAt > $1.savedAt }
    }

    public func saveEntry(title: String, seed: String, module: String, style: String, document: StoryKitProjectDocument) {
        let entry = LibraryEntry(
            id: UUID().uuidString,
            title: title,
            seed: seed,
            module: module,
            style: style,
            savedAt: Date(),
            document: document
        )
        entries.insert(entry, at: 0)
        if entries.count > 64 {
            entries = Array(entries.prefix(64))
        }
        persist()
    }

    public func delete(id: String) {
        entries.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
