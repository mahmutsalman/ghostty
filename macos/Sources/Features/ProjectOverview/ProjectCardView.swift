import SwiftUI

/// Custom fork (Slice 6): one big square in the Project Overview grid.
///
/// **Interaction note.** The card is deliberately *not* a `Button`. Once the note becomes editable
/// (Slice 6 step 3) a card-wide button would swallow every click headed for the text editor. The
/// activation targets are the header region and the chevron only; the note area belongs to the note.
struct ProjectCardView: View {
    let card: ProjectCard
    @Binding var note: String
    let isSelected: Bool
    var focus: FocusState<UUID?>.Binding
    let onActivate: () -> Void

    private var accent: Color {
        card.color.displayColor.map(Color.init) ?? Color(nsColor: .tertiaryLabelColor)
    }

    var body: some View {
        HStack(spacing: 0) {
            // The project color as a full-height bar. A tinted fill would fight the note text for
            // contrast -- this palette is deliberately saturated (#ff1f1f, #00f5f5...).
            Rectangle()
                .fill(accent)
                .frame(width: 8)

            VStack(alignment: .leading, spacing: 10) {
                header
                Divider()
                noteEditor
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 300, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(accent.opacity(0.07)))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isSelected ? accent : Color(nsColor: .separatorColor),
                    lineWidth: isSelected ? 3 : 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title)
                    .font(.system(size: 22, weight: .semibold))
                    .lineLimit(2)
                    .foregroundStyle(.primary)

                HStack(spacing: 6) {
                    Text(card.displayPath ?? "no working directory")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)

                    if card.splitCount > 1 {
                        Text("\(card.splitCount) splits")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor)))
                    }
                }
            }

            Spacer(minLength: 8)

            Button(action: onActivate) {
                Image(systemName: "arrow.forward.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
            .help("Switch to this terminal")
        }
        // The whole header is the activation target, so you don't have to hit the small chevron.
        .contentShape(Rectangle())
        .onTapGesture(perform: onActivate)
    }

    @ViewBuilder
    private var noteEditor: some View {
        if card.hasWorkingDirectory {
            ZStack(alignment: .topLeading) {
                // TextEditor has no placeholder, so fake one behind it. Hidden as soon as there's
                // text, and non-interactive so it never eats a click meant for the editor.
                if note.isEmpty {
                    Text("What were you doing here?")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $note)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    // ⌘Return-to-jump while editing is handled in ProjectOverviewWindow.keyDown:
                    // SwiftUI's onKeyPress is macOS 14+ and this app deploys to 13.0.
                    .focused(focus, equals: card.id)
            }
            .frame(maxHeight: .infinity)
        } else {
            // Honest degradation: pwd comes from OSC 7, so a raw ssh session or
            // `shell-integration = none` has nowhere to anchor a note.
            Label("No working directory reported — notes need shell integration",
                  systemImage: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
