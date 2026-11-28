import Foundation
import SwiftData

/// Rewrites refs that entered before canonicalisation existed.
///
/// An assignment extracted (or edited) while `©` was possible keeps a ref no
/// rubric row, crop or result can match. Running this when the assignment opens
/// makes the existing class self-heal; it is idempotent and does nothing once
/// every ref is canonical.
enum QuestionRefRepair {
    @discardableResult
    static func canonicalise(_ assignment: Assignment) -> Bool {
        var changed = false

        let specs = assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
        let newRefs = QuestionRef.uniqueRefs(for: specs.map(\.questionRef))
        var mapping: [String: String] = [:]

        for (index, spec) in specs.enumerated() where spec.questionRef != newRefs[index] {
            mapping[spec.questionRef] = newRefs[index]
            spec.questionRef = newRefs[index]
            changed = true
        }

        // Crops and results refer to rows by ref; both follow the rename.
        var crops = assignment.crops
        var cropsChanged = false
        for index in crops.indices {
            var refs: [String] = []
            for ref in crops[index].questionRefs {
                let mapped = mapping[ref] ?? QuestionRef.canonical(ref)
                if !mapped.isEmpty && !refs.contains(mapped) { refs.append(mapped) }
            }
            if refs != crops[index].questionRefs {
                crops[index].questionRefs = refs
                cropsChanged = true
            }
        }
        if cropsChanged {
            assignment.crops = crops
            changed = true
        }

        for submission in assignment.submissions {
            for result in submission.results {
                let mapped = mapping[result.questionRef] ?? QuestionRef.canonical(result.questionRef)
                if !mapped.isEmpty && mapped != result.questionRef {
                    result.questionRef = mapped
                    changed = true
                }
            }
        }

        return changed
    }
}
