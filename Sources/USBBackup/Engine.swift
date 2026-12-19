import Foundation
import AppKit
import UserNotifications

// MARK: - Settings model

struct SourceFolder: Codable, Hashable {
    var path: String
    var name: String { (path as NSString).lastPathComponent }
}

struct Marker: Codable {
    static let fileName = ".usbbackup-target"
    var app: String
    var token: String
    var created: Date
    var version: Int
}

struct BackupJob: Codable, Identifiable {
    var id: UUID = UUID()
    var enabled: Bool = true
    var token: String = UUID().uuidString
    var volumeName: String = ""
    var volumeUUID: String? = nil
    var destinationFolder: String = "Backups"
    var copiesToKeep: Int = 3
    var ejectWhenDone: Bool = true
    var sources: [SourceFolder] = []
    var excludes: [String] = [".DS_Store", ".Trashes", ".fseventsd", ".Spotlight-V100"]
    var createdAt: Date = Date()
    var lastRun: Date? = nil
    var lastResult: String? = nil
    var lastSucceeded: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, enabled, token, volumeName, volumeUUID, destinationFolder, copiesToKeep, ejectWhenDone
        case sources, excludes, createdAt, lastRun, lastResult, lastSucceeded
    }

    init() {}

    // Read whatever is in the settings file, and use a sensible default for
    // anything that is missing (so older settings files still load).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        token = try container.decodeIfPresent(String.self, forKey: .token) ?? UUID().uuidString
        volumeName = try container.decodeIfPresent(String.self, forKey: .volumeName) ?? ""
        volumeUUID = try container.decodeIfPresent(String.self, forKey: .volumeUUID)
        destinationFolder = try container.decodeIfPresent(String.self, forKey: .destinationFolder) ?? "Backups"
        copiesToKeep = try container.decodeIfPresent(Int.self, forKey: .copiesToKeep) ?? 3
        ejectWhenDone = try container.decodeIfPresent(Bool.self, forKey: .ejectWhenDone) ?? true
        sources = try container.decodeIfPresent([SourceFolder].self, forKey: .sources) ?? []
        excludes = try container.decodeIfPresent([String].self, forKey: .excludes)
            ?? [".DS_Store", ".Trashes", ".fseventsd", ".Spotlight-V100"]
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastRun = try container.decodeIfPresent(Date.self, forKey: .lastRun)
        lastResult = try container.decodeIfPresent(String.self, forKey: .lastResult)
        lastSucceeded = try container.decodeIfPresent(Bool.self, forKey: .lastSucceeded) ?? false
    }
}

struct AppConfig: Codable {
    var jobs: [BackupJob] = []
    var notifyOnFinish: Bool = true

    enum CodingKeys: String, CodingKey {
        case jobs, notifyOnFinish
    }

    init() {}

    // Tolerant: a missing key just falls back to the default instead of
    // throwing away the whole settings file.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        jobs = try container.decodeIfPresent([BackupJob].self, forKey: .jobs) ?? []
        notifyOnFinish = try container.decodeIfPresent(Bool.self, forKey: .notifyOnFinish) ?? true
    }
}

// MARK: - Disks

struct Volume: Identifiable, Hashable {
    var id: String { mountPath }
    let name: String
    let mountPath: String
    let uuid: String
    let format: String
    let totalBytes: Int64
    let freeBytes: Int64
    let isRemovable: Bool
    let markerToken: String?

    var hasMarker: Bool { markerToken != nil }
    var isSystem: Bool { mountPath == "/" }
}

enum DiskService {
    static let markerFileName = Marker.fileName

    static func mountedVolumes() -> [Volume] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeUUIDStringKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsRemovableKey,
            .volumeLocalizedFormatDescriptionKey
        ]
        let keySet = Set(keys)
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        var result: [Volume] = []
        for url in urls {
            let path = url.path
            let values = try? url.resourceValues(forKeys: keySet)
            let name = values?.volumeName ?? url.lastPathComponent
            let marker = readMarker(in: path)
            let volume = Volume(
                name: name,
                mountPath: path,
                uuid: values?.volumeUUIDString ?? "",
                format: values?.volumeLocalizedFormatDescription ?? "",
                totalBytes: Int64(values?.volumeTotalCapacity ?? 0),
                freeBytes: Int64(values?.volumeAvailableCapacity ?? 0),
                isRemovable: values?.volumeIsRemovable ?? false,
                markerToken: marker?.token
            )
            result.append(volume)
        }
        return result.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func readMarker(in volumePath: String) -> Marker? {
        let url = URL(fileURLWithPath: volumePath).appendingPathComponent(markerFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Marker.self, from: data)
    }

    static func writeMarker(in volumePath: String, token: String) throws {
        let url = URL(fileURLWithPath: volumePath).appendingPathComponent(markerFileName)
        let marker = Marker(app: "USBBackup", token: token, created: Date(), version: 1)
        let data = try JSONEncoder().encode(marker)
        try data.write(to: url, options: .atomic)
    }

    static func renameVolume(at mountPath: String, to newName: String) throws {
        let out = ProcessRunner.run("/usr/sbin/diskutil", ["rename", mountPath, newName])
        if out.status != 0 {
            throw NSError(
                domain: "USBBackup",
                code: Int(out.status),
                userInfo: [NSLocalizedDescriptionKey: out.output.trimmingCharacters(in: .whitespacesAndNewlines)]
            )
        }
    }
}

// MARK: - Running commands

struct ProcessOutput {
    let status: Int32
    let output: String
}

enum ProcessRunner {
    static func run(_ path: String, _ arguments: [String]) -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            return ProcessOutput(status: process.terminationStatus, output: text)
        } catch {
            return ProcessOutput(status: -1, output: error.localizedDescription)
        }
    }

    /// Runs a long command (rsync) with all of its output appended to the log file.
    static func runLogged(_ path: String, _ arguments: [String], logPath: String) -> Int32 {
        let fm = FileManager.default
        if !fm.fileExists(atPath: logPath) {
            fm.createFile(atPath: logPath, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: logPath) else { return -2 }
        defer { try? handle.close() }
        handle.seekToEndOfFile()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    /// Like runLogged, but calls `watch` about once a second while the command runs
    /// (used to update the progress bar during a copy).
    static func runLoggedWatching(_ path: String, _ arguments: [String], logPath: String, watch: () -> Void) -> Int32 {
        let fm = FileManager.default
        if !fm.fileExists(atPath: logPath) {
            fm.createFile(atPath: logPath, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: logPath) else { return -2 }
        defer { try? handle.close() }
        handle.seekToEndOfFile()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            while process.isRunning {
                watch()
                Thread.sleep(forTimeInterval: 1.0)
            }
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}

enum LogFile {
    static func append(_ line: String, to path: String) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            fm.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        if let data = (line + "\n").data(using: .utf8) {
            handle.write(data)
        }
        try? handle.close()
    }

    static func tail(of path: String, lines: Int) -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        let all = text.components(separatedBy: "\n")
        if all.count <= lines { return all }
        return Array(all.suffix(lines))
    }
}

// MARK: - Dated copies on the disk

struct Snapshot {
    let name: String
    let path: String
}

enum SnapshotStore {
    // Copy folders are named after the day they were made: 2026-12-14
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func todayName() -> String {
        formatter.string(from: Date())
    }

    static func root(on volumePath: String, job: BackupJob) -> URL {
        URL(fileURLWithPath: volumePath)
            .appendingPathComponent(job.destinationFolder, isDirectory: true)
    }

    /// All dated copies on the disk, newest first.
    static func list(on volumePath: String, job: BackupJob) -> [Snapshot] {
        let rootURL = root(on: volumePath, job: job)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var snapshots: [Snapshot] = []
        for item in items {
            let name = item.lastPathComponent
            if formatter.date(from: name) != nil {
                snapshots.append(Snapshot(name: name, path: item.path))
            }
        }
        return snapshots.sorted { $0.name > $1.name }
    }

    static func readMeText() -> String {
        let macName = ProcessInfo.processInfo.hostName
        return """
        USB Backup disk
        ===============

        This disk is used by the USB Backup app on \(macName).

        Every day this disk is plugged in, the app saves a fresh dated folder in here.
        For example:

            \(todayName())/Documents/...

        Older dated folders are never changed. To get an old file back:

          1. Open the disk in Finder.
          2. Open the folder with the date you want.
          3. Copy the file or folder back to your Mac.

        The newest dated folder is the most recent copy of your files.
        """
    }
}

// MARK: - The backup itself

struct BackupOutcome {
    let ok: Bool
    let message: String
}

enum BackupEngine {
    /// macOS's built-in copier. We deliberately do NOT use /usr/bin/rsync: on
    /// macOS 15 it is "openrsync", which fails with "mkstempat ... No such file
    /// or directory" on deep folder trees.
    static func dittoPath() -> String {
        "/usr/bin/ditto"
    }

    /// ditto flags: skip resource forks and extended attributes so copies onto
    /// exFAT/FAT sticks never fail over them.
    static let dittoFlags = ["--norsrc", "--noextattr"]

    /// Free space left on the disk that a path lives on.
    static func freeSpace(atPath path: String) -> Int64? {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]) else { return nil }
        return values.volumeAvailableCapacity.map { Int64($0) }
    }

    /// Size of a folder OR a single file (used for the progress bar and the space estimate).
    static func sizeOfItem(atPath path: String) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if isDir.boolValue {
            return sizeOfDirectory(atPath: path)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Total size in bytes of all the files inside a folder (used for the progress bar).
    static func sizeOfDirectory(atPath path: String) -> Int64 {
        let url = URL(fileURLWithPath: path)
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [],
            errorHandler: nil
        ) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            if let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    /// Arguments for `ditto`: copy the contents of `source` into `destination`.
    static func copyArguments(source: String, destination: String) -> [String] {
        var args = dittoFlags
        args.append(source)
        args.append(destination)
        return args
    }

    static func destinationFolderName(for source: SourceFolder, in job: BackupJob) -> String {
        let base = source.name
        let sameName = job.sources.filter { $0.name == base }
        if sameName.count <= 1 { return base }
        if let position = sameName.firstIndex(where: { $0.path == source.path }) {
            return "\(base) \(position + 1)"
        }
        return base
    }

    /// True when a name cannot be stored on an exFAT/FAT USB stick (the format
    /// most sticks use). ditto then fails with "Invalid argument".
    static func nameNeedsWorkaround(_ name: String) -> Bool {
        if name == "." || name == ".." { return true }
        if name.count > 200 { return true }
        for scalar in name.unicodeScalars {
            if scalar == "\"" || scalar == "*" || scalar == "/" || scalar == ":"
                || scalar == "<" || scalar == ">" || scalar == "?" || scalar == "\\"
                || scalar == "|" || scalar.value < 0x20 {
                return true
            }
        }
        if let last = name.unicodeScalars.last, last == " " || last == "." {
            return true
        }
        return false
    }

    /// A version of a name that an exFAT/FAT disk can store.
    static func safeName(for name: String) -> String {
        var out = ""
        for scalar in name.unicodeScalars {
            if scalar == "\"" || scalar == "*" || scalar == "/" || scalar == ":"
                || scalar == "<" || scalar == ">" || scalar == "?" || scalar == "\\"
                || scalar == "|" || scalar.value < 0x20 {
                out.append("-")
            } else {
                out.append(String(scalar))
            }
        }
        while let last = out.unicodeScalars.last, last == " " || last == "." {
            out.removeLast()
        }
        if out.isEmpty { out = "unnamed" }
        if out.count > 200 {
            let ext = (out as NSString).pathExtension
            let stem = (out as NSString).deletingPathExtension
            let keep = stem.prefix(180)
            out = ext.isEmpty ? String(keep) : "\(keep).\(ext)"
        }
        return out
    }

    /// A plain byte-for-byte copy that does not care about HFS+/APFS compression.
    /// ditto can fail with "Invalid argument" when a source file is stored
    /// compressed on the Mac (the "com.apple.decmpfs" attribute) and the
    /// destination is an exFAT/FAT stick, which has no compression support.
    /// Reading the file with FileHandle decompresses it as it goes.
    static func copyBytes(from source: String, to destination: String) -> Bool {
        guard let src = FileHandle(forReadingAtPath: source) else { return false }
        defer { try? src.close() }
        let destURL = URL(fileURLWithPath: destination).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)
        if !FileManager.default.createFile(atPath: destination, contents: nil) { return false }
        guard let dst = FileHandle(forWritingAtPath: destination) else { return false }
        defer { try? dst.close() }
        let chunkSize = 1024 * 1024
        while true {
            let data = src.readData(ofLength: chunkSize)
            if data.isEmpty { break }
            dst.write(data)
        }
        try? dst.synchronize()
        return true
    }

    /// After ditto has failed on a folder, walk the source and copy whatever is
    /// missing into the destination. Files whose names the disk cannot store are
    /// saved under a safe name instead, so the backup can still complete.
    static func repairMissingFiles(source: String, destination: String, logPath: String)
        -> (recovered: Int, renamed: Int, stillMissing: [String]) {
        var recovered = 0
        var renamed = 0
        var stillMissing: [String] = []
        let fm = FileManager.default
        let base = URL(fileURLWithPath: source)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let enumerator = fm.enumerator(at: base, includingPropertiesForKeys: keys, options: []) else {
            return (recovered, renamed, [source])
        }
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            let isLink = values.isSymbolicLink ?? false
            let isFile = values.isRegularFile ?? false
            if !isLink && !isFile { continue } // directories have nothing to copy

            let rel = String(item.path.dropFirst(base.path.count + 1))
            let rawName = (item.path as NSString).lastPathComponent
            let relDirs = (rel as NSString).deletingLastPathComponent

            var copyFrom = item.path
            var note = ""
            if isLink {
                // exFAT sticks cannot store symlinks/aliases; copy what the link points to.
                if let target = try? fm.destinationOfSymbolicLink(atPath: item.path) {
                    copyFrom = target
                    note = " (it is a link; saved the file it points to)"
                } else {
                    stillMissing.append(item.path)
                    continue
                }
            }

            var finalName = rawName
            if nameNeedsWorkaround(rawName) {
                finalName = safeName(for: rawName)
                note = note.isEmpty
                    ? " (its name cannot be stored on this disk; saved as \"\(finalName)\")"
                    : "\(note); saved as \"\(finalName)\""
            }

            let destDir = URL(fileURLWithPath: destination)
                .appendingPathComponent(relDirs, isDirectory: true)
            try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            let destFile = destDir.appendingPathComponent(finalName, isDirectory: false).path

            // Only copy when the file is missing or still sits there empty.
            let needsCopy: Bool
            if fm.fileExists(atPath: destFile) {
                let srcSize = sizeOfItem(atPath: copyFrom)
                let dstSize = sizeOfItem(atPath: destFile)
                needsCopy = (srcSize > 0 && dstSize == 0)
            } else {
                needsCopy = true
            }
            if !needsCopy { continue }

            let result = ProcessRunner.run(dittoPath(), copyArguments(source: copyFrom, destination: destFile))
            if result.status == 0 {
                recovered += 1
                if !note.isEmpty {
                    renamed += 1
                    LogFile.append("Copied \"\(rel)\"\(note)", to: logPath)
                }
                continue
            }
            let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                LogFile.append(trimmed, to: logPath)
            }
            // ditto can fail on files that are stored compressed on the Mac
            // ("com.apple.decmpfs") when the destination is an exFAT/FAT stick.
            // Fall back to a plain byte-for-byte copy, which decompresses as it
            // goes and saves a normal file on the stick.
            if copyBytes(from: copyFrom, to: destFile) {
                recovered += 1
                if !note.isEmpty {
                    renamed += 1
                    LogFile.append("Copied \"\(rel)\"\(note)", to: logPath)
                } else {
                    LogFile.append("Copied \"\(rel)\" directly (it is stored compressed on the Mac; saved as a normal file)", to: logPath)
                }
            } else {
                stillMissing.append(item.path)
            }
        }
        return (recovered, renamed, stillMissing)
    }

    /// Makes (or refreshes) today's copy on the disk, then deletes the oldest
    /// copies so that no more than `job.copiesToKeep` remain.
    /// `onProgress` is called with (fraction 0-1, or nil when it cannot be known) and a line of text.
    static func run(job: BackupJob, volumePath: String?, logPath: String, onProgress: @escaping (Double?, String) -> Void = { _, _ in }) -> BackupOutcome {
        var resolved = volumePath
        if resolved == nil {
            resolved = DiskService.mountedVolumes().first(where: { $0.markerToken == job.token })?.mountPath
        }
        guard let volPath = resolved else {
            return BackupOutcome(ok: false, message: "The disk is not plugged in")
        }
        guard let marker = DiskService.readMarker(in: volPath), marker.token == job.token else {
            return BackupOutcome(ok: false, message: "This is not the right disk (marker file missing or different)")
        }
        guard !job.sources.isEmpty else {
            return BackupOutcome(ok: false, message: "No folders have been chosen for this disk yet")
        }

        onProgress(nil, "Working out how much there is to copy...")
        var totalBytes: Int64 = 0
        for source in job.sources where FileManager.default.fileExists(atPath: source.path) {
            totalBytes += sizeOfItem(atPath: source.path)
        }

        let rootURL = SnapshotStore.root(on: volPath, job: job)
        do {
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        } catch {
            return BackupOutcome(ok: false, message: "Could not create the \"\(job.destinationFolder)\" folder on the disk")
        }

        let today = SnapshotStore.todayName()
        let snapshotURL = rootURL.appendingPathComponent(today, isDirectory: true)

        LogFile.append("", to: logPath)
        LogFile.append("=== \(Date()) backup of \(job.volumeName) into copy \(today) ===", to: logPath)

        // Make room FIRST: remove any earlier (partial) attempt at today's copy,
        // and delete the oldest copies, so the disk never has to hold more than
        // copiesToKeep copies at any moment.
        let keep = max(1, job.copiesToKeep)
        var existing = SnapshotStore.list(on: volPath, job: job)
        if let i = existing.firstIndex(where: { $0.name == today }) {
            do {
                try FileManager.default.removeItem(atPath: existing[i].path)
                LogFile.append("Removed the earlier copy of \(today)", to: logPath)
            } catch {
                LogFile.append("Could not remove the earlier copy of \(today): \(error.localizedDescription)", to: logPath)
            }
            existing.remove(at: i)
        }
        while existing.count > keep - 1 {
            let oldest = existing.removeLast()
            do {
                try FileManager.default.removeItem(atPath: oldest.path)
                LogFile.append("Deleted old copy \(oldest.name)", to: logPath)
            } catch {
                LogFile.append("Could not delete old copy \(oldest.name): \(error.localizedDescription)", to: logPath)
            }
        }
        if let free = freeSpace(atPath: volPath) {
            LogFile.append("Free space on the disk after making room: \(volumeSize(free))", to: logPath)
        }

        // Is there room for a new copy? Fail fast rather than filling the disk.
        if totalBytes > 0 {
            let free = freeSpace(atPath: volPath) ?? 0
            let margin: Int64 = max(50_000_000, totalBytes / 50)
            if free > 0 && free < totalBytes + margin {
                return BackupOutcome(
                    ok: false,
                    message: "Not enough room on the disk: the folders to copy add up to \(volumeSize(totalBytes)) and the disk has only \(volumeSize(free)) free (a little spare room is needed on top). Use a bigger disk, choose smaller folders, or keep fewer copies. If Finder looks empty, plug the disk in, open the Trash and empty it - deleted files on a USB stick sit in a hidden folder on the stick."
                )
            }
        }

        do {
            try FileManager.default.createDirectory(at: snapshotURL, withIntermediateDirectories: true)
        } catch {
            return BackupOutcome(ok: false, message: "Could not create today's folder on the disk")
        }

        // Progress: how much has landed in today's folder so far, compared with how much is being copied.
        func reportProgress() {
            if totalBytes <= 0 {
                onProgress(nil, "Copying...")
                return
            }
            let now = sizeOfDirectory(atPath: snapshotURL.path)
            let fraction = min(1.0, Double(now) / Double(totalBytes))
            onProgress(fraction, "\(volumeSize(now)) of \(volumeSize(totalBytes)) copied")
        }

        let ditto = dittoPath()
        var failed = 0
        var copied = 0

        for source in job.sources {
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir) {
                LogFile.append("MISSING source: \(source.path)", to: logPath)
                failed += 1
                continue
            }
            let folderName = destinationFolderName(for: source, in: job)
            let destination = snapshotURL.appendingPathComponent(folderName, isDirectory: isDir.boolValue).path
            if isDir.boolValue {
                try? FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
            }
            let args = copyArguments(source: source.path, destination: destination)
            LogFile.append("$ \(ditto) \(args.joined(separator: " "))", to: logPath)
            var status = ProcessRunner.runLoggedWatching(ditto, args, logPath: logPath) {
                reportProgress()
            }
            if status != 0 {
                let launchFailed = (status < 0)
                let readable = FileManager.default.isReadableFile(atPath: source.path)
                let destExists = FileManager.default.fileExists(atPath: destination)
                LogFile.append(
                    "ditto finished with error code \(status)"
                    + (launchFailed ? "" : "; source can be read: \(readable), destination already exists: \(destExists)"),
                    to: logPath
                )
                // One retry: a file may be briefly locked (e.g. still open in an
                // app) or the disk may still be waking up.
                if !launchFailed {
                    Thread.sleep(forTimeInterval: 2.0)
                    LogFile.append("Retrying once...", to: logPath)
                    status = ProcessRunner.runLoggedWatching(ditto, args, logPath: logPath) {
                        reportProgress()
                    }
                    if status != 0 {
                        LogFile.append("ditto finished with error code \(status) on the retry", to: logPath)
                    }
                }
            }
            if status == 0 {
                copied += 1
                continue
            }
            if isDir.boolValue {
                // A few files with names this USB disk cannot store (or files
                // that are links) can fail the whole folder. Copy whatever is
                // missing, using a compatible name for those files.
                LogFile.append("Trying to recover the files that did not copy...", to: logPath)
                let repaired = repairMissingFiles(source: source.path, destination: destination, logPath: logPath)
                if repaired.stillMissing.isEmpty {
                    copied += 1
                    LogFile.append(
                        "Recovered \(repaired.recovered) file(s) that had not copied"
                        + (repaired.renamed > 0 ? " (saved \(repaired.renamed) of them under adjusted names - see the lines above)" : ""),
                        to: logPath
                    )
                } else {
                    failed += 1
                    let shown = min(repaired.stillMissing.count, 200)
                    for i in 0..<shown {
                        LogFile.append("Could not copy: \(repaired.stillMissing[i])", to: logPath)
                    }
                    let extra = repaired.stillMissing.count - shown
                    LogFile.append(
                        "The folder still has \(repaired.stillMissing.count) file(s) that could not be copied"
                        + (extra > 0 ? " (first \(shown) listed above)" : "")
                        + " - the backup is incomplete.",
                        to: logPath
                    )
                }
            } else {
                failed += 1
            }
        }

        let remaining = SnapshotStore.list(on: volPath, job: job).count

        if failed == 0 {
            onProgress(1.0, totalBytes > 0 ? "Copied \(volumeSize(totalBytes))" : "Done")
            let foldersWord = copied == 1 ? "folder" : "folders"
            let copiesWord = remaining == 1 ? "copy" : "copies"
            let message = "Saved copy \(today) of \(copied) \(foldersWord) - \(remaining) \(copiesWord) on the disk"
            return BackupOutcome(ok: true, message: message)
        }
        if copied == 0 {
            return BackupOutcome(ok: false, message: "Backup failed - open the log for details")
        }
        return BackupOutcome(ok: false, message: "\(copied) folder(s) copied, \(failed) failed - open the log for details")
    }

    /// Copies one dated folder from the disk back to a folder on the Mac.
    static func restore(snapshot: Snapshot, to destinationPath: String, logPath: String) -> BackupOutcome {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: destinationPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            return BackupOutcome(ok: false, message: "Choose a folder to restore into")
        }
        let ditto = dittoPath()
        let args = copyArguments(source: snapshot.path, destination: destinationPath)
        LogFile.append("", to: logPath)
        LogFile.append("=== \(Date()) restore of copy \(snapshot.name) into \(destinationPath) ===", to: logPath)
        LogFile.append("$ \(ditto) \(args.joined(separator: " "))", to: logPath)
        let status = ProcessRunner.runLogged(ditto, args, logPath: logPath)
        if status == 0 {
            return BackupOutcome(ok: true, message: "Restored copy \(snapshot.name) into \(destinationPath)")
        }
        return BackupOutcome(ok: false, message: "Restore failed - open the log for details")
    }

    /// A plain-text note left on the disk explaining how to get files back.
    static func writeReadMe(volumePath: String, job: BackupJob) {
        let rootURL = SnapshotStore.root(on: volumePath, job: job)
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let url = rootURL.appendingPathComponent("READ ME - how to restore.txt")
        try? SnapshotStore.readMeText().write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Notifications

enum Notifier {
    // Ask once for permission to show notifications (the system prompt appears
    // the first time the app runs).
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // Uses the proper macOS notification API. (The old version ran osascript,
    // which made notifications come from "Script Editor" and popped that app open.)
    static func show(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}
