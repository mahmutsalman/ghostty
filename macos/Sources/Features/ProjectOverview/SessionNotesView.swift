import SwiftUI

/// Custom fork: the contents of the ⌘⇧↩ notes panel.
///
/// One session, one big editor. Everything that could compete with the text for space is a single
/// row: the images are a strip you can click to change which one marks the session, and anything
/// more involved than that is a trip to ⌘⇧O.
struct SessionNotesView: View {
    @EnvironmentObject private var model: SessionNotesModel
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            editor
            if !model.attachments.isEmpty {
                Divider()
                imageStrip
            }
            Divider()
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        // The panel exists to be typed in, so put the caret in the editor on open rather than
        // making him click into it first.
        .onAppear { editorFocused = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Image(systemName: model.isProject ? "folder.fill" : "macwindow")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(model.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Spacer()
            }
            Text(model.subtitle)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 18)
        // Clears the traffic lights: the titlebar is transparent and the title hidden.
        .padding(.top, 28)
        .padding(.bottom, 10)
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if model.text.isEmpty {
                Text("What is this project, and where did you leave it?")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 14)
                    .padding(.leading, 21)
                    .allowsHitTesting(false)
            }

            TextEditor(text: $model.text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .focused($editorFocused)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Which picture marks this session. Clicking one changes the watermark behind the terminal
    /// immediately — the same action as ⌘B, just aimed rather than stepped.
    private var imageStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.attachments) { attachment in
                    SessionMediaView(attachment: attachment, animates: false, usesThumbnail: true)
                        .frame(width: 52, height: 34)
                        .clipped()
                        .background(Color.black.opacity(0.18))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(
                                    attachment.id == model.activeID
                                        ? Color.accentColor
                                        : Color(nsColor: .separatorColor),
                                    lineWidth: attachment.id == model.activeID ? 2 : 1))
                        .contentShape(Rectangle())
                        .onTapGesture { model.setActive(attachment) }
                        .help("Use this image for the session")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Open Overview (⌘⇧O)") { model.openOverview() }
                .buttonStyle(.link)
                .font(.system(size: 11))

            Spacer()

            if let updatedAt = model.updatedAt {
                Text("saved \(updatedAt, style: .relative) ago")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            Text("esc to close")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }
}
