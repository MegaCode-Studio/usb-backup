import Foundation
import SwiftUI
import AppKit
import ServiceManagement

struct BackupProgress {
    let fraction: Double?
    let text: String
}

final class AppModel: ObservableObject {
    @Published var jobs: [BackupJob] = []
    @Published var volumes: [Volume] = []
    @Published var runningJobIDs: Set<UUID> = []
    @Published var progress: [UUID: BackupProgress] = [:]
    @Published var sourceSizes: [UUID: Int64] = [:]
    @Published var statusText: String = "Ready"
    @Published var logTail: [String] = []
    @Published var notifyOnFinish: Bool = true
    @Published var launchAtLogin: Bool = false
    @Published var selectedJobID: UUID? = nil

    private var started = false
    private var mountObserver: NSObjectProtocol?
    private var sizeWorkItem: DispatchWorkItem?

    // MARK: Paths

    static let supportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("USBBackup", isDirectory: true)
    }()

    static let configURL: URL = supportDirectory.appendingPathComponent("config.json")

    static let logURL: URL = {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/USBBackup.log")
    }()

    var logPath: String { AppModel.logURL.path }

    // MARK: Start up

    func start() {
        guard !started else { return }
        started = true
        load()
        refreshVolumes()
        watchForMounts()
        refreshLoginStatus()
        reloadLogTail()
        scheduleSourceSizes()
        Notifier.requestPermission()

        // If a backup disk is already plugged in when the app opens, back it up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self else { return }
            self.refreshVolumes()
            self.runJobsForPluggedInDisks()
        }
    }

    private func watchForMounts() {
        guard mountObserver == nil else { return }
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.refreshVolumes()
            // Give the disk a moment to finish appearing, then back it up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                self.refreshVolumes()
                self.runJobsForPluggedInDisks()
            }
        }
    }

    // MARK: Settings

    func load() {
        guard let data = try? Data(contentsOf: AppModel.configURL) else {
            LogFile.append("No settings file at \(AppModel.configURL.path) yet", to: logPath)
            return
        }
        do {
            let config = try JSONDecoder().decode(AppConfig.self, from: data)
            jobs = config.jobs
            notifyOnFinish = config.notifyOnFinish
            LogFile.append("Settings loaded: \(jobs.count) disk(s) configured", to: logPath)
        } catch {
            LogFile.append("Could not read the settings file: \(error)", to: logPath)
            if let lenient = lenientConfig(from: data) {
                jobs = lenient.jobs
                notifyOnFinish = lenient.notifyOnFinish
                LogFile.append("Read the settings file with the fallback reader instead: \(jobs.count) disk(s)", to: logPath)
                statusText = "Settings loaded with the fallback reader"
            } else {
                LogFile.append("The fallback reader failed too", to: logPath)
                statusText = "Could not read the settings file - open the log for details"
                let bad = AppModel.supportDirectory.appendingPathComponent("config.unreadable.json")
                try? FileManager.default.removeItem(at: bad)
                try? data.write(to: bad)
            }
        }
        migrateExcludesIfNeeded()
        if selectedJobID == nil {
            selectedJobID = jobs.first?.id
        }
    }

    /// 0.14.0: automatically add the regenerable-junk exclusions to disks that
    /// were set up by an older version, so existing backups also skip caches,
    /// npm logs and per-user state.
    private func migrateExcludesIfNeeded() {
        let regenerable = [".cache", ".npm", ".local"]
        var changed = false
        for i in jobs.indices {
            for name in regenerable where !jobs[i].excludes.contains(name) {
                jobs[i].excludes.append(name)
                changed = true
            }
        }
        if changed {
            save()
            LogFile.append("Added regenerable-file exclusions (.cache, .npm, .local) to existing disk(s)", to: logPath)
        }
    }

    /// A forgiving reader: pulls the disks out of the settings file field by
    /// field, so one unexpected value cannot lose the whole list.
    private func lenientConfig(from data: Data) -> AppConfig? {
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              let rawJobs = root["jobs"] as? [[String: Any]] else { return nil }
        var parsed: [BackupJob] = []
        for raw in rawJobs {
            var job = BackupJob()
            if let v = raw["id"] as? String, let uuid = UUID(uuidString: v) { job.id = uuid }
            if let v = raw["enabled"] as? Bool { job.enabled = v }
            if let v = raw["token"] as? String { job.token = v }
            if let v = raw["volumeName"] as? String { job.volumeName = v }
            if let v = raw["volumeUUID"] as? String { job.volumeUUID = v }
            if let v = raw["destinationFolder"] as? String { job.destinationFolder = v }
            if let v = raw["copiesToKeep"] as? Int { job.copiesToKeep = v }
            if let v = raw["ejectWhenDone"] as? Bool { job.ejectWhenDone = v }
            if let v = raw["lastResult"] as? String { job.lastResult = v }
            if let v = raw["lastSucceeded"] as? Bool { job.lastSucceeded = v }
            if let v = raw["createdAt"] as? Double { job.createdAt = Date(timeIntervalSinceReferenceDate: v) }
            if let v = raw["lastRun"] as? Double { job.lastRun = Date(timeIntervalSinceReferenceDate: v) }
            if let rawSources = raw["sources"] as? [[String: Any]] {
                job.sources = rawSources.compactMap { $0["path"] as? String }.map { SourceFolder(path: $0) }
            }
            if let rawExcludes = raw["excludes"] as? [String] { job.excludes = rawExcludes }
            parsed.append(job)
        }
        var config = AppConfig()
        config.jobs = parsed
        if let v = root["notifyOnFinish"] as? Bool { config.notifyOnFinish = v }
        return config
    }

    func save() {
        var config = AppConfig()
        config.jobs = jobs
        config.notifyOnFinish = notifyOnFinish
        do {
            try FileManager.default.createDirectory(at: AppModel.supportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: AppModel.configURL, options: .atomic)
        } catch {
            statusText = "Could not save settings: \(error.localizedDescription)"
        }
    }

    func setNotify(_ on: Bool) {
        notifyOnFinish = on
        save()
    }

    // MARK: Disks

    func refreshVolumes() {
        volumes = DiskService.mountedVolumes()
    }

    func isPluggedIn(token: String) -> Bool {
        volumes.contains(where: { $0.markerToken == token })
    }

    func volume(forToken token: String) -> Volume? {
        volumes.first(where: { $0.markerToken == token })
    }

    func runJobsForPluggedInDisks() {
        for job in jobs where job.enabled {
            guard isPluggedIn(token: job.token) else { continue }
            if runningJobIDs.contains(job.id) { continue }
            startBackup(jobID: job.id, volumePath: nil)
        }
    }

    // MARK: Copies on the disk

    func snapshots(for job: BackupJob) -> [Snapshot] {
        guard let vol = volume(forToken: job.token) else { return [] }
        return SnapshotStore.list(on: vol.mountPath, job: job)
    }

    // MARK: How big are the chosen folders?

    func scheduleSourceSizes() {
        sizeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.refreshSourceSizes()
        }
        sizeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }

    func refreshSourceSizes() {
        let snapshot = jobs
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var totals: [UUID: Int64] = [:]
            for job in snapshot {
                var total: Int64 = 0
                for source in job.sources where FileManager.default.fileExists(atPath: source.path) {
                    total += BackupEngine.sizeOfItem(atPath: source.path)
                }
                totals[job.id] = total
            }
            DispatchQueue.main.async {
                self?.sourceSizes = totals
            }
        }
    }

    // MARK: Jobs

    func addJob(volumeName: String, token: String, volumeUUID: String?) {
        if let index = jobs.firstIndex(where: { $0.token == token }) {
            jobs[index].volumeName = volumeName
            if let volumeUUID = volumeUUID { jobs[index].volumeUUID = volumeUUID }
            selectedJobID = jobs[index].id
            save()
            refreshVolumes()
            writeReadMe(for: jobs[index])
            return
        }

        // Re-use an existing entry for the same physical disk. This happens when
        // the disk was cleared out (deleting its hidden marker file), so a new
        // token had to be made - we adopt the old entry instead of adding a duplicate.
        var adoptIndex: Int? = nil
        if let uuid = volumeUUID, !uuid.isEmpty,
           let i = jobs.firstIndex(where: { $0.volumeUUID == uuid }) {
            adoptIndex = i
        }
        if adoptIndex == nil {
            // After a reformat the volume ID changes too. If exactly one stored
            // entry has this disk's name, take that one over instead of adding another.
            let sameName = jobs.filter { $0.volumeName == volumeName && $0.volumeUUID != volumeUUID }
            if sameName.count == 1, let i = jobs.firstIndex(where: { $0.id == sameName[0].id }) {
                adoptIndex = i
            }
        }
        if let index = adoptIndex {
            jobs[index].token = token
            jobs[index].volumeName = volumeName
            if let uuid = volumeUUID { jobs[index].volumeUUID = uuid }
            selectedJobID = jobs[index].id
            save()
            refreshVolumes()
            writeReadMe(for: jobs[index])
            return
        }

        var job = BackupJob()
        job.token = token
        job.volumeName = volumeName
        job.volumeUUID = volumeUUID
        jobs.append(job)
        selectedJobID = job.id
        save()
        refreshVolumes()
        writeReadMe(for: job)
    }

    private func writeReadMe(for job: BackupJob) {
        guard let vol = volume(forToken: job.token) else { return }
        BackupEngine.writeReadMe(volumePath: vol.mountPath, job: job)
    }

    func updateJob(_ id: UUID, _ change: (inout BackupJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
        save()
        scheduleSourceSizes()
    }

    func removeJob(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        if selectedJobID == id {
            selectedJobID = jobs.first?.id
        }
        save()
        refreshVolumes()
        scheduleSourceSizes()
    }

    func binding<T>(jobID: UUID, keyPath: WritableKeyPath<BackupJob, T>, fallback: T) -> Binding<T> {
        Binding(
            get: {
                if let index = self.jobs.firstIndex(where: { $0.id == jobID }) {
                    return self.jobs[index][keyPath: keyPath]
                }
                return fallback
            },
            set: { newValue in
                guard let index = self.jobs.firstIndex(where: { $0.id == jobID }) else { return }
                self.jobs[index][keyPath: keyPath] = newValue
                self.save()
            }
        )
    }

    // MARK: Running a backup

    func startBackup(jobID: UUID, volumePath: String?) {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return }
        guard !runningJobIDs.contains(jobID) else { return }

        runningJobIDs.insert(jobID)
        progress[jobID] = BackupProgress(fraction: nil, text: "Starting...")
        statusText = "Saving a copy to \(job.volumeName)..."

        let logPath = self.logPath
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Backing up to \(job.volumeName)"
        )

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = BackupEngine.run(job: job, volumePath: volumePath, logPath: logPath) { fraction, text in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.progress[jobID] = BackupProgress(fraction: fraction, text: text)
                    self.refreshVolumes()
                }
            }
            DispatchQueue.main.async { [weak self] in
                ProcessInfo.processInfo.endActivity(activity)
                guard let self = self else { return }
                self.runningJobIDs.remove(jobID)
                self.progress.removeValue(forKey: jobID)
                if let index = self.jobs.firstIndex(where: { $0.id == jobID }) {
                    self.jobs[index].lastRun = Date()
                    self.jobs[index].lastSucceeded = outcome.ok
                    self.jobs[index].lastResult = outcome.message
                }
                self.statusText = outcome.message
                if !outcome.ok {
                    LogFile.append("Backup did not finish: \(outcome.message)", to: logPath)
                }
                self.save()
                self.refreshVolumes()
                self.reloadLogTail()
                if self.notifyOnFinish {
                    Notifier.show(
                        title: outcome.ok ? "Backup finished" : "Backup problem",
                        body: outcome.message
                    )
                }
                // After a successful backup, eject the disk so it is safe to unplug.
                if outcome.ok && job.ejectWhenDone {
                    let path = volumePath ?? DiskService.mountedVolumes().first(where: { $0.markerToken == job.token })?.mountPath
                    if let path = path {
                        self.ejectInBackground(path, volumeName: job.volumeName)
                    }
                }
            }
        }
    }

    /// Ejects the disk, retrying a few times: Spotlight often pokes at a freshly
    /// written disk for a few seconds, which makes the first eject attempt fail.
    private func ejectInBackground(_ volumePath: String, volumeName: String) {
        statusText = "Ejecting \(volumeName)..."
        let logPath = self.logPath
        DispatchQueue.global(qos: .utility).async {
            var ejected = false
            for attempt in 1...8 {
                let out = ProcessRunner.run("/usr/sbin/diskutil", ["eject", volumePath])
                if out.status == 0 {
                    ejected = true
                    LogFile.append("Ejected \(volumePath) - safe to unplug", to: logPath)
                    break
                }
                LogFile.append("Eject attempt \(attempt) failed: \(out.output.trimmingCharacters(in: .whitespacesAndNewlines))", to: logPath)
                Thread.sleep(forTimeInterval: 2.0)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if ejected {
                    self.statusText = "Backup finished and \(volumeName) was ejected - safe to unplug."
                } else {
                    self.statusText = "Backup finished, but \(volumeName) could not be ejected - eject it by hand."
                    if self.notifyOnFinish {
                        Notifier.show(title: "USB Backup", body: "\(volumeName) could not be ejected - eject it by hand in Finder.")
                    }
                }
                self.refreshVolumes()
                self.reloadLogTail()
            }
        }
    }

    // MARK: Restoring an older copy

    func restore(snapshot: Snapshot, into destinationPath: String) {
        statusText = "Restoring the \(snapshot.name) copy..."
        let logPath = self.logPath

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = BackupEngine.restore(snapshot: snapshot, to: destinationPath, logPath: logPath)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.statusText = outcome.message
                self.reloadLogTail()
                if self.notifyOnFinish {
                    Notifier.show(
                        title: outcome.ok ? "Restore finished" : "Restore problem",
                        body: outcome.message
                    )
                }
            }
        }
    }

    func reloadLogTail() {
        logTail = LogFile.tail(of: logPath, lines: 120)
    }

    /// Empties the log (the old copy is kept as USBBackup.log.old).
    func clearLog() {
        LogFile.clear(to: logPath)
        LogFile.append("Log cleared.", to: logPath)
        statusText = "Log cleared - the previous log is kept as USBBackup.log.old"
        reloadLogTail()
    }

    // MARK: Login item

    func refreshLoginStatus() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            statusText = "Could not change the login setting: \(error.localizedDescription)"
        }
        refreshLoginStatus()
        if on && SMAppService.mainApp.status == .requiresApproval {
            statusText = "Approve USB Backup in System Settings > General > Login Items."
        }
    }
}
