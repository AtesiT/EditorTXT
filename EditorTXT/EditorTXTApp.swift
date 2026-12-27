import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Системная"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var document: EditorDocument?
    private var pendingTerminationReplies = 0

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let document, document.isEdited else {
            return .terminateNow
        }

        pendingTerminationReplies += 1

        if pendingTerminationReplies == 1 {
            document.confirmDiscardChanges { [weak self] canProceed in
                guard let self = self else { return }
                let replies = self.pendingTerminationReplies
                self.pendingTerminationReplies = 0
                for _ in 0..<replies {
                    NSApp.reply(toApplicationShouldTerminate: canProceed)
                }
            }
        }

        return .terminateLater
    }
}

@main
struct EditorTXTApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var document = EditorDocument()
    @AppStorage("appTheme") private var themeRawValue: String = AppTheme.system.rawValue

    private var currentTheme: AppTheme {
        AppTheme(rawValue: themeRawValue) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(document)
                .frame(minWidth: 500, minHeight: 400)
                .preferredColorScheme(currentTheme.colorScheme)
                .onAppear {
                    appDelegate.document = document
                }
                .onChange(of: document.isEdited) { _ in
                    appDelegate.document = document
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New") {
                    document.newDocument()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Open...") {
                    document.openFile()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandGroup(replacing: .saveItem) {
                Button("Save") {
                    document.saveFile()
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Save As...") {
                    document.saveFileAs()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            }

            CommandGroup(after: .textEditing) {
                Divider()

                Button("Find...") {
                    document.isReplaceRowVisible = false
                    document.isSearchBarVisible.toggle()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Find and Replace...") {
                    document.isSearchBarVisible = true
                    document.isReplaceRowVisible = true
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            }

            CommandMenu("View") {
                ForEach(AppTheme.allCases) { theme in
                    Toggle(isOn: Binding(
                        get: { currentTheme == theme },
                        set: { isOn in
                            if isOn {
                                themeRawValue = theme.rawValue
                            }
                        }
                    )) {
                        Text(theme.title)
                    }
                }
            }
        }
    }
}
