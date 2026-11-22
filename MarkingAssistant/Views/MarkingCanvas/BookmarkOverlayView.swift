import SwiftData
import SwiftUI

/// A draggable, resizable amber rectangle the teacher drops over an area to
/// revisit — a good wrong answer, a model answer, a question the class
/// handled well. Anchored in normalized page coordinates so it scales with
/// zoom, exactly like the AI suggestion ink.
///
/// Touch handling lives in `BookmarkDragSurface`, a UIKit pan recogniser that
/// takes a finger only, so dragging a highlight moves it while the Pencil
/// draws a new one on the capture surface underneath. Tapping selects the
/// highlight, which reveals the note and delete chips.
struct BookmarkOverlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Bindable var bookmark: BookmarkRect
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let onDelete: () -> Void
    var onEditNote: () -> Void = {}
    /// The teacher finished moving or resizing — persist the new rect.
    var onCommit: () -> Void = {}

    @State private var isSelected = false
    /// The rect as the finger has it, while a drag is in flight. Writing the
    /// model on every sample invalidated every view that reads the bookmark —
    /// and with it the whole page's layout — once per touch event, so the
    /// drag moves a local copy and commits it once on release.
    @State private var draftRect: CGRect?

    private let minSize: CGFloat = 28

    var body: some View {
        ZStack(alignment: .topTrailing) {
            rect
            if isSelected {
                deleteChip
            }
        }
        .overlay(alignment: .topLeading) {
            if isSelected {
                editNoteChip
            } else if !bookmark.note.isEmpty {
                // Quiet indicator that this highlight carries a note.
                noteBadge
            }
        }
        // The two resize bars, exactly where the crop screen puts its own:
        // one under the bottom edge for the height, one beside the right edge
        // for the width. They appear with the selection, like a crop's grips.
        .overlay(alignment: .bottom) {
            if isSelected { heightBar }
        }
        .overlay(alignment: .trailing) {
            if isSelected { widthBar }
        }
        .frame(width: displaySize.width, height: displaySize.height)
        .position(x: displayOrigin.x + displaySize.width / 2,
                  y: displayOrigin.y + displaySize.height / 2)
        .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: isSelected)
    }

    /// What the overlay draws: the drag's live rect while it is moving, the
    /// model's rect otherwise.
    private var displayRect: CGRect {
        draftRect ?? bookmark.rect
    }

    private var displaySize: CGSize {
        CGSize(
            width: max(displayRect.width * pageWidth, minSize),
            height: max(displayRect.height * pageHeight, minSize)
        )
    }

    /// Top-left of the drawn rect. Uses the same padding as `displaySize` so
    /// a below-minimum highlight still sits where its model says it does.
    private var displayOrigin: CGPoint {
        CGPoint(
            x: displayRect.minX * pageWidth,
            y: displayRect.minY * pageHeight
        )
    }

    private var rect: some View {
        RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
            .fill(MABookmark.fill)
            .overlay {
                RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                    .strokeBorder(MABookmark.ink, style: StrokeStyle(lineWidth: 1.6, dash: [6, 4]))
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                BookmarkDragSurface(
                    currentRect: { bookmark.rect },
                    onChanged: { translation, origin in move(from: origin, by: translation) },
                    onEnded: { commitDraft() },
                    onTap: {
                        isSelected.toggle()
                        MAHaptic.fire(.light)
                    }
                )
            }
            // The identifier lives on the shape itself — on the composite it
            // would bleed onto every chip child and double-count overlays.
            .accessibilityIdentifier("bookmarkOverlay")
    }

    private var deleteChip: some View {
        BookmarkChip(
            symbol: "xmark",
            label: "Delete Bookmark",
            background: MAColor.errorContainer,
            glyph: MAColor.onErrorContainer,
            border: MAColor.surfaceLowest,
            onTap: {
                onDelete()
                MAHaptic.fire(.warning)
            }
        )
        .frame(width: 26, height: 26)
        .offset(x: 8, y: -8)
    }

    /// Selected-state chip that reopens the note composer for this section.
    private var editNoteChip: some View {
        BookmarkChip(
            symbol: "square.and.pencil",
            label: "Edit Bookmark Note",
            background: MABookmark.ink,
            glyph: MAColor.onPrimary,
            border: nil,
            onTap: {
                onEditNote()
                MAHaptic.fire(.light)
            }
        )
        .frame(width: 24, height: 24)
        .offset(x: -8, y: -8)
    }

    /// Passive marker on an unselected highlight that has a note attached.
    private var noteBadge: some View {
        Image(systemName: "note.text")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(MABookmark.ink)
            .frame(width: 20, height: 20)
            .background(.ultraThinMaterial, in: Circle())
            .overlay {
                Circle().strokeBorder(MAColor.hairline, lineWidth: 0.5)
            }
            .shadow(color: MAShadow.tint.opacity(0.15), radius: 3, x: 0, y: 1)
            .offset(x: -8, y: -8)
            .allowsHitTesting(false)
            // Decorative — it must not inherit the parent's overlay identifier
            // or accessibility queries count it as a second bookmark.
            .accessibilityHidden(true)
    }

    /// The crop screen's height grip: a pill under the bottom edge that
    /// changes only the height.
    private var heightBar: some View {
        axisBar(alongX: true)
            .offset(y: 14)
    }

    /// The crop screen's width grip: a pill beside the right edge that changes
    /// only the width.
    private var widthBar: some View {
        axisBar(alongX: false)
            .offset(x: 14)
    }

    private func axisBar(alongX: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(MABookmark.ink)
            .frame(width: alongX ? 46 : 10, height: alongX ? 10 : 46)
            .overlay {
                Capsule()
                    .fill(MAColor.onPrimary.opacity(0.85))
                    .frame(width: alongX ? 18 : 3, height: alongX ? 3 : 18)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MAColor.surfaceLowest.opacity(0.9), lineWidth: 1.5)
            }
            .overlay {
                // A target wider than the ink, the way the crop's grips work:
                // a Pencil on the bar always lands inside the surface.
                BookmarkDragSurface(
                    currentRect: { bookmark.rect },
                    onChanged: { translation, origin in
                        if alongX {
                            resizeHeight(from: origin, by: translation)
                        } else {
                            resizeWidth(from: origin, by: translation)
                        }
                    },
                    onEnded: { commitDraft() },
                    onTap: {}
                )
                .frame(width: alongX ? 56 : 32, height: alongX ? 32 : 56)
            }
            .accessibilityLabel(alongX ? "Resize Bookmark Height" : "Resize Bookmark Width")
    }

    // MARK: Drag maths

    /// Movement is kept on the draft — the highlight follows the Pencil with
    /// no model write, so nothing else on the page re-lays out mid-drag.
    private func move(from origin: CGRect, by translation: CGSize) {
        draftRect = normalized(
            CGRect(
                x: origin.minX + translation.width / max(pageWidth, 1),
                y: origin.minY + translation.height / max(pageHeight, 1),
                width: origin.width,
                height: origin.height
            )
        )
    }

    private func resizeHeight(from origin: CGRect, by translation: CGSize) {
        let minHeight = minSize / max(pageHeight, 1)
        draftRect = normalized(
            CGRect(
                x: origin.minX,
                y: origin.minY,
                width: origin.width,
                height: max(origin.height + translation.height / max(pageHeight, 1), minHeight)
            )
        )
    }

    private func resizeWidth(from origin: CGRect, by translation: CGSize) {
        let minWidth = minSize / max(pageWidth, 1)
        draftRect = normalized(
            CGRect(
                x: origin.minX,
                y: origin.minY,
                width: max(origin.width + translation.width / max(pageWidth, 1), minWidth),
                height: origin.height
            )
        )
    }

    /// The drag is over: write its final rect exactly once, then hand off to
    /// the owner's commit. A tap (no draft) just commits whatever is stored.
    private func commitDraft() {
        if let draftRect {
            bookmark.rect = draftRect
            self.draftRect = nil
        }
        onCommit()
    }

    /// Keep the whole rect on the page (normalized 0–1 with the min size).
    private func normalized(_ rect: CGRect) -> CGRect {
        let w = min(rect.width, 1)
        let h = min(rect.height, 1)
        let x = rect.origin.x.clamped(to: 0...(1 - w))
        let y = rect.origin.y.clamped(to: 0...(1 - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// Quick note composer that opens the moment a highlight is drawn (and again
/// from the overlay's note chip).
///
/// Tapping a tag is the whole job — most highlights are "common mistake" or
/// "question crop", and asking a teacher to type that on a Pencil keyboard
/// every time is friction for nothing. Typing stays available for the times a
/// tag is not enough, but it is never required and the sheet does not steal
/// focus, so the keyboard only appears if they tap the box.
struct BookmarkNoteSheet: View {
    @Bindable var bookmark: BookmarkRect
    @Environment(\.dismiss) private var dismiss
    @FocusState private var noteFocused: Bool

    /// The handful of things teachers actually flag on a paper. Deliberately
    /// short: a long menu is slower than typing.
    private static let presetTags = [
        "Common mistake",
        "Question crop",
        "Misread question",
        "Incomplete working",
        "Method error",
        "Units wrong",
        "Good example",
        "Follow up",
    ]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MABookmark.ink)
                    Text("Page \(bookmark.pageIndex + 1) highlight")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.presetTags, id: \.self) { tag in
                            tagChip(tag)
                        }
                    }
                    .padding(.vertical, 1)
                }

                TextEditor(text: $bookmark.note)
                    .font(.maBodyMD)
                    .foregroundStyle(MAColor.onSurface)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(
                        MAColor.surfaceContainer,
                        in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                    )
                    .frame(minHeight: 96)
                    .focused($noteFocused)
                    .accessibilityIdentifier("noteField")

                Text("Tap a tag. Only type if you want to add detail.")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.outline)
                Spacer(minLength: 0)
            }
            .padding(18)
            .background(MAColor.surface)
            .navigationTitle("Highlight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.primary)
                        .accessibilityIdentifier("noteDone")
                }
            }
        }
        .presentationDetents([.height(300), .medium])
    }

    /// One tag, one tap. Tapping the selected tag clears it; the chip row is
    /// also the read-out, so the note and the chips never disagree.
    private func tagChip(_ tag: String) -> some View {
        let selected = bookmark.note == tag
        return Button {
            MAHaptic.fire(.light)
            bookmark.note = selected ? "" : tag
        } label: {
            Text(tag)
                .font(.maLabelMD)
                .foregroundStyle(selected ? MABookmark.ink : MAColor.onSurfaceVariant)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    selected ? MABookmark.fill : MAColor.surfaceContainer,
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        selected ? MABookmark.ink.opacity(0.45) : Color.clear,
                        lineWidth: 1
                    )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("noteTag-\(tag)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A highlight's chip, in UIKit.
///
/// The page's highlight-capture surface is a real subview laid over the paper,
/// so a SwiftUI-drawn chip sits under it and a Pencil tap on the chip draws a
/// new highlight instead of pressing it. A UIView chip is above the capture
/// surface and takes either hand.
private struct BookmarkChip: UIViewRepresentable {
    let symbol: String
    let label: String
    let background: Color
    let glyph: Color
    let border: Color?
    let onTap: () -> Void

    func makeUIView(context: Context) -> ChipView {
        let view = ChipView()
        apply(to: view)
        return view
    }

    func updateUIView(_ view: ChipView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: ChipView) {
        view.onTap = onTap
        view.symbol = symbol
        view.tint = background
        view.glyph = glyph
        view.border = border
        view.accessibilityLabel = label
    }

    final class ChipView: UIView {
        var onTap: (() -> Void)?

        var symbol: String = "" {
            didSet {
                guard oldValue != symbol else { return }
                image.image = UIImage(
                    systemName: symbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .black)
                )
            }
        }

        var tint: Color = MABookmark.ink { didSet { backgroundColor = UIColor(tint) } }
        var glyph: Color = MAColor.onPrimary { didSet { image.tintColor = UIColor(glyph) } }
        var border: Color? { didSet { setNeedsLayout() } }

        private let image = UIImageView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = UIColor(MABookmark.ink)
            layer.cornerRadius = 12
            layer.shadowColor = UIColor(MAShadow.tint).cgColor
            layer.shadowOpacity = 0.2
            layer.shadowRadius = 3
            layer.shadowOffset = CGSize(width: 0, height: 1)

            image.tintColor = .white
            image.contentMode = .center
            addSubview(image)

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            addGestureRecognizer(tap)

            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        override func layoutSubviews() {
            super.layoutSubviews()
            image.frame = bounds
            layer.cornerRadius = bounds.width / 2
            layer.borderWidth = border == nil ? 0 : 2
            layer.borderColor = border.map { UIColor($0).cgColor }
        }

        /// A Pencil is a precise but small pointer; give the chip a little air.
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            bounds.insetBy(dx: -8, dy: -8).contains(point)
        }

        @objc private func handleTap() {
            onTap?()
        }
    }
}
