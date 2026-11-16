import SwiftData
import SwiftUI

@main
struct MarkingAssistantApp: App {
    let container: ModelContainer

    /// Sidebar profile switcher state — owned here so it survives section
    /// changes and is injected before any sheet needs it.
    @StateObject private var activeProfile = ActiveProfileStore()

    init() {
        // UI tests that need a clean slate pass `-resetStore`: each test then
        // starts from the seeded demo state instead of inheriting whatever a
        // previous test in the same container left behind.
        if ProcessInfo.processInfo.arguments.contains("-resetStore") {
            Self.removeDefaultStore()
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            // View-option choices persist between launches, so a test that
            // left the library in List mode would leak into the next one.
            for key in ["libraryLayout", "librarySortField", "librarySortAscending"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        do {
            container = try ModelContainer(
                for: MarkingProfile.self, ClassFolder.self, Assignment.self,
                QuestionSpec.self, Submission.self, SubmissionPage.self, QuestionResult.self,
                BookmarkRect.self
            )
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    /// Deletes the default SwiftData store (and its WAL/SHM siblings) before
    /// the container opens — used by UI tests for a deterministic start.
    private static func removeDefaultStore() {
        let fileManager = FileManager.default
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        for name in ["default.store", "default.store-shm", "default.store-wal"] {
            try? fileManager.removeItem(at: support.appendingPathComponent(name))
        }
    }

    var body: some Scene {
        WindowGroup {
            LibrarySplitView()
                // Keyboards only ever appear inside sheets; the main shell
                // must not lift off the screen bottom when one shows.
                .ignoresSafeArea(.keyboard)
                .modelContainer(container)
                .environmentObject(activeProfile)
                // The 2026-11 design guidelines define a light-only warm-paper
                // theme — lock the appearance so every token renders as specced.
                .preferredColorScheme(.light)
                .onOpenURL { url in
                    _ = AuthService.shared.handleOpenURL(url)
                }
                .task {
                    DemoData.seedIfNeeded(container)
                    await DemoData.loadSampleDocsIfNeeded(container)
                }
        }
    }
}
