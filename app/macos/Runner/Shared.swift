import Foundation

typealias FileBookmarkData = Data

/**
 The items that the share extension hands over to the main app.

 The share extension writes them to a file in its own container and opens that file with the main app. Launch Services passes access to the file along, so the app and the extension do not need a shared app group container.

 - Tag: share-handoff
 */
struct ShareHandoff: Codable {
    static let fileExtension = "localsendshare"

    /// Handoff files that the main app never picked up are removed after this time.
    private static let maxAge: TimeInterval = 60 * 60

    var files: [FileBookmarkData]
    var strings: [String]

    private static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ShareHandoff", isDirectory: true)
    }

    /// Writes the handoff to a new file. Called by the share extension.
    func write() throws -> URL {
        let directory = ShareHandoff.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        ShareHandoff.removeStaleFiles(in: directory)

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let url = directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ShareHandoff.fileExtension)
        try encoder.encode(self).write(to: url, options: .atomic)
        return url
    }

    /// Reads the handoff at the given URL and deletes the file. Called by the main app.
    /// - Returns: `nil` if the URL does not point to a handoff file. The file is left untouched in that case.
    static func consume(at url: URL) -> ShareHandoff? {
        guard url.isFileURL, url.pathExtension == fileExtension,
              let data = try? Data(contentsOf: url),
              let handoff = try? PropertyListDecoder().decode(ShareHandoff.self, from: data) else {
            return nil
        }
        try? FileManager.default.removeItem(at: url)
        return handoff
    }

    private static func removeStaleFiles(in directory: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, Date().timeIntervalSince(modified) > maxAge {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

/**
 Creates a  minimal bookmark for a given file URL.
 
 That allows the main app to access the file as a "User Selected File" later. Otherwise, the file will be successfully selected but an attempt to send it (that is, actually read it) will fail.
 
 - Important: We intentionally avoid creating a security-scoped bookmark (`.withSecurityScope` option) here, as security-scoped bookmarks cannot be transferred between apps or app extensions.
 - See:
 - - [Open Radar: Security scoped bookmarks don't work with app groups](https://openradar.appspot.com/43055392)
 - - [Reply from Apple DTS in Apple Developer Forums: Share security scoped bookmark in app group? (Alternative Answer)](https://developer.apple.com/forums/thread/66259?answerId=336402022#336402022)
 - - [Detailed instructions in Apple Developer Forums: Share security scoped bookmark in app group? (Alternative Answer)](https://developer.apple.com/forums/thread/66259?answerId=278355022#278355022)
 
 - Note: The main app and the sharing plugin must have
 The same level of "User Selected File" permission (Read Only or Read/Write)
 
 - Tag: create-bookmark-func
 */
func createBookmarkForFile(at url: URL) -> FileBookmarkData? {
    do {
        return try (url as NSURL).bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    } catch {
        print("Failed to create bookmark for \(url): \(error)")
        return nil
    }
}
