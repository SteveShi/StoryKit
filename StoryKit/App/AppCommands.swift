import SwiftUI

public struct AppCommands: Commands {
    @ObservedObject public var store: StoryKitStore
    public let sceneController: StoryKitSceneController
    @Binding public var showWhatsNew: Bool

    public init(store: StoryKitStore, sceneController: StoryKitSceneController, showWhatsNew: Binding<Bool>) {
        self.store = store
        self.sceneController = sceneController
        self._showWhatsNew = showWhatsNew
    }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(String(localized: "storykit.menu.new_world")) {
                store.rollNewRandomSeed()
            }
            .keyboardShortcut("n", modifiers: .command)

            Button(String(localized: "storykit.menu.open")) {
                store.openProjectDialog()
            }
            .keyboardShortcut("o", modifiers: .command)
        }

        CommandGroup(after: .saveItem) {
            Button(String(localized: "storykit.menu.save")) {
                store.saveProjectDialog()
            }
            .keyboardShortcut("s", modifiers: .command)

            Divider()

            Button(String(localized: "storykit.menu.quick_export")) {
                store.exportDefaultMap()
            }
            .keyboardShortcut("e", modifiers: .command)

            Menu(String(localized: "storykit.menu.export_map")) {
                Button(String(localized: "storykit.menu.export_png")) {
                    store.exportPNG()
                }

                Button(String(localized: "storykit.menu.export_svg")) {
                    store.exportSVG()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }

        // Help Menu according to Apple HIG and project rules:
        // WhatsNewSheetView entry MUST be placed ONLY in the Help menu
        CommandGroup(replacing: .help) {
            Button(String(localized: "storykit.menu.whats_new")) {
                showWhatsNew = true
            }

            Divider()

            Link(
                String(localized: "storykit.menu.online_docs"),
                destination: URL(string: "https://github.com/Jannchie/cartographer")!
            )

            Link(
                String(localized: "storykit.menu.report_issue"),
                destination: URL(string: "https://github.com/Jannchie/cartographer/issues")!
            )
        }
    }
}
