import SwiftData
import SwiftUI

@main
struct MarkingAssistantApp: App {
    let container: ModelContainer

    /// Sidebar profile switcher state — owned here so it survives section
    /// changes and is injected before any sheet needs it.
    @StateObject private var activeProfile = ActiveProfileStore()
    /// Held until the first store read finishes, so the tick is seen drawing
    /// rather than popping out mid-stroke.
    @State private var launchDone = false

    /// Presented at the root so no entry point — refresh, the rubric sheet,
    /// the crop screen — can start a run that silently has no credential.
    @ObservedObject private var queueMonitor = MarkingQueueMonitor.shared

    /// UI tests tap by identifier, and a full-bleed plate would swallow the
    /// first taps. They skip the plate; the suite stays deterministic.
    private var showsLaunchPlate: Bool {
        !ProcessInfo.processInfo.arguments.contains("-uiTesting")
    }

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
            ZStack {
                LibrarySplitView()
                    // Keyboards only ever appear inside sheets; the main shell
                    // must not lift off the screen bottom when one shows.
                    .ignoresSafeArea(.keyboard)
                    .modelContainer(container)
                    .environmentObject(activeProfile)
                    // The plate is opaque, so the shell behind it must be
                    // invisible to VoiceOver too — otherwise a swipe walks
                    // straight into the empty library it exists to hide.
                    .accessibilityHidden(!launchDone)
                    .onOpenURL { url in
                        _ = AuthService.shared.handleOpenURL(url)
                    }
                    .task {
                        // Scribble's flag is false until iOS sets it up. Watch it from launch so
                        // the first paper's score boxes are live instead of dead for a few seconds.
                        ScribbleSupport.shared.start()
                        // The plate is the first frame: it replaces the blank
                        // window before SwiftUI draws, and holds long enough
                        // for the mark to finish drawing. It is not hiding a
                        // long read — the demo seeders are no-ops in
                        // production — so the floor is the length of the
                        // sequence — the mark draws over 400 ms, then the
                        // lockup holds — never padding on top of real work.
                        let started = ContinuousClock.now
                        // A tutorial that was force-quit on page two leaves its
                        // throwaway class behind; this is the only place that
                        // can catch it, because the tutorial's own cleanup only
                        // runs on a clean dismissal.
                        DemoData.discardSamplePaper(in: container.mainContext)
                        DemoData.seedIfNeeded(container)
                        let floor: Duration = showsLaunchPlate ? .milliseconds(680) : .zero
                        let elapsed = ContinuousClock.now - started
                        if elapsed < floor {
                            try? await Task.sleep(for: floor - elapsed)
                        }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            launchDone = true
                        }
                        // Sample docs rasterise and OCR, which can run for
                        // seconds. That work belongs behind the live shelf,
                        // never behind the launch plate.
                        await DemoData.loadSampleDocsIfNeeded(container)
                    }

                if !launchDone && showsLaunchPlate {
                    LaunchPlate()
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            // The 2026-11 design guidelines define a light-only warm-paper
            // theme — lock the appearance so every token renders as specced.
            .preferredColorScheme(.light)
            .sheet(item: Binding(
                get: { queueMonitor.prompt },
                set: { if $0 == nil { queueMonitor.clearPrompt() } }
            )) { prompt in
                switch prompt {
                case .apiKey: AIKeySheet()
                case .aiConsent: AIConsentSheet()
                }
            }
        }
    }
}
