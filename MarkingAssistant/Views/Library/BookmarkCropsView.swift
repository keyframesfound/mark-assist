import SwiftData
import SwiftUI

/// One student's bookmarks, as the crops screen shows them.
struct BookmarkCropGroup: Identifiable {
    let submission: Submission
    /// Page first, then the order the teacher made them — the order a paper
    /// is read in.
    let bookmarks: [BookmarkRect]

    var id: UUID { submission.id }
    var studentName: String { submission.studentName }
}

/// The ordering rules behind the screen, split out so they can be tested
/// without a view or a model container.
enum BookmarkCropGrouping {
    static func orderedBookmarks(_ bookmarks: [BookmarkRect]) -> [BookmarkRect] {
        bookmarks.sorted {
            $0.pageIndex == $1.pageIndex
                ? $0.createdAt < $1.createdAt
                : $0.pageIndex < $1.pageIndex
        }
    }

    /// One group per student who has at least one bookmark. Students sort the
    /// same case-insensitive way as the submission grid, so a class reads in
    /// one order everywhere.
    static func groups(for submissions: [Submission]) -> [BookmarkCropGroup] {
        submissions
            .filter { !$0.bookmarks.isEmpty }
            .sorted {
                $0.studentName.compare($1.studentName, options: .caseInsensitive, locale: nil)
                    == .orderedAscending
            }
            .map { submission in
                BookmarkCropGroup(
                    submission: submission,
                    bookmarks: orderedBookmarks(submission.bookmarks)
                )
            }
    }
}

/// Every review bookmark across a class, each card the actual area of the
/// student's page the teacher flagged.
///
/// The assignment screen's bookmark list shows a whole-page thumbnail, which
/// makes a page of thirty bookmarks look like thirty identical pages. This is
/// the zoomed-out view: crop first, page number second, note third. Tapping a
/// crop opens that paper at that page.
struct BookmarkCropsView: View {
    let assignment: Assignment
    /// The presenter closes this cover and opens the workspace, so the screen
    /// owns neither the navigation stack nor the cover replacing it.
    var onOpen: (Submission, BookmarkRect) -> Void

    @Environment(\.dismiss) private var dismiss
    /// Bookmark edits in the workspace mutate relationship arrays, which this
    /// screen's Observation does not see. The notification bumps this so the
    /// groups are rebuilt from live SwiftData while the cover is up.
    @State private var revision = 0

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 16)]
    }

    var body: some View {
        let groups = BookmarkCropGrouping.groups(for: assignment.submissions)
        let total = groups.reduce(0) { $0 + $1.bookmarks.count }

        return NavigationStack {
            VStack(spacing: 0) {
                header(total: total)
                Divider().overlay(MAColor.hairline)

                if groups.isEmpty {
                    EmptyStateView(
                        symbol: "bookmark",
                        title: "No bookmarks yet",
                        message: "Use the bookmark tool on a student's paper to flag an answer. Every bookmark appears here, cropped to the area you marked."
                    )
                } else {
                    cropGrid(groups)
                }
            }
            .background(MAColor.surface)
            .accessibilityIdentifier("bookmarkCropsView")
            .navigationTitle("Bookmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.maLabelMD)
                        .accessibilityIdentifier("bookmarkCropsDone")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookmarkStoreChanged)) { _ in
            revision += 1
        }
    }

    private func header(total: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(assignment.title)
                    .font(.maHeadlineMD)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                Text("Tap a crop to open the page")
                    .font(.maBodySM)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Image(systemName: "bookmark.fill")
                Text(total == 1 ? "1 bookmark" : "\(total) bookmarks")
                    .monospacedDigit()
            }
            .font(.maLabelSM)
            .foregroundStyle(MABookmark.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(MABookmark.fill, in: Capsule())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func cropGrid(_ groups: [BookmarkCropGroup]) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(groups) { group in
                    Section {
                        ForEach(Array(group.bookmarks.enumerated()), id: \.element.id) { index, bookmark in
                            cropCard(group.submission, bookmark)
                                .staggeredAppear(index: index)
                        }
                    } header: {
                        sectionHeader(group)
                    }
                }
            }
            .padding(20)
        }
        // A bookmark added or deleted in the workspace replaces the grid
        // rather than diffing cards whose crop may now point at another area.
        .id(revision)
    }

    private func sectionHeader(_ group: BookmarkCropGroup) -> some View {
        HStack(spacing: 8) {
            Text(group.studentName)
                .font(.maHeadlineSM)
                .foregroundStyle(MAColor.onSurface)
                .lineLimit(1)
            Text("\(group.bookmarks.count)")
                .font(.maLabelSM.monospacedDigit())
                .foregroundStyle(MAColor.onSecondaryContainer)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(MAColor.secondaryContainer, in: Capsule())
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    private func cropCard(_ submission: Submission, _ bookmark: BookmarkRect) -> some View {
        Button {
            MAHaptic.fire(.light)
            onOpen(submission, bookmark)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                BookmarkCropThumbnail(
                    page: page(for: submission, bookmark),
                    rect: bookmark.rect
                )

                HStack(spacing: 6) {
                    Text("Page \(bookmark.pageIndex + 1)")
                        .font(.maLabelSM.monospacedDigit())
                        .foregroundStyle(MAColor.onPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(MAColor.primary, in: Capsule())
                    Spacer(minLength: 0)
                    Image(systemName: "bookmark.fill")
                        .font(.maCaption)
                        .foregroundStyle(MABookmark.ink)
                }

                Text(bookmark.note.isEmpty ? "No note" : bookmark.note)
                    .font(.maBodySM)
                    .foregroundStyle(bookmark.note.isEmpty ? MAColor.outline : MAColor.onSurfaceVariant)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("bookmarkCropCard-\(bookmark.id.uuidString)")
        .accessibilityLabel("\(submission.studentName), page \(bookmark.pageIndex + 1)")
    }

    /// The bookmark's own page. A bookmark whose page is gone (a re-import
    /// with fewer pages) still draws its card — the thumbnail falls back.
    private func page(for submission: Submission, _ bookmark: BookmarkRect) -> SubmissionPage? {
        submission.pages.first { $0.pageIndex == bookmark.pageIndex }
    }
}

// MARK: - Crop thumbnail

/// The teacher's flagged area of one page, cut to the card's size.
private struct BookmarkCropThumbnail: View {
    let page: SubmissionPage?
    let rect: CGRect

    @State private var image: UIImage?
    @State private var failed = false

    /// Pixel target for the crisp crop: the thumbnail is 168 pt tall and up to
    /// ~300 pt wide, so 700 px keeps a wide crop sharp at 2x without carrying
    /// more than the card can show.
    private static let maxPixelSize: CGFloat = 700

    private var taskKey: String {
        guard let page else { return "missing" }
        return "\(page.id.uuidString)-\(rect.origin.x)-\(rect.origin.y)-\(rect.size.width)-\(rect.size.height)"
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                .fill(MAColor.surfaceLow)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(6)
            } else if failed {
                Image(systemName: "doc.text.image")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(MAColor.outline)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(MAColor.primary)
            }
        }
        .frame(height: 168)
        .clipShape(RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                .strokeBorder(MABookmark.ink.opacity(0.55), lineWidth: 2)
        }
        .task(id: taskKey) { await load() }
    }

    private func load() async {
        guard let page else {
            failed = true
            return
        }
        // The softer cut from the already-decoded page stands in while the
        // crisp crop renders, so a wall of bookmarks never opens as a wall of
        // spinners.
        if image == nil {
            image = BookmarkCropRenderer.shared.quickImage(for: page, rect: rect)
        }
        if let crisp = await BookmarkCropRenderer.shared.image(
            for: page,
            rect: rect,
            maxPixelSize: Self.maxPixelSize
        ) {
            image = crisp
            failed = false
        } else if image == nil {
            failed = true
        }
    }
}
