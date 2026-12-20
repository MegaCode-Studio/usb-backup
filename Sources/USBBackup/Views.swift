import SwiftUI
import AppKit

func volumeSize(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}

// A bar showing how much of the disk is used (coloured) and how much is free (grey).
struct StorageBar: View {
    let usedBytes: Int64
    let totalBytes: Int64

    private var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.22))
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor)
                    .frame(width: max(0, geo.size.width * CGFloat(usedFraction)))
            }
        }
        .frame(height: 16)
        .frame(maxWidth: 420)
    }
}

// MARK: - Main window

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showPrepareSheet = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        VStack(spacing: 0) {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
            } detail: {
                detail
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack {
                Text(model.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .sheet(isPresented: $showPrepareSheet) {
            PrepareDiskSheet()
                .environmentObject(model)
        }
        .onAppear { model.start() }
        .frame(minWidth: 900, minHeight: 560)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Backup disks")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 4)

            if model.jobs.isEmpty {
                Text("No disks set up yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                Spacer()
            } else {
                List(selection: $model.selectedJobID) {
                    ForEach(model.jobs) { job in
                        JobRow(
                            job: job,
                            isRunning: model.runningJobIDs.contains(job.id),
                            isPluggedIn: model.isPluggedIn(token: job.token),
                            progress: model.progress[job.id]
                        )
                        .tag(job.id)
                    }
                }
                .listStyle(.sidebar)
            }

            Divider()
            Button {
                showPrepareSheet = true
            } label: {
                Label("Set up a disk\u{2026}", systemImage: "plus")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(minWidth: 240)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showPrepareSheet = true
                } label: {
                    Label("Set up a disk", systemImage: "plus")
                }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let id = model.selectedJobID, model.jobs.contains(where: { $0.id == id }) {
            JobDetail(jobID: id)
        } else {
            WelcomeView(showPrepareSheet: $showPrepareSheet, hasDisks: !model.jobs.isEmpty)
        }
    }
}

struct JobRow: View {
    let job: BackupJob
    let isRunning: Bool
    let isPluggedIn: Bool
    let progress: BackupProgress?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isRunning ? "arrow.triangle.2.circlepath" : "externaldrive")
            VStack(alignment: .leading, spacing: 3) {
                Text(job.volumeName.isEmpty ? "Unnamed disk" : job.volumeName)
                if isRunning, let progress = progress, let fraction = progress.fraction {
                    ProgressView(value: fraction)
                        .controlSize(.small)
                        .frame(width: 130)
                    Text("\(Int(fraction * 100))% - \(progress.text)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if isRunning {
                    Text("Copying...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(isPluggedIn ? "Plugged in" : "Not plugged in")
                        .font(.caption)
                        .foregroundStyle(isPluggedIn ? Color.green : Color.secondary)
                }
            }
        }
    }
}

struct NoSelectionView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("Choose a disk")
                .font(.title3)
            Text("Your backup disks are listed in the sidebar on the left. Click one to see its settings, start a backup, or restore an old copy.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 400)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WelcomeView: View {
    @Binding var showPrepareSheet: Bool
    let hasDisks: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: hasDisks ? "sidebar.left" : "externaldrive.badge.plus")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(hasDisks ? "Choose a disk" : "No disks set up yet")
                .font(.title3)
            Text(hasDisks
                 ? "Click your backup disk in the list on the left to see its settings. Or add another disk with the button below."
                 : "Plug in a USB stick, click \u{201C}Set up a disk\u{2026}\u{201D} and give it a name. The app writes a small hidden marker file to the stick so it can recognise it every time it is plugged in.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            Button("Set up a disk\u{2026}") { showPrepareSheet = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - One disk

struct JobDetail: View {
    @EnvironmentObject var model: AppModel
    let jobID: UUID
    @State private var newExclude: String = ""
    @State private var showRemoveConfirm: Bool = false

    private var job: BackupJob? {
        model.jobs.first(where: { $0.id == jobID })
    }

    var body: some View {
        if let job = job {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(job)
                    Divider()
                    spaceSection(job)
                    Divider()
                    copiesSection(job)
                    Divider()
                    folders(job)
                    Divider()
                    restoreSection(job)
                    Divider()
                    activity(job)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .alert("Remove this disk from the list?", isPresented: $showRemoveConfirm) {
                Button("Remove", role: .destructive) {
                    model.removeJob(jobID)
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This only removes the entry from the app's list. Nothing on the disk itself is deleted.")
            }
        } else {
            Text("This disk is no longer in the list.")
                .foregroundStyle(.secondary)
        }
    }

    // -- sections --

    private func header(_ job: BackupJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: model.runningJobIDs.contains(job.id) ? "arrow.triangle.2.circlepath" : "externaldrive")
                    .font(.largeTitle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.volumeName.isEmpty ? "Unnamed disk" : job.volumeName)
                        .font(.title2.bold())
                    Text("Backup disk \u{00B7} ID \(job.token.prefix(8))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isPluggedIn(token: job.token) {
                    Label("Plugged in", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.green)
                } else {
                    Label("Not plugged in", systemImage: "minus.circle")
                        .foregroundStyle(.secondary)
                }
            }
            Text("To rename the disk, choose \u{201C}Set up a disk\u{2026}\u{201D} again and pick the same stick.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func usedBytes(_ volume: Volume) -> Int64 {
        max(0, volume.totalBytes - volume.freeBytes)
    }

    private func freePercent(_ volume: Volume) -> Int {
        guard volume.totalBytes > 0 else { return 0 }
        return Int((Double(volume.freeBytes) / Double(volume.totalBytes) * 100).rounded())
    }

    private func spaceSection(_ job: BackupJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Space on this disk")
                .font(.headline)
            if let vol = model.volume(forToken: job.token), vol.totalBytes > 0 {
                StorageBar(usedBytes: usedBytes(vol), totalBytes: vol.totalBytes)
                HStack(spacing: 20) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                        Text("\(volumeSize(usedBytes(vol))) used")
                            .font(.callout)
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.secondary.opacity(0.35))
                            .frame(width: 8, height: 8)
                        Text("\(volumeSize(vol.freeBytes)) free (\(freePercent(vol))%)")
                            .font(.callout)
                    }
                }
                .foregroundStyle(.secondary)

                Text("Total \(volumeSize(vol.totalBytes)) \(vol.format.isEmpty ? "" : "\u{00B7} " + vol.format)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if freePercent(vol) < 10 {
                    Text("Less than 10% is free. The next backup may run out of room - delete an old copy (lower the number of copies to keep) or use a bigger disk.")
                        .font(.callout)
                        .foregroundStyle(Color.red)
                }
            } else {
                Text("Plug the disk in to see how much space is used and how much is left.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func copiesSection(_ job: BackupJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How many copies should the disk keep?")
                .font(.headline)
            HStack(spacing: 12) {
                Stepper(value: model.binding(jobID: job.id, keyPath: \.copiesToKeep, fallback: 3), in: 1...20) {
                    Text(job.copiesToKeep == 1 ? "Keep 1 copy" : "Keep \(job.copiesToKeep) copies")
                        .frame(minWidth: 130, alignment: .leading)
                }
                .frame(width: 260)
            }
            Text("Each day the disk is plugged in, the app saves a fresh dated copy of your folders, for example Backups/2026-12-14/Documents. Older copies are never changed, so if you delete or overwrite something by mistake, plug the disk in and copy the file back from yesterday's (or last week's) copy. Plugging the disk in again on the same day replaces that day's copy with a fresh one. Before anything is copied, the oldest copies are deleted to make room, so the disk never holds more than the number you chose.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            sizeLine(job)
        }
    }

    @ViewBuilder
    private func sizeLine(_ job: BackupJob) -> some View {
        if oneCopySize(job) > 0 {
            if let vol = model.volume(forToken: job.token),
               vol.totalBytes > 0,
               neededSize(job) > vol.totalBytes {
                Text("Your chosen folders add up to \(volumeSize(oneCopySize(job))). Keeping \(job.copiesToKeep) copies needs about \(volumeSize(neededSize(job))) - more than this \(volumeSize(vol.totalBytes)) disk holds. Lower the number of copies, choose smaller folders, or use a bigger disk.")
                    .font(.callout)
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Your chosen folders add up to \(volumeSize(oneCopySize(job))). Keeping \(job.copiesToKeep) copies needs about \(volumeSize(neededSize(job))).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func oneCopySize(_ job: BackupJob) -> Int64 {
        model.sourceSizes[job.id] ?? 0
    }

    private func neededSize(_ job: BackupJob) -> Int64 {
        oneCopySize(job) * Int64(max(1, job.copiesToKeep))
    }

    private func folders(_ job: BackupJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What should be copied to this disk?")
                .font(.headline)
            if job.sources.isEmpty {
                Text("Nothing chosen yet. Click \u{201C}Add folder or file\u{2026}\u{201D} and pick folders or single files on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(job.sources, id: \.path) { source in
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(source.name)
                        Text(source.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button {
                        model.updateJob(job.id) { j in
                            j.sources.removeAll { $0.path == source.path }
                        }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this folder from the backup")
                }
            }
            Button {
                chooseFolders(for: job.id)
            } label: {
                Label("Add folder or file\u{2026}", systemImage: "plus")
            }
        }
    }

    private func restoreSection(_ job: BackupJob) -> some View {
        let snapshots = model.snapshots(for: job)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Copies on this disk")
                .font(.headline)
            if !model.isPluggedIn(token: job.token) {
                Text("Plug the disk in to see the copies on it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if snapshots.isEmpty {
                Text("No copies on the disk yet. The first one is saved the next time it backs up.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshots, id: \.name) { snapshot in
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                        Text(snapshot.name)
                            .font(.system(.body, design: .monospaced))
                        Spacer()
                        Button("Restore this copy\u{2026}") {
                            restore(snapshot: snapshot)
                        }
                    }
                    .frame(maxWidth: 480)
                }
                Text("Restore puts a copy of that day's files into a folder you choose. You can also do it by hand: open the disk in Finder, open the dated folder, and drag the file you want back onto your Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func activity(_ job: BackupJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Activity")
                .font(.headline)
            HStack(spacing: 14) {
                Button {
                    model.startBackup(jobID: job.id, volumePath: nil)
                } label: {
                    Label(model.runningJobIDs.contains(job.id) ? "Backing up\u{2026}" : "Back up now",
                          systemImage: "arrow.right.circle")
                }
                .disabled(model.runningJobIDs.contains(job.id) || !model.isPluggedIn(token: job.token))

                Button("Show log file") {
                    NSWorkspace.shared.open(AppModel.logURL)
                }
                Button("Clear log") {
                    model.clearLog()
                }
                .help("Moves the current log to USBBackup.log.old and starts a fresh one.")
                Spacer()
            }

            HStack(spacing: 14) {
                Toggle("Notify me when finished", isOn: Binding(
                    get: { model.notifyOnFinish },
                    set: { model.setNotify($0) }
                ))

                Toggle("Start at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))

                Toggle("Eject the disk when the backup finishes",
                       isOn: model.binding(jobID: job.id, keyPath: \.ejectWhenDone, fallback: true))
            }

            Text("With eject on, the app unmounts the disk after a successful backup so it is safe to unplug or undock. It only ejects after a successful backup. If something else is using the disk (a Finder window open on it, for example) the eject can fail - you'll be told to eject it by hand. Untick this if you want to look at the disk in Finder afterwards.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.runningJobIDs.contains(job.id), let progress = model.progress[job.id] {
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction = progress.fraction {
                        ProgressView(value: fraction)
                            .frame(maxWidth: 320)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(progress.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if let last = job.lastRun {
                Text("Last backup: \(last.formatted(date: .abbreviated, time: .shortened)) \u{2014} \(job.lastResult ?? "")")
                    .font(.callout)
                    .foregroundStyle(job.lastSucceeded ? Color.secondary : Color.red)
            } else {
                Text("No backup has run yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            logBox

            HStack(spacing: 10) {
                Button("Remove this disk from the list") {
                    showRemoveConfirm = true
                }
                Text("Removes an old or duplicate entry from the sidebar. Nothing on the disk is touched.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var logBox: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if model.logTail.isEmpty {
                    Text("The log will appear here after the first backup.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.logTail.indices, id: \.self) { index in
                    Text(model.logTail[index])
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(8)
        }
        .frame(height: 150)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // -- choosing what to copy --

    private func chooseFolders(for jobID: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to backup"
        panel.message = "Choose folders, or single files, to copy to this disk"
        if panel.runModal() == .OK {
            model.updateJob(jobID) { j in
                for url in panel.urls {
                    if !j.sources.contains(where: { $0.path == url.path }) {
                        j.sources.append(SourceFolder(path: url.path))
                    }
                }
            }
        }
    }

    // -- restoring --

    private func restore(snapshot: Snapshot) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Restore here"
        panel.message = "Choose an empty folder for the restored files (use New Folder to make one, for example \u{201C}Restored \(snapshot.name)\u{201D})"
        if panel.runModal() == .OK, let url = panel.url {
            model.restore(snapshot: snapshot, into: url.path)
        }
    }
}

// MARK: - Set up a disk sheet

struct PrepareDiskSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPath: String? = nil
    @State private var newName: String = ""
    @State private var busy = false
    @State private var errorText: String = ""

    private var candidates: [Volume] {
        model.volumes.filter { !$0.isSystem && $0.mountPath.hasPrefix("/Volumes/") && $0.name != "Macintosh HD" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set up a backup disk")
                .font(.title2.bold())
            Text("1. Plug the USB stick in.   2. Pick it below.   3. Give it a name.   4. Click Set Up.")
                .foregroundStyle(.secondary)

            if candidates.isEmpty {
                Text("No USB disks are plugged in right now. Plug one in and wait a few seconds, then click Set up again.")
                    .padding(.vertical, 20)
                    .foregroundStyle(.secondary)
            } else {
                List(selection: $selectedPath) {
                    ForEach(candidates) { vol in
                        HStack(spacing: 8) {
                            Image(systemName: "externaldrive")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vol.name)
                                Text("\(vol.format) \u{00B7} \(volumeSize(vol.totalBytes)) total \u{00B7} \(volumeSize(vol.freeBytes)) free")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if vol.hasMarker {
                                Text("already set up")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                        .tag(vol.id)
                    }
                }
                .frame(minHeight: 150, maxHeight: 190)
                .onChange(of: selectedPath) { value in
                    if let path = value, let vol = candidates.first(where: { $0.id == path }) {
                        newName = vol.name
                    }
                }

                HStack {
                    Text("Name for the disk:")
                    TextField("USB stick", text: $newName)
                        .frame(width: 220)
                }
                .disabled(selectedPath == nil)

                Text("This renames the disk itself: it is the label you see next to the drive in Finder. Leave it alone if you already like the name.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !errorText.isEmpty {
                Text(errorText)
                    .font(.callout)
                    .foregroundStyle(Color.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(busy ? "Setting up\u{2026}" : "Set Up This Disk") { prepare() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedPath == nil || busy)
            }
        }
        .padding(24)
        .frame(width: 620)
        .onAppear {
            model.refreshVolumes()
        }
    }

    private func prepare() {
        guard let path = selectedPath, let vol = candidates.first(where: { $0.id == path }) else {
            errorText = "Pick a disk from the list first."
            return
        }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            errorText = "Please give the disk a name."
            return
        }
        if name.contains("/") || name.contains(":") {
            errorText = "A disk name cannot contain / or :"
            return
        }

        busy = true
        errorText = ""

        let token = vol.markerToken ?? UUID().uuidString
        let oldName = vol.name
        let startPath = vol.mountPath

        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String? = nil
            var renameProblem: String? = nil
            var finalPath = startPath
            var finalName = oldName

            // Renaming is optional: if macOS refuses, carry on with the old name.
            if name != oldName {
                do {
                    try DiskService.renameVolume(at: startPath, to: name)
                    Thread.sleep(forTimeInterval: 1.5)
                    finalPath = "/Volumes/" + name
                    finalName = name
                } catch {
                    renameProblem = "The disk is set up, but macOS would not rename it - it is still called \"\(oldName)\". You can rename it in Finder."
                }
            }

            do {
                try DiskService.writeMarker(in: finalPath, token: token)
                let backups = URL(fileURLWithPath: finalPath).appendingPathComponent("Backups", isDirectory: true)
                try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            } catch {
                failure = error.localizedDescription
            }

            DispatchQueue.main.async {
                busy = false
                if let failure = failure {
                    errorText = failure
                    model.refreshVolumes()
                    return
                }
                model.addJob(volumeName: finalName, token: token, volumeUUID: vol.uuid.isEmpty ? nil : vol.uuid)
                if let renameProblem = renameProblem {
                    model.statusText = renameProblem
                    if model.notifyOnFinish {
                        Notifier.show(title: "Disk set up", body: renameProblem)
                    }
                } else {
                    model.statusText = "Disk \"\(finalName)\" is ready."
                }
                dismiss()
            }
        }
    }
}
