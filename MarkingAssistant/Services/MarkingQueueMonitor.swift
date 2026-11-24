import Foundation
import SwiftUI

/// UI-facing state of the marking queue. The actor (non-observable) pushes
/// updates here on the main actor; views observe this singleton to render the
/// Start / Pause / Resume control and progress.
@MainActor
final class MarkingQueueMonitor: ObservableObject {
    static let shared = MarkingQueueMonitor()

    enum Phase: Equatable {
        case idle
        case marking(done: Int, total: Int)
        /// Stopped mid-run by the teacher; some jobs may still be queued.
        case paused(done: Int, total: Int)
    }

    /// Phase per assignment currently known to the queue.
    @Published private(set) var phases: [UUID: Phase] = [:]

    /// The assignment the queue is (or was last) working through.
    @Published private(set) var activeAssignmentID: UUID?

    /// Set when a run was attempted with no AI key. The root view presents the
    /// key sheet; nothing is dispatched until a key exists.
    @Published private(set) var needsAPIKey = false

    func requireAPIKey() { needsAPIKey = true }
    func clearAPIKeyRequirement() { needsAPIKey = false }

    private init() {}

    func phase(for assignmentID: UUID) -> Phase {
        phases[assignmentID] ?? .idle
    }

    func setPhase(_ phase: Phase, for assignmentID: UUID) {
        phases[assignmentID] = phase
        switch phase {
        case .idle:
            if activeAssignmentID == assignmentID {
                activeAssignmentID = nil
            }
        default:
            activeAssignmentID = assignmentID
        }
    }
}
