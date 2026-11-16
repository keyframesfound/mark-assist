import SwiftData
import SwiftUI

/// Grid of assignments inside one class folder, pushed from the library shell.
struct ClassGridView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let folder: ClassFolder

    @State private var newAssignmentPresented = false
    @State private var assignmentToEdit: Assignment?
    @State private var assignmentToDelete: Assignment?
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
        .confirmationDialog(
            "Delete “\(assignmentToDelete?.title ?? "")”?",
            isPresented: deleteDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Delete Assignment", role: .destructive) {
                if let assignment = assignmentToDelete {
                    delete(assignment)
                }
            }
        } message: {
            Text("The assignment, its student papers, and all marks are permanently deleted.")
        }
    }

    private var deleteDialogPresented: Binding<Bool> {
        Binding(
            get: { assignmentToDelete != nil },
            set: { if !$0 { assignmentToDelete = nil } }
        )
    }

    @ViewBuilder
    private func gridCell(for assignment: Assignment) -> some View {
        NavigationLink {
            AssignmentDetailGridView(assignment: assignment)
        } label: {
            GNAssignmentCard(assignment: assignment)
        }
        .buttonStyle(.pressable)
        .contextMenu {
            Button {
                assignmentToEdit = assignment
            } label: {
                Label("Edit Details", systemImage: "pencil")
            }
            Button(role: .destructive) {
                assignmentToDelete = assignment
            } label: {
                Label("Delete Assignment", systemImage: "trash")
            }
        }
    }

    private func delete(_ assignment: Assignment) {
        FileStorageManager.shared.removeAssignment(assignment.id)
        modelContext.delete(assignment)
        try? modelContext.save()
        MAHaptic.fire(.warning)
    }
}
