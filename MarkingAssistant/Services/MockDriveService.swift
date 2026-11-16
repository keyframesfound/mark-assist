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
