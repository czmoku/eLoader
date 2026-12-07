import Foundation
import MinimuxerCommon

enum PairingFileError: LocalizedError {
    case missing

    var errorDescription: String? {
        switch self {
        case .missing:
            return "No pairing file has been imported."
        }
    }
}

final class StoredPairingFile {
    static let shared = StoredPairingFile()

    private let fileManager = FileManager.default
    private let storageDirectory: URL

    init(directory: URL? = nil) {
        if let directory {
            self.storageDirectory = directory
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.storageDirectory = base.appendingPathComponent("Pairing", isDirectory: true)
        }
        for legacy in ["PairingFile_Lockdown.plist", "PairingFile_RemoteRP.plist"] {
            try? fileManager.removeItem(at: storageDirectory.appendingPathComponent(legacy))
        }
        UserDefaults.standard.removeObject(forKey: "Loader.Pairing.savedProtocol")
    }

    private var fileURL: URL {
        storageDirectory.appendingPathComponent("PairingFile.plist")
    }

    var savedProtocol: PairingProtocol? {
        guard let content = try? contents() else { return nil }
        return try? PairingFileParser.parse(content: content).mode
    }

    var exists: Bool {
        fileManager.fileExists(atPath: fileURL.path)
    }

    func contents() throws -> String {
        guard exists else { throw PairingFileError.missing }
        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        guard !contents.isEmpty else { throw PairingFileError.missing }
        return contents
    }

    @discardableResult
    func importFromFile(at url: URL) throws -> PairingProtocol {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isScoped { url.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: url)
        guard let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let parsed = try PairingFileParser.parse(content: content)

        try fileManager.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
        return parsed.mode
    }

    func remove() {
        try? fileManager.removeItem(at: fileURL)
    }
}
