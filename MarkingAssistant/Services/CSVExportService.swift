import Foundation
import SwiftData

/// Marks CSV with UTF-8 BOM so Excel renders Traditional Chinese correctly (plan §5.4).
enum CSVExportService {
    static func csvData(for assignment: Assignment) -> Data {
        let specs = assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
        var header = ["Student Name", "Status", "Total Score", "Max Score", "Percentage"]
        header += specs.map { "\(QuestionRef.display($0.questionRef)) (\(Format.mark($0.maxMark)))" }
        header.append("Overall Comment")

        var lines = [header.map(csvEscaped).joined(separator: ",")]

        let submissions = assignment.submissions.sorted {
            $0.studentName.compare($1.studentName, options: .caseInsensitive, locale: nil) == .orderedAscending
        }
        for submission in submissions {
            var row = [
                submission.studentName,
                statusLabel(submission.status),
                Format.mark(submission.liveTotal),
                Format.mark(assignment.maxTotal),
                percentage(submission.liveTotal, of: assignment.maxTotal),
            ]
            for spec in specs {
                let result = submission.results.first { $0.questionRef == spec.questionRef }
                if let result, result.hasDecidedMark {
                    row.append(Format.mark(result.finalMark))
                } else if let result {
                    row.append("\(Format.mark(result.aiMark))?")
                } else {
                    row.append("")
                }
            }
            row.append(submission.overallComment)
            lines.append(row.map(csvEscaped).joined(separator: ","))
        }

        var csv = "\u{FEFF}" + lines.joined(separator: "\r\n")
        return Data(csv.utf8)
    }

    static func fileName(for assignment: Assignment) -> String {
        "\(assignment.title)_scores.csv"
    }

    private static func statusLabel(_ status: SubmissionStatus) -> String {
        switch status {
        case .queued: "Queued"
        case .marking: "Marking"
        case .needsReview: "Needs Review"
        case .reviewed: "Reviewed"
        case .exported: "Exported"
        case .failed: "Failed"
        }
    }

    private static func percentage(_ value: Double, of max: Double) -> String {
        guard max > 0 else { return "" }
        return String(format: "%.1f%%", value / max * 100)
    }

    private static func csvEscaped(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }
}
