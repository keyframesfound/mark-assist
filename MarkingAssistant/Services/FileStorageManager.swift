import Foundation

/// Owns the on-disk layout under `Documents/Assignments/<assignmentUUID>/`.
/// SwiftData stores only the relative paths this manager resolves.
final class FileStorageManager {
    static let shared = FileStorageManager()

    let documentsURL: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    var assignmentsRoot: URL {
        documentsURL.appendingPathComponent("Assignments", isDirectory: true)
    }

    func assignmentDirectory(_ assignmentID: UUID, create: Bool = true) -> URL {
        let url = assignmentsRoot.appendingPathComponent(assignmentID.uuidString, isDirectory: true)
        if create {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    var profileReferencesRoot: URL {
        documentsURL.appendingPathComponent("ProfileReferences", isDirectory: true)
    }

    func profileReferencesDirectory(_ profileID: UUID) -> URL {
        let url = profileReferencesRoot.appendingPathComponent(profileID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func removeProfileReferences(_ profileID: UUID) {
        let url = profileReferencesRoot.appendingPathComponent(profileID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: url)
    }

    func resolve(_ relativePath: String) -> URL {
        documentsURL.appendingPathComponent(relativePath)
    }

    func write(_ data: Data, toRelative relativePath: String) throws {
        let url = resolve(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    func removeAssignment(_ assignmentID: UUID) {
        let url = assignmentsRoot.appendingPathComponent(assignmentID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: url)
    }

    func totalSizeBytes() -> Int64 {
        Self.sizeOfTree(assignmentsRoot)
    }

    /// The same walk off the main actor. Settings shows the storage row on
    /// first layout, and enumerating and `stat`ing a term's worth of page
    /// images on the main actor was a visible hitch.
    func totalSizeBytesAsync() async -> Int64 {
        let root = assignmentsRoot
        return await Task.detached(priority: .utility) {
            Self.sizeOfTree(root)
        }.value
    }

    private static func sizeOfTree(_ root: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
