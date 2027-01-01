import AppKit
import SwiftUI

public struct SettingsView: View {
    @ObservedObject public var store: StoryKitStore

    // General
    @AppStorage("appearanceMode") private var appearanceMode = "system"
    @AppStorage("locale") private var locale = "zh-CN"
    @AppStorage("defaultFontPreset") private var defaultFontPreset = "default"
    @AppStorage("defaultWorldWidth") private var defaultWorldWidth = 768
    @AppStorage("atlasStyle") private var atlasStyle = "physical"
    @AppStorage("defaultSettleTheme") private var defaultSettleTheme = "ink"
    @AppStorage("defaultOrnaments") private var defaultOrnaments = true
    @AppStorage("defaultContours") private var defaultContours = true
    @AppStorage("defaultGraticule") private var defaultGraticule = true

    // Rendering & 3D
    @AppStorage("defaultPipelineMode") private var defaultPipelineMode = "pureVector"
    @AppStorage("shadowSoftness") private var shadowSoftness = 3.0
    @AppStorage("defaultAerialLook") private var defaultAerialLook = "natural"
    @AppStorage("aerialClouds") private var aerialClouds = true
    @AppStorage("aerialHaze") private var aerialHaze = true
    @AppStorage("aerialMiniatures") private var aerialMiniatures = true
    @AppStorage("dayCycle") private var dayCycle = false
    @AppStorage("defaultHoloPalette") private var defaultHoloPalette = "tactical"
    @AppStorage("defaultTown3DStyle") private var defaultTown3DStyle = "realistic"
    @AppStorage("defaultTown3DWear") private var defaultTown3DWear = 0.5

    // Export & Storage
    @AppStorage("defaultExportFormat") private var defaultExportFormat = "png"
    @AppStorage("exportPNGMaxPx") private var exportPNGMaxPx = 3200
    @AppStorage("defaultExportDirectory") private var defaultExportDirectory = ""

    @State private var showResetConfirm = false

    public init(store: StoryKitStore) {
        self.store = store
    }

    public var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("storykit.settings.tab.general", systemImage: "gearshape")
                }

            renderingTab
                .tabItem {
                    Label("storykit.settings.tab.graphics", systemImage: "cube.transparent")
                }

            exportTab
                .tabItem {
                    Label("storykit.settings.tab.export", systemImage: "square.and.arrow.up")
                }

            engineTab
                .tabItem {
                    Label("storykit.settings.tab.engine", systemImage: "cpu")
                }
        }
        .frame(width: 560, height: 500)
        .onChange(of: appearanceMode) { store.syncFromSettings() }
        .onChange(of: locale) { store.syncFromSettings() }
        .onChange(of: defaultFontPreset) { store.syncFromSettings() }
        .onChange(of: defaultWorldWidth) { store.syncFromSettings() }
        .onChange(of: atlasStyle) { store.syncFromSettings() }
        .onChange(of: defaultSettleTheme) { store.syncFromSettings() }
        .onChange(of: defaultOrnaments) { store.syncFromSettings() }
        .onChange(of: defaultContours) { store.syncFromSettings() }
        .onChange(of: defaultGraticule) { store.syncFromSettings() }
        .onChange(of: defaultPipelineMode) { store.syncFromSettings() }
        .onChange(of: shadowSoftness) { store.syncFromSettings() }
        .onChange(of: defaultAerialLook) { store.syncFromSettings() }
        .onChange(of: aerialClouds) { store.syncFromSettings() }
        .onChange(of: aerialHaze) { store.syncFromSettings() }
        .onChange(of: aerialMiniatures) { store.syncFromSettings() }
        .onChange(of: dayCycle) { store.syncFromSettings() }
        .onChange(of: defaultHoloPalette) { store.syncFromSettings() }
        .onChange(of: defaultTown3DStyle) { store.syncFromSettings() }
        .onChange(of: defaultTown3DWear) { store.syncFromSettings() }
    }

    // MARK: - Tab 1: General

    private var generalTab: some View {
        Form {
            Section {
                Picker("storykit.settings.appearance", selection: $appearanceMode) {
                    Text("storykit.settings.appearance.system").tag("system")
                    Text("storykit.settings.appearance.light").tag("light")
                    Text("storykit.settings.appearance.dark").tag("dark")
                }
                .pickerStyle(.segmented)

                Picker("storykit.settings.language", selection: $locale) {
                    Text("storykit.language.zh_cn").tag("zh-CN")
                    Text("storykit.language.en").tag("en")
                    Text("storykit.language.ja").tag("ja")
                }

                if let fonts = store.catalog?.fontPresets, !fonts.isEmpty {
                    Picker("storykit.settings.font_preset", selection: $defaultFontPreset) {
                        ForEach(fonts) { font in
                            Text(font.name).tag(font.id)
                        }
                    }
                }
            } header: {
                Text("storykit.settings.section.language_typography")
            }

            Section {
                Picker("storykit.settings.default_resolution", selection: $defaultWorldWidth) {
                    Text("storykit.settings.res.512").tag(512)
                    Text("storykit.settings.res.768").tag(768)
                    Text("storykit.settings.res.1024").tag(1024)
                    Text("storykit.settings.res.1536").tag(1536)
                }

                Picker("storykit.settings.default_style", selection: $atlasStyle) {
                    Text("storykit.style.physical").tag("physical")
                    Text("storykit.style.fantasy").tag("fantasy")
                    Text("storykit.style.nautical").tag("nautical")
                    Text("storykit.style.teyvat").tag("teyvat")
                    Text("storykit.style.ink").tag("ink")
                    Text("storykit.style.yutu").tag("yutu")
                    Text("storykit.style.topo").tag("topo")
                    Text("storykit.style.political").tag("political")
                    Text("storykit.style.strategy").tag("strategy")
                }

                if let themes = store.catalog?.settleThemes, !themes.isEmpty {
                    Picker("storykit.settings.default_settle_theme", selection: $defaultSettleTheme) {
                        ForEach(themes) { theme in
                            Text(theme.name).tag(theme.id)
                        }
                    }
                }
            } header: {
                Text("storykit.settings.section.new_world_defaults")
            }

            Section {
                Toggle("storykit.settings.ornaments", isOn: $defaultOrnaments)
                Toggle("storykit.settings.contours", isOn: $defaultContours)
                Toggle("storykit.settings.graticule", isOn: $defaultGraticule)
            } header: {
                Text("storykit.settings.section.map_layers")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Tab 2: Rendering & 3D

    private var renderingTab: some View {
        Form {
            Section {
                Picker("storykit.settings.pipeline_mode", selection: $defaultPipelineMode) {
                    Text("storykit.settings.pipeline.pure_vector").tag("pureVector")
                    Text("storykit.settings.pipeline.metal_hybrid").tag("metalHybrid")
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("storykit.settings.shadow_softness")
                        Spacer()
                        Text(String(format: "%.1f", shadowSoftness))
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $shadowSoftness, in: 0...10, step: 0.5)
                }
            } header: {
                Text("storykit.settings.section.2d_rendering")
            } footer: {
                Text("storykit.settings.pipeline_footer")
            }

            Section {
                Picker("storykit.settings.aerial_look", selection: $defaultAerialLook) {
                    Text("storykit.aerial.look.natural").tag("natural")
                    Text("storykit.aerial.look.neutral").tag("neutral")
                    Text("storykit.aerial.look.negative").tag("negative")
                    Text("storykit.aerial.look.slide").tag("slide")
                    Text("storykit.aerial.look.tungsten").tag("tungsten")
                    Text("storykit.aerial.look.faded").tag("faded")
                    Text("storykit.aerial.look.mono").tag("mono")
                    Text("storykit.aerial.look.sepia").tag("sepia")
                }

                Toggle("storykit.settings.aerial_clouds", isOn: $aerialClouds)
                Toggle("storykit.settings.aerial_haze", isOn: $aerialHaze)
                Toggle("storykit.settings.aerial_miniatures", isOn: $aerialMiniatures)
                Toggle("storykit.settings.day_cycle", isOn: $dayCycle)
            } header: {
                Text("storykit.settings.section.3d_aerial")
            }

            Section {
                Picker("storykit.settings.holo_palette", selection: $defaultHoloPalette) {
                    Text("storykit.holo.tactical").tag("tactical")
                    Text("storykit.holo.crimson").tag("crimson")
                    Text("storykit.holo.phosphor").tag("phosphor")
                    Text("storykit.holo.arctic").tag("arctic")
                }
                .pickerStyle(.segmented)

                Picker("storykit.settings.town3d_style", selection: $defaultTown3DStyle) {
                    Text("storykit.town3d.realistic").tag("realistic")
                    Text("storykit.town3d.painted").tag("painted")
                    Text("storykit.town3d.line").tag("line")
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("storykit.settings.town3d_wear")
                        Spacer()
                        Text("\(Int(round(defaultTown3DWear * 100)))%")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $defaultTown3DWear, in: 0...1, step: 0.05)
                }
            } header: {
                Text("storykit.settings.section.3d_holo_town")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Tab 3: Export & Storage

    private var exportTab: some View {
        Form {
            Section {
                Picker("storykit.settings.default_format", selection: $defaultExportFormat) {
                    Text("storykit.format.png").tag("png")
                    Text("storykit.format.svg").tag("svg")
                }
                .pickerStyle(.segmented)

                Picker("storykit.settings.png_max_px", selection: $exportPNGMaxPx) {
                    Text("storykit.settings.png.2048").tag(2048)
                    Text("storykit.settings.png.3200").tag(3200)
                    Text("storykit.settings.png.4096").tag(4096)
                    Text("storykit.settings.png.6144").tag(6144)
                }

                LabeledContent("storykit.settings.export_directory") {
                    HStack(spacing: 8) {
                        if defaultExportDirectory.isEmpty {
                            Text("storykit.settings.ask_every_time")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text((defaultExportDirectory as NSString).abbreviatingWithTildeInPath)
                                .font(.callout)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 200, alignment: .trailing)
                        }

                        Button("storykit.settings.choose_button") {
                            chooseExportDirectory()
                        }

                        if !defaultExportDirectory.isEmpty {
                            Button {
                                NSWorkspace.shared.open(URL(fileURLWithPath: defaultExportDirectory))
                            } label: {
                                Image(systemName: "folder")
                            }
                            .help(Text("storykit.settings.reveal_in_finder"))

                            Button {
                                defaultExportDirectory = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(Text("storykit.settings.clear_button"))
                        }
                    }
                }
            } header: {
                Text("storykit.settings.section.quick_export")
            } footer: {
                Text("storykit.settings.export_footer")
            }

            Section {
                LabeledContent("storykit.settings.library_count") {
                    Text("\(store.library.entries.count)")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                LabeledContent("storykit.settings.library_location") {
                    HStack(spacing: 8) {
                        Text((store.library.directoryURL.path as NSString).abbreviatingWithTildeInPath)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 210, alignment: .trailing)

                        Button("storykit.settings.open_in_finder") {
                            NSWorkspace.shared.open(store.library.directoryURL)
                        }
                    }
                }
            } header: {
                Text("storykit.settings.section.world_library")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Tab 4: Engine & Diagnostics

    private var engineTab: some View {
        Form {
            Section {
                LabeledContent("storykit.settings.engine_arch") {
                    Text("ZeroKit · Metal · JavaScriptCore (FTL JIT)")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }

                LabeledContent("storykit.settings.app_version") {
                    Text("\(appShortVersion) (\(appBuildVersion))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                LabeledContent("storykit.settings.memory_footprint") {
                    HStack(spacing: 10) {
                        Text("\(store.memoryMB) MB")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)

                        Button("storykit.settings.reclaim_memory") {
                            store.reclaimEngineMemoryNow()
                        }
                    }
                }

                if let plugins = store.catalog?.pluginInfos, !plugins.isEmpty {
                    let activeCount = plugins.filter { !store.disabledPlugins.contains($0.id) }.count
                    LabeledContent("storykit.settings.active_plugins") {
                        Text("\(activeCount) / \(plugins.count)")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("storykit.settings.section.runtime")
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("storykit.settings.reset_defaults_title")
                        Text("storykit.settings.reset_defaults_desc")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("storykit.settings.reset_defaults_button", role: .destructive) {
                        showResetConfirm = true
                    }
                }
            } header: {
                Text("storykit.settings.section.maintenance")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .confirmationDialog(
            "storykit.settings.reset_confirm_title",
            isPresented: $showResetConfirm,
            titleVisibility: .visible
        ) {
            Button("storykit.settings.reset_defaults_button", role: .destructive) {
                store.resetAllPreferencesToDefaults()
            }
            Button("storykit.settings.cancel", role: .cancel) {}
        } message: {
            Text("storykit.settings.reset_confirm_message")
        }
    }

    private var appShortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0-alpha.2"
    }

    private var appBuildVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "5"
    }

    private func chooseExportDirectory() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.canCreateDirectories = true

        if openPanel.runModal() == .OK, let selectedURL = openPanel.url {
            defaultExportDirectory = selectedURL.path
        }
    }
}
