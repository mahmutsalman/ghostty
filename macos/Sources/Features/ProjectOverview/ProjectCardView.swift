import SwiftUI
import UniformTypeIdentifiers

/// Custom fork (Slice 4): one card in the Project Overview grid, image-first.
///
/// The card leads with a picture because that is the whole point of the feature: with ten Claude
/// Code sessions open, a picture is recognisable at a glance and a paragraph of text is not. The
/// note survives as a one-line caption rather than the main event.
///
/// **Density.** The card was originally 340pt tall in a two-column grid, which fit four sessions on
/// screen out of ten — so the overview needed scrolling to do the one job it exists for. Everything
/// here is sized so a card stays recognisable at roughly half that height.
///
/// **Interaction note.** The card is deliberately *not* a `Button`. A card-wide button would
/// swallow every click headed for the note editor, the thumbnail strip and the image controls.
/// Activation targets are the header, the jump button, and a double-click on the hero image.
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
    let onAddFiles: ([URL]) -> Void

    @State private var isHoveringHero = false
    @State private var hoveredThumb: UUID?

    private var accent: Color {
        card.color.displayColor.map(Color.init) ?? Color(nsColor: .tertiaryLabelColor)
    }

    var body: some View {
        HStack(spacing: 0) {
            // The project color as a full-height bar. A tinted fill would fight the content for
            // contrast -- this palette is deliberately saturated (#ff1f1f, #00f5f5...).
            Rectangle()
                .fill(accent)
                .frame(width: 6)

            VStack(alignment: .leading, spacing: 7) {
                hero
                thumbnailStrip
                header
                noteEditor
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // maxWidth pins the card to its grid column so it can never push the column wider.
        .frame(maxWidth: .infinity, minHeight: 232, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(accent.opacity(0.07)))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isSelected ? accent : Color(nsColor: .separatorColor),
                    lineWidth: isSelected ? 2.5 : 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            loadDropped(from: providers)
        }
    }

    // MARK: - Hero

    @ViewBuilder
    private var hero: some View {
        ZStack {
            if let activeAttachment {
                // Motion plays only on the selected card: an unselected video is a poster frame, so
                // a grid of ten never runs ten decoders at once.
                SessionMediaView(attachment: activeAttachment, animates: isSelected)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 5) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text("⌘V to paste")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            Color(nsColor: .separatorColor),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            }
        }
        .frame(height: 112)
        .background(Color.black.opacity(0.18))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topTrailing) { heroControls }
        .overlay(alignment: .bottomLeading) { motionBadge }
        // Single click selects, double click jumps. The hero is the biggest target on the card, so
        // making a single click jump would make "click one, then arrow around" impossible.
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onActivate)
        .onTapGesture(perform: onSelect)
        .onHover { isHoveringHero = $0 }
    }

    /// Remove / reveal, revealed on hover over the hero.
    ///
    /// These exist because the only way to remove an image used to be a right-click on a thumbnail,
    /// and the thumbnail strip was hidden entirely for a session with just one image — so the most
    /// common case, "I pasted the wrong picture", had no visible way out at all.
    @ViewBuilder
    private var heroControls: some View {
        if let activeAttachment, isHoveringHero {
            HStack(spacing: 4) {
                heroButton("magnifyingglass", help: "Reveal in Finder") { onReveal(activeAttachment) }
                // Wording matters: this is the one control that could be mistaken for a delete.
                heroButton("trash", help: "Remove from this session — the file stays on disk") {
                    onRemove(activeAttachment)
                }
            }
            .padding(6)
        }
    }

    private func heroButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.black.opacity(0.55)))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Says out loud that a card is showing a still of something that moves, and that the terminal
    /// watermark behind it will be that still.
    @ViewBuilder
    private var motionBadge: some View {
        if let motion = activeAttachment?.motion {
            Text(motion == .gif ? "GIF" : "VIDEO")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(6)
                .help("Plays here. The watermark behind your terminal uses the still frame.")
        }
    }

    // MARK: - Thumbnail strip

    /// Always present, even for a single image or none at all — it carries the `+` button, and a
    /// strip that appears and disappears depending on how many images you have is exactly how the
    /// remove control became unreachable in the first place.
    private var thumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(attachments) { attachment in
                    thumbnail(attachment)
                }
                addButton
            }
            .padding(.vertical, 1)
        }
        .frame(height: 34)
    }

    private func thumbnail(_ attachment: ProjectAttachment) -> some View {
        let isActive = attachment.id == activeAttachment?.id
        return SessionMediaView(attachment: attachment, animates: false, usesThumbnail: true)
            .frame(width: 44, height: 30)
            .clipped()
            .background(Color.black.opacity(0.18))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(
                        isActive ? accent : Color(nsColor: .separatorColor),
                        lineWidth: isActive ? 2 : 1))
            // A per-thumbnail remove, so getting rid of image #4 doesn't mean making it active
            // first. Hover-revealed to keep the strip readable.
            .overlay(alignment: .topTrailing) {
                if hoveredThumb == attachment.id {
                    Button { onRemove(attachment) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white, .black.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    .help("Remove from this session — the file stays on disk")
                    .offset(x: 4, y: -4)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if attachment.motion != nil {
                    Image(systemName: "play.fill")
                        .font(.system(size: 6))
                        .foregroundStyle(.white)
                        .padding(2)
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .padding(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onPick(attachment) }
            .onHover { hoveredThumb = $0 ? attachment.id : (hoveredThumb == attachment.id ? nil : hoveredThumb) }
            .contextMenu {
                Button("Make Active") { onPick(attachment) }
                Button("Reveal in Finder") { onReveal(attachment) }
                Divider()
                Button("Remove from Session (keeps the file)") { onRemove(attachment) }
            }
            .help(attachment.caption ?? "")
    }

    /// Add from disk. ⌘V covers the clipboard; this covers "the GIF is in my Downloads folder",
    /// which is how most videos arrive.
    private var addButton: some View {
        Button(action: openPicker) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(
                            Color(nsColor: .separatorColor),
                            style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        }
        .buttonStyle(.plain)
        .help("Add images, GIFs or videos from disk")
    }

    private func openPicker() {
        onSelect()
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .gif, .movie, .mpeg4Movie, .quickTimeMovie]
        panel.prompt = "Add"
        panel.message = "Add images, GIFs or videos to this session"
        guard panel.runModal() == .OK else { return }
        onAddFiles(panel.urls)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(card.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                HStack(spacing: 5) {
                    Text(card.displayPath ?? "no working directory")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)

                    if card.splitCount > 1 {
                        Text("\(card.splitCount) splits")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor)))
                    }
                }
            }

            Spacer(minLength: 6)

            Button(action: onActivate) {
                Image(systemName: "arrow.forward.circle.fill")
                    .font(.system(size: 17))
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
                Text("note… (⌘⇧↩ for the full panel)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 7)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }

            TextEditor(text: $note)
                .font(.system(size: 11))
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .focused(focus, equals: card.id)
        }
        .frame(height: 38)
    }

    // MARK: - Drop

    /// File URLs are read **before** the bitmap, so a dropped `.gif` or `.mp4` is recognised as
    /// motion instead of being flattened to its first frame on the way in.
    private func loadDropped(from providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data,
                      let url = URL(dataRepresentation: data, relativeTo: nil)
                else { return }
                DispatchQueue.main.async { onAddFiles([url]) }
            }
            return true
        }

        if provider.canLoadObject(ofClass: NSImage.self) {
            _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                guard let image = object as? NSImage else { return }
                DispatchQueue.main.async { onDropImage(image) }
            }
            return true
        }

        return false
    }
}
