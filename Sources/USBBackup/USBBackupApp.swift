import SwiftUI
import AppKit

@main
struct USBBackupApp: App {
    @StateObject private var model: AppModel

    init() {
        let created = AppModel()
        created.start()
        _model = StateObject(wrappedValue: created)
    }

    var body: some Scene {
        WindowGroup("USB Backup", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .defaultSize(width: 960, height: 640)

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
        } label: {
            Image(systemName: "externaldrive")
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open USB Backup") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }

        Divider()

        if model.jobs.isEmpty {
            Button("No disks set up yet") {}
                .disabled(true)
        } else {
            ForEach(model.jobs) { job in
                Button("Back up now: \(job.volumeName)") {
                    model.startBackup(jobID: job.id, volumePath: nil)
                }
                .disabled(model.runningJobIDs.contains(job.id) || !model.isPluggedIn(token: job.token))
            }
        }

        Divider()

        Button("Quit USB Backup") {
            NSApp.terminate(nil)
        }
    }
}
