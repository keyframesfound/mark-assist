import Foundation
import SwiftUI

/// The marking profile currently selected in the sidebar switcher. It acts as
/// the default profile for newly created work — existing assignments keep the
/// profile they were created with, so switching never re-marks anything.
@MainActor
final class ActiveProfileStore: ObservableObject {
    static let defaultsKey = "activeMarkingProfileID"

    @Published var activeProfileID: UUID? {
        didSet {
            guard oldValue != activeProfileID else { return }
            if let id = activeProfileID {
                UserDefaults.standard.set(id.uuidString, forKey: Self.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
            }
        }
    }

    init() {
        if
            let raw = UserDefaults.standard.string(forKey: Self.defaultsKey),
            let id = UUID(uuidString: raw)
        {
            activeProfileID = id
        }
    }
}
