import SwiftData
import SwiftUI

/// A draggable, resizable amber rectangle the teacher drops over an area to
/// revisit — a good wrong answer, a model answer, a question the class
/// handled well. Anchored in normalized page coordinates so it scales with
/// zoom, exactly like the AI suggestion ink.
struct BookmarkOverlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let bookmark: BookmarkRect
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let onChange: () -> Void
    let onDelete: () -> Void
    let onEditNote: () -> Void

    @Bindable var bookmarkModel: BookmarkRect

    init(
        bookmark: BookmarkRect,
        pageWidth: CGFloat,
        pageHeight: CGFloat,
        onChange: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onEditNote: @escaping () -> Void = {}
    ) {
        self.bookmark = bookmark
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        self.onChange = onChange
        self.onDelete = onDelete
        self.onEditNote = onEditNote
        _bookmarkModel = Bindable(bookmark)
    }

    @State private var isSelected = false
    @State private var dragStart: CGRect?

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
            } else if !bookmarkModel.note.isEmpty {
                // Quiet indicator that this highlight carries a note.
                noteBadge
            }
        }
        .frame(
            width: max(CGFloat(bookmarkModel.width) * pageWidth, minSize),
            height: max(CGFloat(bookmarkModel.height) * pageHeight, minSize)
        )
        .position(
            x: (CGFloat(bookmarkModel.originX) + CGFloat(bookmarkModel.width) / 2) * pageWidth,
            y: (CGFloat(bookmarkModel.originY) + CGFloat(bookmarkModel.height) / 2) * pageHeight
        )
        .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: isSelected)
    }

    private var rect: some View {
        RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
            .fill(MABookmark.fill)
            .overlay {
                RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                    .strokeBorder(MABookmark.ink, style: StrokeStyle(lineWidth: 1.6, dash: [6, 4]))
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onTapGesture {
                isSelected.toggle()
                MAHaptic.fire(.light)
            }
            .gesture(moveGesture)
            // The identifier lives on the shape itself — on the composite it
            // would bleed onto every chip child and double-count overlays.
            .accessibilityIdentifier("bookmarkOverlay")
            .overlay(alignment: .bottomTrailing) {
                resizeHandle
            }
    }

    private var deleteChip: some View {
        Button {
            onDelete()
            MAHaptic.fire(.warning)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .black))
                .foregroundStyle(MAColor.onPrimary)
                .frame(width: 24, height: 24)
                .background(MABookmark.ink, in: Circle())
                .shadow(color: MAShadow.tint.opacity(0.2), radius: 3, x: 0, y: 1)
        }
        .buttonStyle(.pressable)
        .offset(x: 8, y: -8)
        .accessibilityLabel("Delete Bookmark")
    }

    /// Selected-state chip that reopens the note composer for this section.
    private var editNoteChip: some View {
        Button {
            onEditNote()
            MAHaptic.fire(.light)
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(MAColor.onPrimary)
                .frame(width: 24, height: 24)
                .background(MABookmark.ink, in: Circle())
                .shadow(color: MAShadow.tint.opacity(0.2), radius: 3, x: 0, y: 1)
        }
        .buttonStyle(.pressable)
        .offset(x: -8, y: -8)
        .accessibilityLabel("Edit Bookmark Note")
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

    private var resizeHandle: some View {
        Image(systemName: "arrow.down.right.and.arrow.up.left")
            .font(.system(size: 10, weight: .black))
            .foregroundStyle(MABookmark.ink)
            .frame(width: 24, height: 24)
            .background(.ultraThinMaterial, in: Circle())
            .overlay {
                Circle().strokeBorder(MAColor.hairline, lineWidth: 0.5)
            }
            .shadow(color: MAShadow.tint.opacity(0.15), radius: 3, x: 0, y: 1)
            .offset(x: 6, y: 6)
            .gesture(resizeGesture)
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = bookmarkModel.rect
                }
                guard let start = dragStart else { return }
                let dx = Double(value.translation.width / pageWidth)
                let dy = Double(value.translation.height / pageHeight)
                bookmarkModel.rect = normalized(
                    CGRect(
                        x: start.origin.x + dx,
                        y: start.origin.y + dy,
                        width: start.width,
                        height: start.height
                    )
                )
                onChange()
            }
            .onEnded { _ in
                dragStart = nil
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = bookmarkModel.rect
                }
                guard let start = dragStart else { return }
                let w = Double((start.width * pageWidth + value.translation.width) / pageWidth)
                let h = Double((start.height * pageHeight + value.translation.height) / pageHeight)
                bookmarkModel.rect = normalized(CGRect(
                    x: start.origin.x,
                    y: start.origin.y,
                    width: max(w, minSize / pageWidth),
                    height: max(h, minSize / pageHeight)
                ))
                onChange()
            }
            .onEnded { _ in
                dragStart = nil
            }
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
/// from the overlay's note chip). Edits bind straight into the model, so
/// dismissing — Done or swipe — keeps whatever is typed.
struct BookmarkNoteSheet: View {
    @Bindable var bookmark: BookmarkRect
    @Environment(\.dismiss) private var dismiss
    @FocusState private var noteFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MABookmark.ink)
                    Text("Page \(bookmark.pageIndex + 1) highlight")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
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
                    .frame(minHeight: 130)
                    .focused($noteFocused)
                Text("Why does this section need a second look?")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.outline)
                Spacer(minLength: 0)
            }
            .padding(18)
            .background(MAColor.surface)
            .navigationTitle("Section Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.primary)
                        .accessibilityIdentifier("noteDone")
                }
            }
            .onAppear {
                // Sheets resize around the keyboard; give the detent a beat
                // before stealing focus so the cursor doesn't jump.
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    noteFocused = true
                }
            }
        }
        .presentationDetents([.height(280), .medium])
    }
}
