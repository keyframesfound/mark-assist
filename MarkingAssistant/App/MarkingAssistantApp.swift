import SwiftData
import SwiftUI

@main
struct MarkingAssistantApp: App {
    let container: ModelContainer

    /// Sidebar profile switcher state — owned here so it survives section
    /// changes and is injected before any sheet needs it.
    @StateObject private var activeProfile = ActiveProfileStore()

    init() {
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
