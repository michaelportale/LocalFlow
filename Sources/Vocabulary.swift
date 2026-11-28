import Foundation

struct PersonalVocabulary {
    enum Failure: LocalizedError {
        case tooManyTerms(Int), invalidTerm, unsafePath, sourceTooLarge
        var errorDescription: String? {
            switch self {
            case .tooManyTerms(let count): return "There are \(count) unique phrases. Keep at most 100; nothing was saved."
            case .invalidTerm: return "Use one short phrase per line, at most 80 characters, without control characters."
            case .unsafePath: return "Vocabulary sources and the vocabulary file must be ordinary files or folders, not symbolic links."
            case .sourceTooLarge: return "The vocabulary source exceeds the bounded import size. Narrow the source before importing."
            }
        }
    }

    static let fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LocalFlow/vocabulary.txt")
    static func normalized(_ terms: [String]) throws -> [String] {
        var seen = Set<String>(), result: [String] = []
        for raw in terms {
            guard raw.rangeOfCharacter(from: .newlines) == nil,
                  raw.rangeOfCharacter(from: .controlCharacters.subtracting(.whitespaces)) == nil else { throw Failure.invalidTerm }
            let term = raw.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ").precomposedStringWithCanonicalMapping
            guard term.count <= 80 else { throw Failure.invalidTerm }
            if !term.isEmpty, seen.insert(term.lowercased()).inserted { result.append(term) }
        }
        guard result.count <= 100 else { throw Failure.tooManyTerms(result.count) }
        return result
    }

    static func load(from url: URL = fileURL) throws -> [String] {
        try rejectLink(url)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw Failure.unsafePath }
        guard (values.fileSize ?? 0) <= 65_536 else { throw Failure.sourceTooLarge }
        return try normalized(String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines))
    }

    static func save(_ terms: [String], to url: URL = fileURL) throws {
        let clean = try normalized(terms)
        try rejectLink(url)
        let directory = url.deletingLastPathComponent()
        try rejectLink(directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let text = clean.isEmpty ? "" : clean.joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func rejectLink(_ url: URL) throws {
        if (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink {
            throw Failure.unsafePath
        }
    }
    /// The notes folder that Import from notes scans, as a folder name in your home directory.
    /// Set it once with `defaults write local.michael.LocalFlow notesFolder "<folder>"`.
    static let notesFolderDefaultsKey = "notesFolder"
    static var notesURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(UserDefaults.standard.string(forKey: notesFolderDefaultsKey) ?? "Notes")
    }

    static func importCandidates(
        vaultURL: URL = notesURL,
        projectsURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects")
    ) throws -> [String] {
        for root in [vaultURL, projectsURL] {
            try rejectLink(root)
            guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw Failure.unsafePath }
        }
        var candidates: [String] = []
        var remainingEntries = 2_000
        func list(_ directory: URL) throws -> [URL] {
            let entries = try children(directory)
            remainingEntries -= entries.count
            guard remainingEntries >= 0 else { throw Failure.sourceTooLarge }
            return entries
        }
        func add(_ name: String) { if nameLike(name) { candidates.append(name) } }
        func note(_ url: URL) throws {
            guard url.pathExtension.lowercased() == "md" else { return }
            let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy: " - ")
            let name = parts.first == "GLE" ? parts.dropFirst().joined(separator: " - ") : parts[0]
            if nameLike(name) { add(name) }
            else if let title = try firstTitle(url) { add(title) }
        }

        // Import only stable names; dated logs, transactions and broad note prose are outside this scope.
        for folder in try list(vaultURL).filter({ $0.hasDirectoryPath }) {
            switch folder.lastPathComponent {
            case "Projects":
                for project in try list(folder).filter({ $0.hasDirectoryPath }) { add(project.lastPathComponent) }
            case "Areas":
                for area in try list(folder).filter({ $0.hasDirectoryPath }) {
                    for collection in try list(area).filter({ ["Players", "Teams"].contains($0.lastPathComponent) && $0.hasDirectoryPath }) {
                        for file in try list(collection).filter({ !$0.hasDirectoryPath }) { try note(file) }
                    }
                }
            case "Resources":
                for file in try list(folder).filter({ !$0.hasDirectoryPath }) { try note(file) }
            default: break
            }
        }
        for project in try list(projectsURL).filter({ $0.hasDirectoryPath }) {
            add(project.lastPathComponent)
            for readme in try list(project).filter({ ["readme.md", "readme.markdown"].contains($0.lastPathComponent.lowercased()) && !$0.hasDirectoryPath }) {
                if let title = try firstTitle(readme) { add(title) }
            }
        }
        return try normalized(candidates.sorted())
    }

    private static let excluded = Set(["archive", "archived", "node_modules", "vendor", "dependencies", "build", "dist", "target", "snapshots", "raw", "dumps", "exports", "imports", "attachments", "backups", "inbox", "logs", "journal", "correspondence", "emails"])

    private static func children(_ directory: URL) throws -> [URL] {
        try rejectLink(directory)
        let entries = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles])
        guard entries.count <= 512 else { throw Failure.sourceTooLarge }
        return try entries.filter { url in
            let name = url.lastPathComponent.lowercased()
            guard !name.hasPrefix("_"), !excluded.contains(name),
                  !["credential", "secret", "token", "transcript", ".pem", ".key", "service-account"].contains(where: name.contains) else { return false }
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
            return values.isSymbolicLink != true && (values.isDirectory == true || values.isRegularFile == true)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func firstTitle(_ url: URL) throws -> String? {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard (values.fileSize ?? 0) <= 262_144 else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 8_192), let text = String(data: data, encoding: .utf8) else { return nil }
        var frontmatter = false
        for (index, line) in text.components(separatedBy: .newlines).prefix(64).enumerated() {
            if index == 0 && line == "---" { frontmatter = true; continue }
            if frontmatter {
                if line == "---" { frontmatter = false }
                // Aliases are retrieval hints and may encode old misspellings; never auto-import them.
                continue
            }
            if line.hasPrefix("# ") { return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        }
        return nil
    }

    private static func nameLike(_ name: String) -> Bool {
        let words = name.split(separator: " ")
        guard !words.isEmpty, words.count <= 4, name.count <= 64,
              name.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || " '-’.".unicodeScalars.contains($0) }) else { return false }
        let generic = Set(["home", "next", "decisions", "log", "index", "readme", "agents", "study", "history", "directory", "review", "snapshot", "portfolio", "personal", "current", "state"])
        return words.allSatisfy { word in
            !generic.contains(word.lowercased()) && (word.first?.isUppercase == true || word.dropFirst().contains(where: \.isUppercase))
        }
    }
}
