import SwiftUI
import UIKit

/// One row of a document's actions menu.
struct DocumentAction: Identifiable {
    let id = UUID()
    let title: String
    let systemImage: String
    var isDestructive = false
    let handler: () -> Void
}

// MARK: - Caption button

/// The tappable name under a folder or paper card.
///
/// Tapping the caption opens the item's actions menu — the visible,
/// discoverable counterpart to the buttons on the card itself. A long-press
/// on the artwork is a hidden gesture: nobody finds it, and on the shelf it
/// competes with dragging the shelf.
struct DocumentCaptionButton: View {
    let title: String
    let subtitle: String
    let actions: [DocumentAction]
    var accessibilityID: String?

    @State private var menuShown = false

    var body: some View {
        Button {
            menuShown = true
        } label: {
            DocumentTitleBlock(title: title, subtitle: subtitle, showsChevron: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens actions for this item")
        .accessibilityIdentifier(accessibilityID ?? "actions-\(title)")
        .popover(isPresented: $menuShown) {
            DocumentActionsMenu(title: title, actions: actions) { action in
                menuShown = false
                // Let the popover finish folding away before the action
                // presents anything of its own (a sheet, a confirmation).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    action.handler()
                }
            }
            .presentationCompactAdaptation(.popover)
            .presentationBackground(.clear)
        }
    }
}

/// Compact ellipsis handle for list rows: a row has no caption to tap, so its
/// actions live behind this button.
struct DocumentActionsIconButton: View {
    let title: String
    let actions: [DocumentAction]

    @State private var menuShown = false

    var body: some View {
        Button {
            menuShown = true
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(MAColor.onSurfaceVariant)
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Actions for \(title)")
        .accessibilityIdentifier("actionsIcon-\(title)")
        .popover(isPresented: $menuShown) {
            DocumentActionsMenu(title: title, actions: actions) { action in
                menuShown = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    action.handler()
                }
            }
            .presentationCompactAdaptation(.popover)
            .presentationBackground(.clear)
        }
    }
}

/// A card's name and its subtitle, sized for two title lines up front.
///
/// The date sits directly beneath the title — never pushed down to the second
/// line's height — while the block itself is always as tall as a two-line
/// title plus its subtitle. Cards therefore keep equal heights and even grid
/// gaps, and a long title simply wraps into the space that is already there.
struct DocumentTitleBlock: View {
    let title: String
    let subtitle: String
    var showsChevron = false

    private static let titleLineHeight =
        UIFont(name: "Manrope-SemiBold", size: 18)?.lineHeight ?? 22
    private static let subtitleLineHeight =
        UIFont(name: "PlusJakartaSans-Regular", size: 13)?.lineHeight ?? 17
    /// Two title lines + the 2pt title/subtitle gap + one subtitle line.
    private static let height =
        (titleLineHeight * 2 + 2 + subtitleLineHeight).rounded(.up) + 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(.maHeadlineSM)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if showsChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(MAColor.onSurfaceVariant)
                }
            }
            Text(subtitle)
                .font(.maBodySM)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .lineLimit(1)
                .multilineTextAlignment(.leading)
        }
        .frame(height: Self.height, alignment: .topLeading)
    }
}

// MARK: - Menu

/// A dark actions menu: the item's name in a header pill, actions in grouped
/// rounded cards, destructive rows in red at the bottom.
struct DocumentActionsMenu: View {
    let title: String
    let actions: [DocumentAction]
    let onSelect: (DocumentAction) -> Void

    private let cardFill = Color(hex: "1C1C1E")
    private let groupFill = Color(hex: "2C2C2E")
    private let headerFill = Color(hex: "3A3A3C")
    private let destructiveTint = Color(hex: "FF453A")
    private let separator = Color.white.opacity(0.14)

    private var regularActions: [DocumentAction] { actions.filter { !$0.isDestructive } }
    private var destructiveActions: [DocumentAction] { actions.filter(\.isDestructive) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(headerFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            if !regularActions.isEmpty {
                group(regularActions)
            }
            if !destructiveActions.isEmpty {
                group(destructiveActions)
            }
        }
        .padding(10)
        .frame(width: 304)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: .black.opacity(0.32), radius: 30, x: 0, y: 14)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("documentActionsMenu")
    }

    private func group(_ rows: [DocumentAction]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, action in
                Button {
                    onSelect(action)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: action.systemImage)
                            .font(.system(size: 20, weight: .regular))
                            .frame(width: 28, alignment: .center)
                        Text(action.title)
                            .font(.system(size: 19))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(action.isDestructive ? destructiveTint : Color.white)
                    .padding(.horizontal, 16)
                    .frame(height: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("action-\(action.title)")

                if index < rows.count - 1 {
                    Rectangle()
                        .fill(separator)
                        .frame(height: 0.5)
                        .padding(.leading, 58)
                }
            }
        }
        .background(groupFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - Delete confirmation

/// Centred destructive confirmation: title, consequence, Cancel + Delete.
struct DeleteConfirmationCard: View {
    let title: String
    let message: String
    let confirmTitle: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private let cardFill = Color(hex: "1C1C1E")
    private let buttonFill = Color(hex: "2C2C2E")
    private let destructiveTint = Color(hex: "FF453A")

    var body: some View {
        ZStack {
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .onTapGesture(perform: onCancel)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title)
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(message)
                        .font(.system(size: 18))
                        .foregroundStyle(Color.white.opacity(0.64))
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 12) {
                    button("Cancel", tint: .white, action: onCancel)
                    button(confirmTitle, tint: destructiveTint, action: onConfirm)
                }
            }
            .padding(24)
            .frame(maxWidth: 440)
            .background(cardFill, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 40, x: 0, y: 18)
            .padding(36)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deleteConfirmation")
    }

    private func button(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(buttonFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("deleteAction-\(title)")
    }
}

private struct DeleteConfirmationModifier<Item>: ViewModifier {
    @Binding var item: Item?
    let title: (Item) -> String
    let message: (Item) -> String
    let confirmTitle: (Item) -> String
    let onConfirm: (Item) -> Void

    func body(content: Content) -> some View {
        content
            .overlay {
                if let item {
                    DeleteConfirmationCard(
                        title: title(item),
                        message: message(item),
                        confirmTitle: confirmTitle(item),
                        onCancel: { self.item = nil },
                        onConfirm: {
                            self.item = nil
                            onConfirm(item)
                        }
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(.easeOut(duration: 0.16), value: item != nil)
    }
}

extension View {
    /// Presents the centred delete confirmation for `item`, if there is one.
    /// Every destructive action uses this — a `confirmationDialog` becomes a
    /// popover anchored to the tiny control that raised it.
    func deleteConfirmation<Item>(
        _ item: Binding<Item?>,
        title: @escaping (Item) -> String,
        message: @escaping (Item) -> String,
        confirmTitle: @escaping (Item) -> String,
        onConfirm: @escaping (Item) -> Void
    ) -> some View {
        modifier(
            DeleteConfirmationModifier(
                item: item,
                title: title,
                message: message,
                confirmTitle: confirmTitle,
                onConfirm: onConfirm
            )
        )
    }
}

/// Raises a delete confirmation just after the control that asked for it has
/// finished dismissing its own menu. Presenting straight from a menu button
/// is dropped by SwiftUI.
@MainActor
func presentDeleteConfirmation<Item>(_ value: Item, into binding: Binding<Item?>) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
        binding.wrappedValue = value
    }
}
