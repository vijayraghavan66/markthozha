import Foundation
import ThozhaCore

// Explicit, offline backup utility. Never reads Keychain or runs restore into
// the live application directory. Paths are supplied by the caller.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8)); exit(2)
}
let args = CommandLine.arguments
func show(_ summary: BackupArchive.Summary) {
    print("Files: \(summary.files.joined(separator: ", ")); content bytes: \(summary.totalBytes)")
    print("Backup contains private plaintext. Store and transfer it securely.")
}
do {
    guard args.count >= 2 else { fail("Usage: thozha-backup export <data-dir> <new-backup> | inspect <backup> | restore <backup> <new-directory>") }
    switch args[1] {
    case "export":
        guard args.count == 4 else { fail("export <data-dir> <new-backup>") }
        show(try BackupArchive.export(from: URL(fileURLWithPath: args[2]), to: URL(fileURLWithPath: args[3])))
    case "inspect":
        guard args.count == 3 else { fail("inspect <backup>") }
        show(try BackupArchive.inspect(URL(fileURLWithPath: args[2])))
    case "restore":
        guard args.count == 4 else { fail("restore <backup> <new-directory>") }
        show(try BackupArchive.restore(URL(fileURLWithPath: args[2]), to: URL(fileURLWithPath: args[3])))
        print("Review the restored data before any manual migration; close Thozha before replacing live data.")
    default: fail("Unknown command.")
    }
} catch { fail(error.localizedDescription) }
