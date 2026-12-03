import Foundation
import Observation

/// UI-facing state of the marking queue. The actor (non-observable) pushes
/// updates here on the main actor; views observe this singleton to render the
/// Start / Pause / Resume control and progress.
@MainActor
@Observable
final class MarkingQueueMonitor {
    static let shared = MarkingQueueMonitor()

    enum Phase: Equatable {
        case idle
        case marking(done: Int, total: Int)
        /// Stopped mid-run by the teacher; some jobs may still be queued.
        case paused(done: Int, total: Int)
    }

    /// What the queue needs from the teacher before it can dispatch. Held as
    /// one value so the root view presents exactly one sheet at a time — two
    /// booleans could both be set and SwiftUI would drop one of them.
    enum Prompt: String, Identifiable {
        case apiKey
        case aiConsent
        var id: String { rawValue }
    }

    /// Phase per assignment currently known to the queue.
    private var phases: [UUID: Phase] = [:]

    /// The assignment the queue is (or was last) working through.
    private(set) var activeAssignmentID: UUID?

    /// Set when a run was attempted without a credential or without the
    /// teacher's agreement to send papers to the AI service. Nothing is
    /// dispatched until this clears.
    var prompt: Prompt?

    func requireAPIKey() { prompt = .apiKey }
    func requireAIConsent() { prompt = .aiConsent }
    func clearPrompt() { prompt = nil }

    private init() {}

    func phase(for assignmentID: UUID) -> Phase {
        phases[assignmentID] ?? .idle
    }

    func setPhase(_ phase: Phase, for assignmentID: UUID) {
        if phases[assignmentID] != phase {
            phases[assignmentID] = phase
        }
        switch phase {
        case .idle:
            if activeAssignmentID == assignmentID {
                activeAssignmentID = nil
            }
        default:
            if activeAssignmentID != assignmentID {
                activeAssignmentID = assignmentID
            }
        }
    }
}
