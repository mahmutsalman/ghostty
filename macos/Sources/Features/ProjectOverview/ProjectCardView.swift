import SwiftUI
import UniformTypeIdentifiers

/// Custom fork (Slice 4): one big square in the Project Overview grid, image-first.
///
/// The card leads with a picture because that is the whole point of the feature: with ten Claude
/// Code sessions open, a picture is recognisable at a glance and a paragraph of text is not. The
/// note survives as a one-line caption rather than the main event.
///
/// **Interaction note.** The card is deliberately *not* a `Button`. A card-wide button would
/// swallow every click headed for the note editor and for the thumbnail strip. Activation targets
/// are the header, the chevron, and a double-click on the hero image.
struct ProjectCardView: View {
    let card: ProjectCard
    @Binding var note: String
    let isSelected: Bool
    var focus: FocusState<UUID?>.Binding
    let attachments: [ProjectAttachment]
    let activeAttachment: ProjectAttachment?
    let onActivate: () -> Void
    let onSelect: () -> Void
    let onPick: (ProjectAttachment) -> Void
    let onRemove: (ProjectAttachment) -> Void
    let onReveal: (ProjectAttachment) -> Void
    let onDropImage: (NSImage) -> Void

    private var accent: Color {
        card.color.displayColor.map(Color.init) ?? Color(nsColor: .tertiaryLabelColor)
    }

    var body: some View {
        HStack(spacing: 0) {
            // The project color as a full-height bar. A tinted fill would fight the content for
            // contrast -- this palette is deliberately saturated (#ff1f1f, #00f5f5...).
            Rectangle()
                .fill(accent)
                .frame(width: 8)

            VStack(alignment: .leading, spacing: 10) {
                hero
                if attachments.count > 1 { thumbnailStrip }
                header
                noteEditor
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // maxWidth pins the card to its grid column so it can never push the column wider.
        .frame(maxWidth: .infinity, minHeight: 340, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(accent.opacity(0.07)))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isSelected ? accent : Color(nsColor: .separatorColor),
                    lineWidth: isSelected ? 3 : 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            loadDroppedImage(from: providers)
        }
    }

    // MARK: - Hero

    @ViewBuilder
    private var hero: some View {
        ZStack {
            if let activeAttachment,
               let image = SessionImageStore.shared.image(for: activeAttachment) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text("⌘V to paste an image")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            Color(nsColor: .separatorColor),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            }
        }
        .frame(height: 170)
        .background(Color.black.opacity(0.18))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        // Single click selects, double click jumps. The hero is now the biggest target on the
        // card, so making a single click jump would make "click one, then arrow around" impossible.
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onActivate)
        .onTapGesture(perform: onSelect)
    }

    // MARK: - Thumbnail strip

    private var thumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    thumbnail(attachment)
                }
            }
            .padding(.vertical, 1)
        }
        .frame(height: 40)
    }

    private func thumbnail(_ attachment: ProjectAttachment) -> some View {
        let isActive = attachment.id == activeAttachment?.id
        return Group {
            if let image = SessionImageStore.shared.thumbnail(for: attachment) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                // The JSON entry outlived its file. Show a placeholder rather than nothing, so it
                // is obvious which image is missing instead of the strip silently getting shorter.
                Image(systemName: "questionmark.square.dashed")
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 52, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(
                    isActive ? accent : Color(nsColor: .separatorColor),
                    lineWidth: isActive ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { onPick(attachment) }
        .contextMenu {
            Button("Make Active") { onPick(attachment) }
            Button("Reveal in Finder") { onReveal(attachment) }
            Divider()
            // Wording matters: this is the one control that could be mistaken for a delete.
            Button("Remove from Session (keeps the file)") { onRemove(attachment) }
        }
        .help(attachment.caption ?? "")
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                HStack(spacing: 6) {
                    Text(card.displayPath ?? "no working directory")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)

                    if card.splitCount > 1 {
                        Text("\(card.splitCount) splits")
                            .font(.system(size: 10))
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

    // MARK: - Note

    /// Demoted to a caption. Still a real editor so Tab-to-focus and the ⌘Return-to-jump path in
    /// `ProjectOverviewWindow` keep working unchanged.
    private var noteEditor: some View {
        ZStack(alignment: .topLeading) {
            // TextEditor has no placeholder, so fake one behind it. Non-interactive so it never
            // eats a click meant for the editor.
            if note.isEmpty {
                Text("note…")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }

            TextEditor(text: $note)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .focused(focus, equals: card.id)
        }
        .frame(height: 52)
    }

    // MARK: - Drop

    private func loadDroppedImage(from providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        if provider.canLoadObject(ofClass: NSImage.self) {
            _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                guard let image = object as? NSImage else { return }
                DispatchQueue.main.async { onDropImage(image) }
            }
            return true
        }

        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            guard let data,
                  let path = String(data: data, encoding: .utf8),
                  let url = URL(string: path),
                  let image = NSImage(contentsOf: url)
            else { return }
            DispatchQueue.main.async { onDropImage(image) }
        }
        return true
    }
}
