import SwiftUI

struct EntryProjectRow: View {
    @Environment(LedgerSession.self) private var session
    let entryID: String
    @Binding var issue: String?
    @State private var creating = false
    @State private var name = ""

    var body: some View {
        if case .ready(let snapshot) = session.state,
            let entry = snapshot.entries.first(where: { $0.id == entryID }),
            entry.kind == .expense, !entry.isReversed
        {
            let current = entry.classification?.projectID
            let selected = snapshot.projects.first { $0.id == current }
            FolioDivider(inset: 0)
            Menu {
                Button("新建项目", systemImage: "folder.badge.plus") {
                    name = ""
                    creating = true
                }
                if current != nil {
                    Button("移出项目", systemImage: "folder.badge.minus") { assign(nil) }
                }
                if !snapshot.projects.isEmpty {
                    Divider()
                    ForEach(snapshot.projects) { project in
                        Button {
                            if project.id != current { assign(project.id) }
                        } label: {
                            if project.id == current {
                                Label(project.name, systemImage: "checkmark")
                            } else {
                                Text(project.name)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text("所属项目").font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                    Spacer(minLength: 4)
                    Text(selected?.name ?? (current == nil ? "未选择" : "已归档项目"))
                        .font(.body.weight(.medium))
                        .foregroundStyle(selected == nil ? FolioTheme.secondaryText : FolioTheme.text)
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.medium)).foregroundStyle(FolioTheme.secondaryText)
                }
                .frame(minHeight: FolioLayout.minHit)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.saving)
            .accessibilityIdentifier("detail.project")
            .alert("新建项目", isPresented: $creating) {
                TextField("项目名称", text: $name)
                Button("新建并归入") { assign(nil, creating: name) }
                    .disabled(LedgerProject.normalizedName(name).isEmpty)
                Button("取消", role: .cancel) {}
            } message: {
                Text("创建后，这笔支出会计入新项目。")
            }
        }
    }

    private func assign(_ projectID: String?, creating name: String? = nil) {
        Task {
            do {
                try await session.save { store in
                    if let name {
                        try await store.addProject(name: name, assigningTo: entryID)
                    } else {
                        try await store.assignProject(entryID: entryID, projectID: projectID)
                    }
                }
            } catch {
                issue = messageForLedgerError(error)
            }
        }
    }
}
