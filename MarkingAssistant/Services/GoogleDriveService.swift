import Foundation
import SwiftData
import UIKit

/// Google Drive REST v3 client: folder browsing, student-PDF sync, and
/// marked-PDF write-back (plan §5.1 + §5.4).
final class GoogleDriveService {
    static let shared = GoogleDriveService()
    private let apiBase = "https://www.googleapis.com/drive/v3"
    /// Writes go through Drive's upload host. The metadata host treats the
    /// body as JSON, which is why a multipart upload there was answered with
    /// "Invalid JSON payload received. Unable to parse number" at the first
    /// `--` of the boundary.
    private let uploadBase = "https://www.googleapis.com/upload/drive/v3"

    /// One in-flight Marked/ resolution per work folder, plus the lock that
    /// guards it. Concurrent uploads must not each create a folder.
    private let markedFolderLock = NSLock()
    private var markedFolderResolutions: [String: Task<String, Error>] = [:]

    private let decoder = JSONDecoder()
    private let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    // MARK: - Models

    struct DriveFile: Codable, Hashable {
        let id: String
        let name: String
        let mimeType: String?
        let md5Checksum: String?
        let modifiedTime: String?
    }

    struct FileListResponse: Codable {
        let files: [DriveFile]
        let nextPageToken: String?
    }

    // MARK: - Requests

    /// `-mockDrive` launch arg — or the no-account demo — routes
    /// listing/downloads to the in-memory stand-in so the app runs without a
    /// Google account or a network.
    private var isMockDrive: Bool {
        DemoMode.isActive || ProcessInfo.processInfo.arguments.contains("-mockDrive")
    }

    private func authorizedRequest(
        _ path: String,
        method: String = "GET",
        query: [String: String] = [:],
        body: Data? = nil,
        contentType: String? = nil,
        upload: Bool = false
    ) async throws -> URLRequest {
        let token = try await AuthService.shared.accessToken()
        var components = URLComponents(string: (upload ? uploadBase : apiBase) + path)!
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        request.httpBody = body
        request.timeoutInterval = 60
        return request
    }

    /// Google's own explanation of a failed request, so the teacher sees
    /// "insufficient permissions" rather than a bare status code.
    private func apiError(_ data: Data, _ response: URLResponse) -> DriveError {
        struct APIError: Decodable {
            struct Inner: Decodable { let message: String? }
            let error: Inner
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        let message = (try? decoder.decode(APIError.self, from: data))?.error.message
        return .apiMessage(status: status, message: message)
    }

    func listChildren(of folderID: String, mimeType: String? = nil, query: String? = nil) async throws -> [DriveFile] {
        if isMockDrive {
            return MockDriveService.shared.listChildren(of: folderID, mimeType: mimeType, query: query)
                .map(\.asDriveFile)
        }
        var clauses = ["'\(folderID)' in parents", "trashed = false"]
        if let mimeType {
            clauses.append("mimeType = '\(mimeType)'")
        }
        if let query {
            clauses.append("name contains '\(query)'")
        }
        let q = clauses.joined(separator: " and ")
        var all: [DriveFile] = []
        var pageToken: String?
        repeat {
            var queryItems: [String: String] = [
                "q": q,
                "fields": "nextPageToken, files(id, name, mimeType, md5Checksum, modifiedTime)",
                "pageSize": "100",
                "orderBy": "name_natural",
                // Folders in a Shared drive are invisible without these.
                "supportsAllDrives": "true",
                "includeItemsFromAllDrives": "true",
            ]
            if let pageToken {
                queryItems["pageToken"] = pageToken
            }
            let request = try await authorizedRequest("/files", query: queryItems)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw DriveError.api(status: (response as? HTTPURLResponse)?.statusCode ?? -1)
            }
            let decoded = try decoder.decode(FileListResponse.self, from: data)
            all.append(contentsOf: decoded.files)
            pageToken = decoded.nextPageToken
        } while pageToken != nil
        return all
    }

    /// One folder in a Drive path, for the picker's breadcrumb.
    struct DriveFolderPath: Hashable {
        let id: String
        let name: String
    }

    private struct FileMeta: Decodable {
        let id: String
        let name: String
        let parents: [String]?
    }

    /// The folder path from My Drive down to `folderID`.
    ///
    /// The picker used to open inside the work folder with no way out of it,
    /// so a scheme or blank paper filed anywhere else could only be reached by
    /// search. Resolving the real path lets the teacher climb out and walk
    /// into any other folder on the Drive.
    func folderPath(to folderID: String) async throws -> [DriveFolderPath] {
        let myDrive = DriveFolderPath(id: "root", name: "My Drive")
        guard folderID != "root", !folderID.isEmpty else { return [myDrive] }
        if isMockDrive {
            return MockDriveService.shared.folderPath(to: folderID)
        }
        var hops: [DriveFolderPath] = []
        var cursor: String? = folderID
        var seen = Set<String>()
        var reachedRoot = false
        while let current = cursor,
              current != "root",
              !seen.contains(current),
              hops.count < 25 {
            seen.insert(current)
            let request = try await authorizedRequest(
                "/files/\(current)",
                query: ["fields": "id,name,parents", "supportsAllDrives": "true"]
            )
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw apiError(data, response)
            }
            let meta = try decoder.decode(FileMeta.self, from: data)
            hops.append(DriveFolderPath(id: meta.id, name: meta.name))
            // A parentless folder IS a drive root, and My Drive already has a
            // name of its own — prepending another produced
            // "My Drive › My Drive › folder".
            if meta.parents?.isEmpty ?? true {
                reachedRoot = true
                break
            }
            cursor = meta.parents?.first
        }
        let chain = Array(hops.reversed())
        return reachedRoot ? chain : [myDrive] + chain
    }

    /// One file's metadata, wherever it lives. Sync uses this for the master
    /// documents: the scheme no longer has to sit inside the work folder to be
    /// noticed when it changes.
    func file(id: String) async throws -> DriveFile {
        if isMockDrive {
            return try MockDriveService.shared.file(id: id)
        }
        let request = try await authorizedRequest(
            "/files/\(id)",
            query: [
                "fields": "id,name,mimeType,md5Checksum,modifiedTime",
                "supportsAllDrives": "true",
            ]
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw apiError(data, response)
        }
        return try decoder.decode(DriveFile.self, from: data)
    }

    /// Drive-wide PDF search. The scheme and the blank paper do not have to
    /// live in the class's work folder, so the picker searches all of Drive
    /// rather than one folder's children.
    func searchPDFs(named query: String) async throws -> [DriveFile] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if isMockDrive {
            return try MockDriveService.shared.searchPDFs(named: trimmed)
        }
        let escaped = trimmed
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        let request = try await authorizedRequest(
            "/files",
            query: [
                "q": "name contains '\(escaped)' and trashed = false and mimeType = 'application/pdf'",
                "fields": "files(id,name,mimeType,md5Checksum,modifiedTime)",
                "pageSize": "50",
                "orderBy": "modifiedTime desc",
                "supportsAllDrives": "true",
                "includeItemsFromAllDrives": "true",
                "corpora": "allDrives",
            ]
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw apiError(data, response)
        }
        return try decoder.decode(FileListResponse.self, from: data).files
    }

    func downloadFile(id: String) async throws -> Data {
        if isMockDrive {
            return try MockDriveService.shared.downloadFile(id: id)
        }
        let request = try await authorizedRequest(
            "/files/\(id)",
            query: ["alt": "media", "supportsAllDrives": "true"]
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw apiError(data, response)
        }
        return data
    }

    func createFolder(named name: String, in parentID: String) async throws -> String {
        if isMockDrive {
            return MockDriveService.shared.createFolder(named: name, in: parentID)
        }
        let body: [String: Any] = [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder",
            "parents": [parentID],
        ]
        let request = try await authorizedRequest(
            "/files",
            method: "POST",
            query: ["supportsAllDrives": "true", "fields": "id"],
            body: try JSONSerialization.data(withJSONObject: body),
            contentType: "application/json"
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveError.api(status: -1)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw apiError(data, response)
        }
        struct Created: Decodable { let id: String }
        return try decoder.decode(Created.self, from: data).id
    }

    /// Upload (create or update) a file's contents in a folder.
    @discardableResult
    func upload(data: Data, name: String, mimeType: String, to parentID: String, replaceFileID: String?) async throws -> String {
        if isMockDrive {
            return MockDriveService.shared.upload(
                data: data,
                name: name,
                mimeType: mimeType,
                to: parentID,
                replaceFileID: replaceFileID
            )
        }
        if let replaceFileID {
            let request = try await authorizedRequest(
                "/files/\(replaceFileID)",
                method: "PATCH",
                query: [
                    "uploadType": "media",
                    "supportsAllDrives": "true",
                    "fields": "id",
                ],
                body: data,
                contentType: mimeType,
                upload: true
            )
            let (responseData, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw DriveError.api(status: -1)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw apiError(responseData, response)
            }
            return replaceFileID
        }
        // Multipart upload.
        let boundary = "markassist-\(UUID().uuidString)"
        var body = Data()
        let metadata: [String: Any] = [
            "name": name,
            "parents": [parentID],
            "mimeType": mimeType,
        ]
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(try JSONSerialization.data(withJSONObject: metadata))
        body.append("\r\n--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        let request = try await authorizedRequest(
            "/files",
            method: "POST",
            query: [
                "uploadType": "multipart",
                "supportsAllDrives": "true",
                "fields": "id",
            ],
            body: body,
            contentType: "multipart/related; boundary=\(boundary)",
            upload: true
        )
        let (responseData, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveError.api(status: -1)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw apiError(responseData, response)
        }
        struct Uploaded: Decodable { let id: String }
        return try decoder.decode(Uploaded.self, from: responseData).id
    }

    // MARK: - Student sync (plan §5.1)

    struct SyncSummary {
        var downloaded = 0
        var updated = 0
        var unchanged = 0
        var failed = 0
    }

    /// Syncs the linked Drive folder into the assignment. Runs rasterisation
    /// + OCR per new/changed paper and queues them for marking.
    ///
    /// `progress` counts the student papers this pass has finished, so the
    /// screen can show a real download bar instead of a spinner.
    @MainActor
    func syncSubmissions(
        for assignment: Assignment,
        in context: ModelContext,
        progress: (@MainActor (Int, Int) -> Void)? = nil
    ) async throws -> SyncSummary {
        guard let folderID = assignment.driveSubmissionsFolderId else {
            throw DriveError.notLinked
        }
        var summary = SyncSummary()
        let files = try await listChildren(of: folderID, mimeType: "application/pdf")
        ImportLog.write("drive sync: \(files.count) file(s) in folder")

        // Master documents never count towards the papers being downloaded.
        let studentFiles = files.filter { file in
            let lowered = file.name.lowercased()
            return file.id != assignment.blankPaperDriveFileId
                && file.id != assignment.schemeDriveFileId
                && !lowered.contains("blank")
                && !lowered.contains("marking_scheme")
        }
        var finished = 0
        progress?(0, studentFiles.count)

        for file in files {
            // Master-doc exclusion (plan §5.1).
            let lowered = file.name.lowercased()
            if file.id == assignment.blankPaperDriveFileId
                || file.id == assignment.schemeDriveFileId
                || lowered.contains("blank")
                || lowered.contains("marking_scheme") {
                continue
            }
            defer {
                finished += 1
                progress?(finished, studentFiles.count)
            }

            let studentName = (file.name as NSString).deletingPathExtension
            guard !studentName.isEmpty else { continue }

            if let existing = assignment.submissions.first(where: { $0.driveFileId == file.id }) {
                // Unchanged checksum → skip (plan: dedupe via md5Checksum).
                if existing.driveMd5Checksum == file.md5Checksum {
                    summary.unchanged += 1
                    continue
                }
                // Changed → re-download and re-queue.
                do {
                    ImportLog.write("downloading \(file.name)…")
                    let data = try await downloadFile(id: file.id)
                    ImportLog.write("downloaded \(file.name): \(data.count) bytes")
                    try await storeSubmissionData(data, for: existing, driveFile: file, assignment: assignment, isUpdate: true)
                    summary.updated += 1
                } catch {
                    ImportLog.write("update failed \(file.name): \(error)")
                    existing.status = .failed
                    existing.errorMessage = error.localizedDescription
                    summary.failed += 1
                }
            } else {
                let submission = Submission(
                    studentName: studentName,
                    originalFilename: file.name,
                    localPdfRelativePath: "",
                    status: .queued
                )
                submission.driveFileId = file.id
                submission.assignment = assignment
                assignment.submissions.append(submission)
                context.insert(submission)
                do {
                    ImportLog.write("downloading \(file.name)…")
                    let data = try await downloadFile(id: file.id)
                    ImportLog.write("downloaded \(file.name): \(data.count) bytes")
                    try await storeSubmissionData(data, for: submission, driveFile: file, assignment: assignment, isUpdate: false)
                    summary.downloaded += 1
                } catch {
                    ImportLog.write("download failed \(file.name): \(error)")
                    submission.status = .failed
                    submission.errorMessage = error.localizedDescription
                    summary.failed += 1
                }
            }
        }

        assignment.lastSyncedAt = Date()
        return summary
    }

    /// Stores a downloaded PDF: write file, rasterise pages, create page
    /// records, run OCR, and queue the submission.
    @MainActor
    private func storeSubmissionData(
        _ data: Data,
        for submission: Submission,
        driveFile: DriveFile,
        assignment: Assignment,
        isUpdate: Bool
    ) async throws {
        let dir = FileStorageManager.shared.assignmentDirectory(assignment.id)
            .appendingPathComponent("submissions/\(submission.id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let pdfURL = dir.appendingPathComponent("original.pdf")
        try data.write(to: pdfURL, options: .atomic)
        submission.localPdfRelativePath = "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/original.pdf"
        submission.driveMd5Checksum = driveFile.md5Checksum
        if let modified = driveFile.modifiedTime, let date = isoFormatter.date(from: modified) {
            submission.driveModifiedTime = date
        }

        // Replace page records.
        for page in submission.pages {
            submission.pages.removeAll { $0.id == page.id }
        }
        // One page at a time: render, store, record, release. A class import
        // no longer holds every page image in memory.
        //
        // Rendering used to run on the main actor, which froze the import
        // screen for minutes on a full class and starved the rubric read that
        // is meant to run beside it. JPEG + disk work happens off the main
        // actor; only creating the page records comes back here.
        struct RenderedPage: Sendable {
            let index: Int
            let relative: String
            let width: Double
            let height: Double
        }
        let pageCount = PDFProcessingService.shared.pageCount(of: pdfURL)
        let assignmentID = assignment.id.uuidString
        let submissionID = submission.id.uuidString
        let rendered = await Task.detached(priority: .utility) { () -> [RenderedPage] in
            var made: [RenderedPage] = []
            for index in 0..<pageCount {
                guard let image = PDFProcessingService.shared.rasterizePage(
                    of: pdfURL,
                    index: index,
                    longEdge: PDFProcessingService.storedLongEdge
                ) else { continue }
                let relative = "Assignments/\(assignmentID)/submissions/\(submissionID)/page_\(index).jpg"
                do {
                    try PDFProcessingService.shared.saveJPEG(image, toRelative: relative)
                } catch {
                    continue
                }
                made.append(RenderedPage(
                    index: index,
                    relative: relative,
                    width: Double(image.size.width),
                    height: Double(image.size.height)
                ))
            }
            return made
        }.value
        for item in rendered {
            let page = SubmissionPage(
                pageIndex: item.index,
                imageRelativePath: item.relative,
                width: item.width,
                height: item.height
            )
            page.submission = submission
            submission.pages.append(page)
        }
        ImportLog.write("stored \(submission.studentName): \(rendered.count) page(s)")

        // Reset AI state and re-queue (plan: reset unconfirmed results).
        submission.totalAIMark = 0
        submission.totalFinalMark = 0
        submission.status = .queued
        submission.errorMessage = nil
        _ = isUpdate

        // Recognition runs off the main actor at a higher resolution than the
        // stored pages, one page at a time. The model is not Sendable, so the
        // paper's scripts are read here on the main actor and only the array
        // is captured.
        let ocrLanguages = assignment.paperLanguage.ocrLanguages
        Task.detached(priority: .utility) {
            let ocrResults = (try? await LocalOCRService.shared.recognizePages(
                ofPDFAt: pdfURL,
                pageCount: pageCount,
                languages: ocrLanguages
            )) ?? []
            try? LocalOCRService.shared.save(ocrResults, directory: dir)
        }
    }

    /// Ensures `<linked folder>/Marked` exists and uploads the marked PDF.
    @MainActor
    /// Uploads one student's flattened PDF into `Marked/`. Pass the file id
    /// returned by the previous upload to replace it in place; nil creates a
    /// new file. Returns the Drive file id that future uploads should replace.
    @discardableResult
    /// The id of a file with this exact name in a folder, if there is one.
    func fileID(named name: String, in folderID: String) async throws -> String? {
        let children = try await listChildren(of: folderID)
        return children.first { $0.name == name }?.id
    }

    /// Upload a file that must exist once in a folder: whatever already
    /// carries the name is replaced. The CSV used to be posted with no id,
    /// which left a second copy of it in `Marked/` on every upload.
    @discardableResult
    func uploadReplacing(
        named name: String,
        data: Data,
        mimeType: String,
        in folderID: String
    ) async throws -> String {
        let existing = try? await fileID(named: name, in: folderID)
        return try await upload(
            data: data,
            name: name,
            mimeType: mimeType,
            to: folderID,
            replaceFileID: existing ?? nil
        )
    }

    /// Removes a named file from a folder when the thing it represents stops
    /// existing — the last bookmark of an assignment, for example. A file that
    /// is already gone is success, so the caller can be idempotent.
    @MainActor
    func trashFile(named name: String, in folderID: String) async throws {
        guard let id = try await fileID(named: name, in: folderID) else { return }
        try await trash(fileID: id)
    }

    /// The `Marked/` folder inside the work folder, made once and then reused.
    ///
    /// Resolving by listing matters: the created id was never persisted
    /// reliably, so every sync made another `Marked/` and the work folder
    /// filled up with identical folders. Finding an existing one first is
    /// self-healing even when the cached id has gone stale.
    /// The Marked/ folder inside the work folder, made once and then reused.
    ///
    /// Exactly one, even when a dozen papers finish together. Resolution is
    /// single-flight per work folder: the old code let every caller list, see
    /// nothing and create, so two uploads landing at once made two folders.
    /// A cached id is verified first, so a folder deleted in Drive is replaced
    /// rather than written into. Duplicates that already exist are consolidated
    /// into the one holding the most files.
    func markedFolder(for assignment: Assignment) async throws -> String {
        guard let workFolderID = assignment.driveSubmissionsFolderId else {
            throw DriveError.notLinked
        }

        if let cached = assignment.driveMarkedFolderId {
            do {
                if try await file(id: cached).mimeType == "application/vnd.google-apps.folder" {
                    return cached
                }
                assignment.driveMarkedFolderId = nil
            } catch let error as DriveError where error.isNotFound {
                // Deleted in Drive. Forget it and make a fresh one below.
                assignment.driveMarkedFolderId = nil
            } catch {
                // Offline or a transient failure: trust the cached folder and
                // let the upload itself report the real problem.
                return cached
            }
        }

        let folderID = try await markedFolderResolution(for: workFolderID).value
        assignment.driveMarkedFolderId = folderID
        return folderID
    }

    /// The one in-flight resolution for a work folder. Every concurrent caller
    /// awaits the same task, so only one Marked/ can be created.
    private func markedFolderResolution(for workFolderID: String) -> Task<String, Error> {
        markedFolderLock.lock()
        defer { markedFolderLock.unlock() }
        if let inFlight = markedFolderResolutions[workFolderID] {
            return inFlight
        }
        let task = Task { [weak self] () throws -> String in
            defer { self?.clearMarkedFolderResolution(for: workFolderID) }
            guard let self else { throw DriveError.notLinked }
            return try await self.resolveMarkedFolder(in: workFolderID)
        }
        markedFolderResolutions[workFolderID] = task
        return task
    }

    private func clearMarkedFolderResolution(for workFolderID: String) {
        markedFolderLock.lock()
        markedFolderResolutions[workFolderID] = nil
        markedFolderLock.unlock()
    }

    /// Finds the folder, or creates exactly one. If old builds or another
    /// device left duplicates, keeps the one with the most files, moves the
    /// others' files into it, drops same-named copies, and trashes the empties.
    private func resolveMarkedFolder(in workFolderID: String) async throws -> String {
        let folderMime = "application/vnd.google-apps.folder"
        let children = try await listChildren(of: workFolderID)
        let candidates = children.filter {
            $0.mimeType == folderMime
                && $0.name.compare("Marked", options: .caseInsensitive) == .orderedSame
        }
        guard !candidates.isEmpty else {
            return try await createFolder(named: "Marked", in: workFolderID)
        }

        // A duplicate left by a race is empty or nearly so; the folder with
        // the work in it is the one to keep.
        var ranked: [(file: DriveFile, count: Int)] = []
        for candidate in candidates {
            let count = (try? await listChildren(of: candidate.id).count) ?? 0
            ranked.append((candidate, count))
        }
        ranked.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            return ($0.file.modifiedTime ?? "") < ($1.file.modifiedTime ?? "")
        }
        let keeper = ranked[0].file

        // The mock has no move or trash, and no duplicates to clean up.
        if !isMockDrive {
            for extra in candidates where extra.id != keeper.id {
                try? await merge(extra, into: keeper.id)
            }
        }
        return keeper.id
    }

    /// Moves a duplicate's files into the kept folder, trashes same-named
    /// copies, then trashes the empty duplicate. Reversible from Drive's trash.
    private func merge(_ extra: DriveFile, into keeperID: String) async throws {
        let incoming = try await listChildren(of: extra.id)
        var existing = Set(try await listChildren(of: keeperID).map(\.name))
        for child in incoming {
            if existing.contains(child.name) {
                try await trash(fileID: child.id)
            } else {
                try await move(fileID: child.id, from: extra.id, to: keeperID)
                existing.insert(child.name)
            }
        }
        try await trash(fileID: extra.id)
    }

    private func move(fileID: String, from parentID: String, to newParentID: String) async throws {
        let request = try await authorizedRequest(
            "/files/\(fileID)",
            method: "PATCH",
            query: [
                "addParents": newParentID,
                "removeParents": parentID,
                "supportsAllDrives": "true",
                "fields": "id",
            ],
            body: try JSONSerialization.data(withJSONObject: [String: Any]()),
            contentType: "application/json"
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw apiError(data, response)
        }
    }

    private func trash(fileID: String) async throws {
        let request = try await authorizedRequest(
            "/files/\(fileID)",
            method: "PATCH",
            query: ["supportsAllDrives": "true", "fields": "id"],
            body: try JSONSerialization.data(withJSONObject: ["trashed": true]),
            contentType: "application/json"
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw apiError(data, response)
        }
    }


    func uploadMarkedPDF(
        data: Data,
        studentName: String,
        assignment: Assignment,
        replaceFileID: String? = nil
    ) async throws -> String {
        let markedFolderID = try await markedFolder(for: assignment)
        // Trust the stored id, but do not depend on it: an upload that runs
        // before the id was saved — or after the record was lost — used to
        // create a second copy of the same student's paper. The name is the
        // identity the teacher sees, so reuse whatever already carries it.
        var target = replaceFileID
        if target == nil {
            target = try? await fileID(named: "\(studentName).pdf", in: markedFolderID)
        }
        do {
            return try await upload(
                data: data,
                name: "\(studentName).pdf",
                mimeType: "application/pdf",
                to: markedFolderID,
                replaceFileID: target
            )
        } catch let error as DriveError where error.isNotFound {
            // The file we meant to replace, or the folder itself, was deleted
            // in Drive. Forget the cached folder, find or make it again, and
            // write a fresh file rather than carrying a dead id around.
            assignment.driveMarkedFolderId = nil
            let freshFolder = try await markedFolder(for: assignment)
            return try await upload(
                data: data,
                name: "\(studentName).pdf",
                mimeType: "application/pdf",
                to: freshFolder,
                replaceFileID: nil
            )
        }
    }

    enum DriveError: LocalizedError {
        case notLinked
        case api(status: Int)
        /// A failed request with Google's own explanation attached.
        case apiMessage(status: Int, message: String?)

        var status: Int? {
            switch self {
            case .notLinked: nil
            case .api(let status): status
            case .apiMessage(let status, _): status
            }
        }

        var isNotFound: Bool { status == 404 }

        var errorDescription: String? {
            switch self {
            case .notLinked:
                return "This assignment is not linked to a Drive folder."
            case .api(let status):
                return "Google Drive error (HTTP \(status))."
            case .apiMessage(let status, let message):
                guard let message, !message.isEmpty else {
                    return "Google Drive error (HTTP \(status))."
                }
                return "Google Drive error (HTTP \(status)): \(message)"
            }
        }
    }
}
