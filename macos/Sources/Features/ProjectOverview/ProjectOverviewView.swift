import SwiftUI

/// Custom fork (Slice 6): the Project Overview grid.
///
/// Two columns of very large cards, scrolling vertically. The cards stay big as the tab count grows
/// rather than shrinking to fit — the whole point is that each one holds a readable note.
struct ProjectOverviewView: View {
    @EnvironmentObject private var viewModel: ProjectOverviewViewModel

    private let columns = [
        GridItem(.flexible(), spacing: 20),
        GridItem(.flexible(), spacing: 20),
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if viewModel.cards.isEmpty {
                empty
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(viewModel.cards) { card in
                            ProjectCardView(
                                card: card,
                                noteText: viewModel.noteText(for: card),
                                onActivate: { viewModel.jump(to: card) })
                        }
                    }
                    .padding(24)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Project Overview")
                .font(.system(size: 15, weight: .semibold))

            Text("\(viewModel.cards.count) terminal\(viewModel.cards.count == 1 ? "" : "s")")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            Spacer()

            Text("esc to close")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        // Leave room for the traffic lights: the titlebar is transparent and the title hidden, so
        // this row sits underneath them.
        .padding(.top, 30)
        .padding(.bottom, 12)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("No open terminals")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
