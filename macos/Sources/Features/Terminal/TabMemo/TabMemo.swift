import Foundation

/// Custom fork: what a tab is about, in his words, pictures and voice (his ask 2026-12-19: "I can forget what that tab is
/// doing"). Pure rules, tested without a window; the files are `TabMemoStore`'s.
///
/// One FOLDER per memo, and the folder says itself whom it belongs to (`card.json`: its conversations). There is no list
/// beside the folders that could be lost or point at the wrong one.
struct TabMemo: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable {
        enum Kind: String, Codable { case image, voice }
        var id = UUID()
        var kind: Kind
        /// In the memo's own folder.
        var file: String
        var addedAt: Date
        var seconds: Double?
        /// He took it out of the panel. 🔴 The file stays: nothing he made is ever deleted (ADR-0004).
        var removedAt: Date?
    }

    /// The Claude conversations it is about (the id `claude --resume` takes). Empty: a tab without Claude.
    var conversations: [String] = []
    /// The tab it was started in. Only counts while there is no conversation.
    var tab: String
    /// What the tab was called then, for whoever reads the file.
    var title: String?
    var createdAt: Date
    var updatedAt: Date
    var text = ""
    var items: [Item] = []

    var shown: [Item] { items.filter { $0.removedAt == nil } }
    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && shown.isEmpty }
}

/// Whose memo a tab shows: its conversation's, or its own while Claude never ran in it.
struct TabMemoOwner: Equatable {
    var conversation: String?
    var tab: String

    /// - running: in the tab now. - coming: on its way back after a restart; the tab is still a plain shell then.
    /// - last: ran here before. Not when it lives in another tab now.
    init(tab: String, running: String?, coming: String?, last: String?, lastIsElsewhere: Bool) {
        self.tab = tab
        conversation = running ?? coming ?? (lastIsElsewhere ? nil : last)
    }
}

/// Every memo, by the name of its folder.
struct TabMemoIndex: Equatable {
    var memos: [String: TabMemo] = [:]

    /// 🔴 Never a guess: the conversation's own memo, or the one written in this very tab before any conversation.
    func folder(for owner: TabMemoOwner) -> String? {
        if let id = owner.conversation, let folder = newest({ $0.conversations.contains(id) }) { return folder }
        return newest { $0.conversations.isEmpty && $0.tab == owner.tab }
    }

    /// Claude started in a tab that already had a memo: from now on it belongs to that conversation.
    /// Returns the folder when something changed.
    mutating func adopt(_ owner: TabMemoOwner) -> String? {
        guard let id = owner.conversation, let folder = folder(for: owner),
              memos[folder]?.conversations.contains(id) == false else { return nil }
        memos[folder]?.conversations.append(id)
        return folder
    }

    /// `/clear` gives the tab a new conversation. He can take the memo along; both conversations show it then.
    mutating func carry(_ folder: String, to owner: TabMemoOwner) {
        guard let id = owner.conversation, memos[folder]?.conversations.contains(id) == false else { return }
        memos[folder]?.conversations.append(id)
    }

    private func newest(_ fits: (TabMemo) -> Bool) -> String? {
        memos.filter { fits($0.value) }.max { ($0.value.updatedAt, $0.key) < ($1.value.updatedAt, $1.key) }?.key
    }

    /// "2026-12-19 windowdeck tab notes 3a259097": he can find it in Finder.
    static func folderName(title: String?, owner: TabMemoOwner, day: String, taken: (String) -> Bool) -> String {
        let letters = (title ?? "").unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        let words = String(String(letters).split(separator: " ").joined(separator: " ").prefix(40)).trimmingCharacters(in: .whitespaces)
        let tab = owner.tab.split(separator: ":").last.map(String.init) ?? owner.tab
        let id = String((owner.conversation ?? tab).filter { $0.isLetter || $0.isNumber }.prefix(8))
        let name = [day, words, id].filter { !$0.isEmpty }.joined(separator: " ")
        guard taken(name) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken($0) }!
    }
}
