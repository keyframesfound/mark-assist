import SwiftData
import SwiftUI

/// Grid of assignments inside one class folder, pushed from the library shell.
struct ClassGridView: View {
    @EnvironmentObject private var shell: LibraryShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let folder: ClassFolder

    @State private var newAssignmentPresented = false
    @State private var assignmentToEdit: Assignment?
    /// Same bookmark-observation bump as the Documents home (cards show
    /// bookmark count capsules).
    @State private var bookmarkRevision = 0

    private var assignments: [Assignment] {
        folder.assignments.sorted { $0.createdAt < $1.createdAt }
    }

    var body: some View {
        Group {
            if assignments.isEmpty {
                EmptyStateView(
                    symbol: "square.and.pencil",
                    title: "No Assignments Yet",
                    message: "Add work from your Google Drive folder — the blank version, marking scheme, and student PDFs import together and marking starts by itself.",
                    actionTitle: "Add Work",
                    action: { newAssignmentPresented = true }
                )
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 168, maximum: 184), spacing: 22)],
                        spacing: 28
                    ) {
                        ForEach(assignments) { assignment in
                            gridCell(for: assignment)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                }
            }
        }
        .background(MAColor.surface)
        .onReceive(NotificationCenter.default.publisher(for: .bookmarkStoreChanged)) { _ in
            bookmarkRevision += 1
        }
        .navigationTitle(folder.name)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { SidebarRevealButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    newAssignmentPresented = true
                } label: {
                    Label("Add Work", systemImage: "plus")
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(MAColor.primary, in: Capsule())
                        .shadow(color: MAColor.primary.opacity(0.2), radius: 6, x: 0, y: 2)
                }
                .accessibilityIdentifier("classAddWork")
            }
        }
        .sheet(isPresented: $newAssignmentPresented) {
            NewAssignmentWizardSheet(folder: folder)
        }
        .sheet(item: $assignmentToEdit) { assignment in
            AssignmentEditorSheet(mode: .edit(assignment))
        }
    }

    private func gridCell(for assignment: Assignment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                AssignmentDetailGridView(assignment: assignment)
            } label: {
                PaperGlyphView(
                    image: AssignmentThumbnails.firstPage(for: assignment),
                    width: 144
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.pressable)
            .accessibilityIdentifier("assignmentCard-\(assignment.title)")

            DocumentCaptionButton(
                title: assignment.title,
                subtitle: assignment.cardSubtitle,
                actions: [
                    DocumentAction(title: "Edit Details", systemImage: "pencil") {
                        assignmentToEdit = assignment
                    },
                    DocumentAction(title: "Delete Assignment", systemImage: "trash", isDestructive: true) {
                        shell.requestDelete(.assignment(assignment))
                    }
                ],
                accessibilityID: "assignmentActions-\(assignment.title)"
            )
        }
    }
}
