import SwiftUI

/// How the library lays its cards out.
enum LibraryLayout: String, CaseIterable, Identifiable {
    case grid
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: "Grid"
        case .list: "List"
        }
    }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }
}

/// What the library's Recent Work stream is ordered by.
enum LibrarySortField: String, CaseIterable, Identifiable {
    case dateCreated = "date_created"
    case lastModified = "last_modified"
    case name
    case type

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateCreated: "Date Created"
        case .lastModified: "Last Modified"
        case .name: "Name"
        case .type: "Type"
        }
    }

    var symbol: String {
        switch self {
        case .dateCreated: "calendar"
        case .lastModified: "clock.arrow.circlepath"
        case .name: "textformat.abc"
        case .type: "square.stack.3d.up"
        }
    }
}

/// The Format button beside "+ New": Select Items, Grid/List, and the sort
/// order (field + direction).
struct LibraryFormatButton: View {
    @Binding var layout: LibraryLayout
    @Binding var sortField: LibrarySortField
    @Binding var ascending: Bool
    let onSelectItems: () -> Void

    var body: some View {
        Menu {
            Button(action: onSelectItems) {
                Label("Select Items", systemImage: "checkmark.circle")
            }

            Section("Layout") {
                Picker("Layout", selection: $layout) {
                    ForEach(LibraryLayout.allCases) { option in
                        Label(option.title, systemImage: option.symbol).tag(option)
                    }
                }
                .pickerStyle(.inline)
            }

            Section("Sort By") {
                Picker("Sort By", selection: $sortField) {
                    ForEach(LibrarySortField.allCases) { field in
                        Label(field.title, systemImage: field.symbol).tag(field)
                    }
                }
                .pickerStyle(.inline)

                // Tapping flips the order of whichever field is selected.
                Button {
                    ascending.toggle()
                } label: {
                    Label(
                        ascending ? "Ascending" : "Descending",
                        systemImage: ascending ? "chevron.up" : "chevron.down"
                    )
                }
            }
        } label: {
            Image(systemName: layout.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MAColor.onSurfaceVariant)
                .frame(width: 38, height: 38)
                .background(MAColor.surfaceLowest, in: Circle())
                .overlay {
                    Circle().strokeBorder(MAColor.paperSeam, lineWidth: 1)
                }
                .maElevation(.card)
        }
        .accessibilityLabel("Format")
        .accessibilityIdentifier("libraryFormat")
    }
}

/// Bottom bar shown while selecting items: count, select-all, delete, done.
struct LibrarySelectionBar: View {
    let count: Int
    let onSelectAll: () -> Void
    let onDelete: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text("\(count) selected")
                .font(.maLabelMD.monospacedDigit())
                .foregroundStyle(MAColor.onSurface)

            Spacer(minLength: 8)

            Button("Select All", action: onSelectAll)
                .font(.maLabelMD)
                .foregroundStyle(MAColor.primary)

            Button(role: .destructive, action: onDelete) {
                Text("Delete")
                    .font(.maLabelMD)
            }
            .disabled(count == 0)

            Button("Done", action: onDone)
                .font(.maLabelMD.weight(.semibold))
                .foregroundStyle(MAColor.primary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(MAColor.surfaceLowest, in: Capsule())
        .overlay {
            Capsule().strokeBorder(MAColor.paperSeam, lineWidth: 1)
        }
        .maElevation(.floating)
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .accessibilityIdentifier("librarySelectionBar")
    }
}

/// A selected/unselected check disc for selection mode.
struct LibrarySelectionBadge: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(isSelected ? MAColor.primary : MAColor.outline)
            .background(
                Circle()
                    .fill(MAColor.surfaceLowest)
                    .padding(2)
            )
            .padding(8)
            .accessibilityHidden(true)
    }
}
