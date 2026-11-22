import Foundation
import CryptoKit

/// In-memory Google Drive stand-in for UI tests and offline demos, activated
/// by the `-mockDrive` launch argument. Mirrors the shape of
/// `GoogleDriveService.listChildren`/`downloadFile` — a small folder tree
/// seeded from the bundled sample PDFs — so the whole Add Work → import →
/// auto-mark flow runs with no Google account or network.
final class MockDriveService {
    static let shared = MockDriveService()

    struct Node {
        let id: String
        let name: String
        let isFolder: Bool
        let md5: String?
        let modifiedTime: String?
        let data: Data?
        var children: [Node] = []
    }

    private var root: Node

    private init() {
        let bundle = Bundle.main
        let studentNames = ["Chan Tai Man", "Wong Siu Ling", "Lee Ka Ho"]
        var files: [Node] = []

        for name in studentNames {
            if let url = bundle.url(forResource: name, withExtension: "pdf"),
               let data = try? Data(contentsOf: url) {
                files.append(Self.fileNode(id: "mock-file-\(name)", name: "\(name).pdf", data: data))
            }
        }
        if let url = bundle.url(forResource: "SampleBlankPaper", withExtension: "pdf"),
           let data = try? Data(contentsOf: url) {
            files.append(Self.fileNode(id: "mock-file-blank", name: "Blank Version.pdf", data: data))
        }
        if let url = bundle.url(forResource: "SampleMarkingScheme", withExtension: "pdf"),
           let data = try? Data(contentsOf: url) {
            files.append(Self.fileNode(id: "mock-file-scheme", name: "Marking Scheme.pdf", data: data))
        }

        let workFolder = Node(
            id: "mock-folder-work",
            name: "S.4 Physics HW",
            isFolder: true,
            md5: nil,
            modifiedTime: "2026-11-14T08:00:00.000Z",
            data: nil,
            children: files
        )
        root = Node(
            id: "root",
            name: "My Drive",
            isFolder: true,
            md5: nil,
            modifiedTime: nil,
            data: nil,
            children: [workFolder]
        )
    }

    private static func fileNode(id: String, name: String, data: Data) -> Node {
        let digest = Insecure.MD5.hash(data: data)
        let md5 = digest.map { String(format: "%02x", $0) }.joined()
        return Node(
            id: id,
            name: name,
            isFolder: false,
            md5: md5,
            modifiedTime: "2026-11-14T08:00:00.000Z",
            data: data
        )
    }

    func listChildren(of folderID: String, mimeType: String?, query: String?) -> [Node] {
        let folder = node(for: folderID) ?? root
        let loweredQuery = query?.lowercased()
        return folder.children.filter { child in
            if let mimeType, child.isFolder != (mimeType == "application/vnd.google-apps.folder") {
                return false
            }
            if let loweredQuery, !child.name.lowercased().contains(loweredQuery) {
                return false
            }
            return true
        }
    }

    func downloadFile(id: String) throws -> Data {
        guard let node = node(for: id), let data = node.data else {
            throw GoogleDriveService.DriveError.api(status: 404)
        }
        return data
    }

    // MARK: Writes (auto-sync of marked PDFs)

    private var nextID = 0

    func createFolder(named name: String, in parentID: String) -> String {
        nextID += 1
        let id = "mock-folder-\(nextID)"
        attach(
            Node(id: id, name: name, isFolder: true, md5: nil, modifiedTime: nil, data: nil),
            to: parentID
        )
        return id
    }

    func upload(data: Data, name: String, mimeType: String, to parentID: String, replaceFileID: String?) -> String {
        if let replaceFileID, let existing = node(for: replaceFileID) {
            replace(existing.id, with: Self.fileNode(id: existing.id, name: name, data: data))
            return existing.id
        }
        nextID += 1
        let id = "mock-file-upload-\(nextID)"
        attach(Self.fileNode(id: id, name: name, data: data), to: parentID)
        return id
    }

    private func attach(_ child: Node, to parentID: String) {
        root = Self.attaching(child, to: parentID, in: root)
    }

    private static func attaching(_ child: Node, to parentID: String, in node: Node) -> Node {
        var copy = node
        if node.id == parentID {
            copy.children.append(child)
            return copy
        }
        copy.children = node.children.map { attaching(child, to: parentID, in: $0) }
        return copy
    }

    private func replace(_ id: String, with replacement: Node) {
        root = Self.replacing(id, with: replacement, in: root)
    }

    private static func replacing(_ id: String, with replacement: Node, in node: Node) -> Node {
        var copy = node
        if node.id == id {
            var updated = replacement
            updated.children = node.children
            return updated
        }
        copy.children = node.children.map { replacing(id, with: replacement, in: $0) }
        return copy
    }

    /// The mock tree's folder path, matching `folderPath(to:)` on the real
    /// service: drive root first, the folder itself last.
    func folderPath(to folderID: String) -> [GoogleDriveService.DriveFolderPath] {
        var trail: [Node] = []
        func walk(_ node: Node, _ stack: [Node]) -> Bool {
            let path = stack + [node]
            if node.id == folderID {
                trail = path
                return true
            }
            for child in node.children where walk(child, path) {
                return true
            }
            return false
        }
        _ = walk(root, [])
        let hops = trail.map {
            GoogleDriveService.DriveFolderPath(id: $0.id, name: $0.name)
        }
        // The mock root is already "My Drive"; don't repeat it.
        return hops.first?.id == "root"
            ? hops
            : [GoogleDriveService.DriveFolderPath(id: "root", name: "My Drive")] + hops
    }

    /// Drive-wide name search over the mock tree, matching
    /// `GoogleDriveService.searchPDFs(named:)`.
    func searchPDFs(named query: String) throws -> [GoogleDriveService.DriveFile] {
        let needle = query.lowercased()
        var hits: [Node] = []
        func walk(_ node: Node) {
            if !node.isFolder, node.name.lowercased().contains(needle) {
                hits.append(node)
            }
            for child in node.children { walk(child) }
        }
        walk(root)
        return hits.map {
            GoogleDriveService.DriveFile(
                id: $0.id,
                name: $0.name,
                mimeType: "application/pdf",
                md5Checksum: $0.md5,
                modifiedTime: $0.modifiedTime
            )
        }
    }

    /// One file's metadata, matching `GoogleDriveService.file(id:)`.
    func file(id: String) throws -> GoogleDriveService.DriveFile {
        guard let node = node(for: id), !node.isFolder else {
            throw GoogleDriveService.DriveError.notLinked
        }
        return GoogleDriveService.DriveFile(
            id: node.id,
            name: node.name,
            mimeType: "application/pdf",
            md5Checksum: node.md5,
            modifiedTime: node.modifiedTime
        )
    }

    private func node(for id: String) -> Node? {
        find(id, in: root)
    }

    private func find(_ id: String, in node: Node) -> Node? {
        if node.id == id { return node }
        for child in node.children {
            if let hit = find(id, in: child) { return hit }
        }
        return nil
    }
}

extension MockDriveService.Node {
    var asDriveFile: GoogleDriveService.DriveFile {
        GoogleDriveService.DriveFile(
            id: id,
            name: name,
            mimeType: isFolder ? "application/vnd.google-apps.folder" : "application/pdf",
            md5Checksum: md5,
            modifiedTime: modifiedTime
        )
    }
}
