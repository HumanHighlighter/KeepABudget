import SwiftUI
import UniformTypeIdentifiers

/// Wraps the exported JSON so it can be handed to SwiftUI's .fileExporter,
/// which opens the system's document picker — letting the user save the
/// backup somewhere outside the app's own sandbox (Files, iCloud Drive,
/// etc.). A file saved that way survives the app being deleted; anything
/// inside the app's own container (including the auto-backup in Documents)
/// does not.
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
