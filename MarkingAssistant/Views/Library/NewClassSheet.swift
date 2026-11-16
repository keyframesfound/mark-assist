import SwiftData
import SwiftUI

/// Create — or rename and recolor — a class folder.
struct NewClassSheet: View {
    /// Pass a folder to edit it; leave nil to create a new one.
    var editing: ClassFolder?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query private var classFolders: [ClassFolder]

    @State private var name = ""
    @State private var colorHex = MAClassPalette.hexes[5]
    @FocusState private var nameFocused: Bool

    private var isEditing: Bool { editing != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Class Name", text: $name)
                        .focused($nameFocused)
                } header: {
                    Text("Name")
                } footer: {
                    Text("Example: S.4 Physics (A)")
                }
                Section {
                    folderPreview
                    colorGrid
                } header: {
                    Text("Folder Color")
                } footer: {
                    Text("The folder keeps this color in the library and sidebar.")
                }
            }
            .navigationTitle(isEditing ? "Edit Class" : "New Class")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditing ? "Save" : "Create") { save() }
                        .fontWeight(.semibold)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        // Medium is shorter than the sheet's content — the color grid
        // clipped. Full height only, like the Goodnotes create sheets.
        .presentationDetents([.large])
        .onAppear {
            if let editing {
                name = editing.name
                colorHex = editing.colorHex
            }
            nameFocused = !isEditing
        }
    }

    /// Live preview — the exact folder object the teacher is about to create.
    private var folderPreview: some View {
        HStack(spacing: 12) {
            FolderGlyphView(color: Color(hex: colorHex), hasPapers: false, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty ? "Class Name" : name)
                    .font(.maLabelMD)
                    .foregroundStyle(name.isEmpty ? MAColor.outline : MAColor.onSurface)
                    .lineLimit(1)
                Text("\(editing?.assignments.count ?? 0) item\((editing?.assignments.count ?? 0) == 1 ? "" : "s")")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
            Spacer()
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
    }

    private var colorGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 6), spacing: 12) {
            ForEach(MAClassPalette.hexes, id: \.self) { hex in
                Button {
                    colorHex = hex
                    MAHaptic.fire(.light)
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 34, height: 34)
                        if colorHex == hex {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(MAColor.onPrimary)
                        }
                    }
                    .overlay {
                        Circle()
                            .strokeBorder(
                                colorHex == hex ? Color(hex: hex) : .clear,
                                lineWidth: 2
                            )
                            .padding(-5)
                    }
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(colorHex == hex ? "Color \(hex), selected" : "Color \(hex)")
            }
        }
        .padding(.vertical, 6)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        if let editing {
            editing.name = trimmed
            editing.colorHex = colorHex
        } else {
            let folder = ClassFolder(
                name: trimmed,
                colorHex: colorHex,
                sortOrder: (classFolders.map(\.sortOrder).max() ?? -1) + 1
            )
            modelContext.insert(folder)
        }
        try? modelContext.save()
        MAHaptic.fire(.light)
        dismiss()
    }
}
