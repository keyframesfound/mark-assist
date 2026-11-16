import Foundation
import SwiftData

/// One rasterised page of a student submission, plus its annotation layer.
@Model
final class SubmissionPage {
    var id: UUID
    var pageIndex: Int
    var imageRelativePath: String
    @Attribute(.externalStorage) var pkDrawingData: Data?
    var width: Double
    var height: Double

    var submission: Submission?

    init(
        id: UUID = UUID(),
        pageIndex: Int,
        imageRelativePath: String,
        width: Double,
        height: Double
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.imageRelativePath = imageRelativePath
        self.width = width
        self.height = height
    }
}
