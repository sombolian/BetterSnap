import AppKit
import SwiftUI

struct GeneralPage: View {
    @ObservedObject var preferences: SnapPreferences
    var clearRecents: () -> Void
    @State private var listening: SnapCommand?
    @State private var settingUpUpload = false
    @State private var uploads = UploadAccount.destination != nil

    var body: some View {
        SettingsGroup("Shortcuts") {
            ForEach(SnapCommand.allCases, id: \.self) { command in
                if command != SnapCommand.allCases.first { SettingsDivider() }
                ShortcutRow(command: command, preferences: preferences, listening: $listening)
            }
        }
        SettingsGroup {
            LoginItemRow()
            SettingsDivider()
            ToggleRow("Keep recent snips", $preferences.settings.remember, detail: "The last \(RecentSnips.limit), on this Mac only.")
            SettingsDivider()
            ActionRow("Upload to your storage", detail: uploads ? "Right-click a snip to upload it." : "Off. Works with S3 and Cloudflare R2.",
                      button: uploads ? "Change…" : "Set up…") { settingUpUpload = true }
        }
        .onChange(of: preferences.settings.remember) { _, on in if !on { clearRecents() } }
        .sheet(isPresented: $settingUpUpload) {
            UploadSetup {
                settingUpUpload = false
                uploads = UploadAccount.destination != nil
            }
        }
    }
}

struct CapturePage: View {
    @ObservedObject var preferences: SnapPreferences

    var body: some View {
        SettingsGroup {
            ChoiceRow("After a snip", $preferences.settings.after, AfterSnip.allCases.map { ($0, $0.title) },
                      detail: "Every snip is copied right away.")
            SettingsDivider()
            ToggleRow("Window shadow", $preferences.settings.windowShadow, detail: "When you snip a single window.")
        }
        SettingsGroup {
            ToggleRow("Save every snip", $preferences.settings.autosave)
            SettingsDivider()
            FolderRow("Folder", path: $preferences.settings.folder)
            SettingsDivider()
            ChoiceRow("Format", $preferences.settings.format, SnapFormat.allCases.map { ($0, $0.rawValue) })
        }
    }
}

struct RecordingPage: View {
    @ObservedObject var preferences: SnapPreferences

    var body: some View {
        SettingsGroup {
            FolderRow("Save to", path: $preferences.settings.movieFolder)
            SettingsDivider()
            ChoiceRow("Frame rate", $preferences.settings.frameRate, [(30, "30 fps"), (60, "60 fps")])
            SettingsDivider()
            ToggleRow("Count down from three", $preferences.settings.countdown)
            if RecordingSession.canRecordMicrophone {
                SettingsDivider()
                ToggleRow("Show clicks", $preferences.settings.showsClicks)
            }
        }
    }
}

struct FolderRow: View {
    var label: String
    @Binding var path: String

    init(_ label: String, path: Binding<String>) {
        self.label = label
        _path = path
    }

    var body: some View {
        SettingsRow(label, detail: (path as NSString).abbreviatingWithTildeInPath) {
            Button("Choose…", action: choose).systemGlassButton()
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}
