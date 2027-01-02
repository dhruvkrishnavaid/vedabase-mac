import CoreText
import SQLite3
import SwiftUI

/// Where the books are: inside the app, or added by the reader and kept in Application Support.
/// Either way the folder holds library.db, VedaBase's fonts, and maybe covers/ and pictures/.
enum LibraryFiles {
    private static let added = URL.applicationSupportDirectory.appending(path: "VedaBase Reader", directoryHint: .isDirectory)
    nonisolated(unsafe) private(set) static var folder = [Bundle.main.resourceURL, added].compactMap { $0 }.first(where: isLibrary)

    static func file(_ name: String) -> URL? {
        guard let url = folder?.appending(path: name), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The Devanagari and Bengali in the export are drawn with VedaBase's own fonts.
    static func registerFonts() {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension.lowercased() == "ttf" { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
    }

    static func isLibrary(_ folder: URL) -> Bool {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(folder.appending(path: "library.db").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
        // Every table the app reads, so an older or broken library is turned away here.
        return ["book", "chapter", "block", "search", "verse", "sounds", "meaning", "word"].allSatisfy { table in
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            return sqlite3_prepare_v2(db, "SELECT 1 FROM \(table) LIMIT 1", -1, &statement, nil) == SQLITE_OK
                && sqlite3_step(statement) == SQLITE_ROW
        }
    }

    struct NotALibrary: LocalizedError {
        var errorDescription: String? { "That folder isn’t a VedaBase library." }
        var recoverySuggestion: String? { "Choose the folder named “VedaBase Library”, with library.db in it." }
    }

    /// Copies a library into Application Support, so the original can be moved or deleted.
    static func add(_ source: URL) throws {
        guard isLibrary(source) else { throw NotALibrary() }
        let files = FileManager.default
        let parent = added.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let copy = parent.appending(path: ".VedaBase Reader \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: copy) }
        try files.createDirectory(at: copy, withIntermediateDirectories: true)
        for item in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        where ["library.db", "covers", "pictures"].contains(item.lastPathComponent) || item.pathExtension.lowercased() == "ttf" {
            try files.copyItem(at: item, to: copy.appending(path: item.lastPathComponent))
        }
        if files.fileExists(atPath: added.path) {
            _ = try files.replaceItemAt(added, withItemAt: copy)
        } else {
            try files.moveItem(at: copy, to: added)
        }
        folder = added
    }
}

/// Shown when the app comes without books.
struct WelcomeView: View {
    let done: () -> Void
    @State private var choosing = false
    @State private var copying = false
    @State private var targeted = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
            Text("Add Your Library").font(.system(.largeTitle, design: .serif, weight: .semibold))
            Text("The books aren’t part of this download. Choose your “VedaBase Library” folder, or drop it here. You only do this once.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
            Button("Choose Folder…") { choosing = true }
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).disabled(copying).padding(.top, 8)
            Link("How to make a library", destination: URL(string: "https://github.com/dhruvkrishnavaid/vedabase-mac#make-a-library")!)
                .font(.callout)
            Group {
                if copying { ProgressView("Copying the books…").controlSize(.small) }
                if let problem { Text(problem).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 400) }
            }
            .frame(minHeight: 36)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(targeted ? Color.saffron.opacity(0.1) : .clear)
        .tint(.saffron)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): add(url)
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !copying, let url = urls.first else { return false }
            add(url)
            return true
        } isTargeted: { targeted = $0 }
    }

    private func add(_ url: URL) {
        copying = true
        problem = nil
        Task {
            let failure = await Task.detached { () -> String? in
                do { try LibraryFiles.add(url) } catch {
                    let hint = (error as? LocalizedError)?.recoverySuggestion
                    return [error.localizedDescription, hint].compactMap { $0 }.joined(separator: " ")
                }
                return nil
            }.value
            copying = false
            problem = failure
            if failure == nil { done() }
        }
    }
}
