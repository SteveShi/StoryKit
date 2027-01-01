import Foundation
import simd

public enum StoryKitModule: String, CaseIterable, Sendable {
    case world
    case settlement
    case grow
}

public enum WorldRenderPipelineMode: String, CaseIterable, Sendable {
    case metalHybrid    // Metal Compute Imhof relief + Cartographer vector overlay
    case pureVector     // Full Cartographer DisplayList vector parchment
}

public enum WorldSourceMode: String, CaseIterable, Sendable {
    case random         // Procedural tectonics + erosion + climate
    case earth          // Real Earth coastlines/topography (ETOPO), procedural climate & realms
    case earthReal      // Real Earth topography + climate + biomes + rivers + natural names
}

public enum TerrainBrushTool: String, CaseIterable, Sendable {
    case pan            // Default pan/zoom tool
    case raise          // Raise terrain (+km)
    case lower          // Lower terrain (-km)
    case flatten        // Smooth / flatten terrain delta
}

public struct WorldPreset: Sendable, Equatable {
    public let id: String
    public let zh: String
    public let en: String
    public let ja: String
    public let landRatio: Double
    public let plates: Int
    public let mountains: Double
    public let coastRoughness: Double
    public let rainfall: Double
    public let temperature: Double
    public let latNorth: Int
    public let latSouth: Int
    public let globe: Bool

    public static let all: [WorldPreset] = [
        WorldPreset(id: "continent", zh: "大陆", en: "Continents", ja: "大陸", landRatio: 0.36, plates: 14, mountains: 1.0, coastRoughness: 0.55, rainfall: 1.0, temperature: 0, latNorth: 64, latSouth: 14, globe: false),
        WorldPreset(id: "archipelago", zh: "群岛", en: "Islands", ja: "群島", landRatio: 0.20, plates: 22, mountains: 1.2, coastRoughness: 0.85, rainfall: 1.2, temperature: 3, latNorth: 30, latSouth: -30, globe: false),
        WorldPreset(id: "pangaea", zh: "泛大陆", en: "Pangaea", ja: "超大陸", landRatio: 0.56, plates: 9, mountains: 1.3, coastRoughness: 0.40, rainfall: 0.85, temperature: 1, latNorth: 55, latSouth: -40, globe: false),
        WorldPreset(id: "tundra", zh: "冰原", en: "Glacial", ja: "氷原", landRatio: 0.40, plates: 12, mountains: 1.1, coastRoughness: 0.90, rainfall: 0.9, temperature: -9, latNorth: 82, latSouth: 42, globe: false),
        WorldPreset(id: "desert", zh: "沙海", en: "Dunes", ja: "砂海", landRatio: 0.48, plates: 11, mountains: 0.8, coastRoughness: 0.50, rainfall: 0.4, temperature: 5, latNorth: 40, latSouth: 5, globe: false),
        WorldPreset(id: "earthlike", zh: "类地球", en: "Globe", ja: "惑星", landRatio: 0.29, plates: 16, mountains: 1.1, coastRoughness: 0.60, rainfall: 1.0, temperature: 0, latNorth: 80, latSouth: -62, globe: true),
    ]
}

public struct StyleOption: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let desc: String
    public let paper: [Int]

    public var paperRGB: SIMD3<Float> {
        guard paper.count >= 3 else { return SIMD3<Float>(0.93, 0.91, 0.85) }
        return SIMD3<Float>(Float(paper[0]) / 255.0, Float(paper[1]) / 255.0, Float(paper[2]) / 255.0)
    }
}

public struct NamedOption: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let desc: String?
    public let tip: String?

    public init(id: String, name: String, desc: String? = nil, tip: String? = nil) {
        self.id = id
        self.name = name
        self.desc = desc
        self.tip = tip
    }
}

public struct KernelCatalog: Codable, Sendable {
    public let lang: String
    public let atlasStyles: [StyleOption]
    public let settleThemes: [StyleOption]
    public let cultures: [NamedOption]
    public let settings: [NamedOption]
    public let namingStyles: [NamedOption]
    public let plugins: [NamedOption]
    public let pluginInfos: [PluginInfoModel]
    public let fontPresets: [NamedOption]
    public let settlementFunctions: [NamedOption]
    public let settlementMotifs: [NamedOption]
    public let settlementPlansByCulture: [String: [NamedOption]]
    public let settlementFeatureGroups: [NamedOption]
    public let settlementFeatures: [FeatureDefModel]
    public let landUses: [LandUseDefModel]

    public init(
        lang: String = "zh",
        atlasStyles: [StyleOption] = [],
        settleThemes: [StyleOption] = [],
        cultures: [NamedOption] = [],
        settings: [NamedOption] = [],
        namingStyles: [NamedOption] = [],
        plugins: [NamedOption] = [],
        pluginInfos: [PluginInfoModel] = [],
        fontPresets: [NamedOption] = [],
        settlementFunctions: [NamedOption] = [],
        settlementMotifs: [NamedOption] = [],
        settlementPlansByCulture: [String: [NamedOption]] = [:],
        settlementFeatureGroups: [NamedOption] = [],
        settlementFeatures: [FeatureDefModel] = [],
        landUses: [LandUseDefModel] = []
    ) {
        self.lang = lang
        self.atlasStyles = atlasStyles
        self.settleThemes = settleThemes
        self.cultures = cultures
        self.settings = settings
        self.namingStyles = namingStyles
        self.plugins = plugins
        self.pluginInfos = pluginInfos
        self.fontPresets = fontPresets
        self.settlementFunctions = settlementFunctions
        self.settlementMotifs = settlementMotifs
        self.settlementPlansByCulture = settlementPlansByCulture
        self.settlementFeatureGroups = settlementFeatureGroups
        self.settlementFeatures = settlementFeatures
        self.landUses = landUses
    }

    private enum CodingKeys: String, CodingKey {
        case lang, atlasStyles, settleThemes, cultures, settings, namingStyles, plugins
        case pluginInfos, fontPresets, settlementFunctions, settlementMotifs
        case settlementPlansByCulture, settlementFeatureGroups, settlementFeatures, landUses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lang = try c.decodeIfPresent(String.self, forKey: .lang) ?? "zh"
        atlasStyles = try c.decodeIfPresent([StyleOption].self, forKey: .atlasStyles) ?? []
        settleThemes = try c.decodeIfPresent([StyleOption].self, forKey: .settleThemes) ?? []
        cultures = try c.decodeIfPresent([NamedOption].self, forKey: .cultures) ?? []
        settings = try c.decodeIfPresent([NamedOption].self, forKey: .settings) ?? []
        namingStyles = try c.decodeIfPresent([NamedOption].self, forKey: .namingStyles) ?? []
        plugins = try c.decodeIfPresent([NamedOption].self, forKey: .plugins) ?? []
        pluginInfos = try c.decodeIfPresent([PluginInfoModel].self, forKey: .pluginInfos) ?? []
        fontPresets = try c.decodeIfPresent([NamedOption].self, forKey: .fontPresets) ?? []
        settlementFunctions = try c.decodeIfPresent([NamedOption].self, forKey: .settlementFunctions) ?? []
        settlementMotifs = try c.decodeIfPresent([NamedOption].self, forKey: .settlementMotifs) ?? []
        settlementPlansByCulture = try c.decodeIfPresent([String: [NamedOption]].self, forKey: .settlementPlansByCulture) ?? [:]
        settlementFeatureGroups = try c.decodeIfPresent([NamedOption].self, forKey: .settlementFeatureGroups) ?? []
        settlementFeatures = try c.decodeIfPresent([FeatureDefModel].self, forKey: .settlementFeatures) ?? []
        landUses = try c.decodeIfPresent([LandUseDefModel].self, forKey: .landUses) ?? []
    }
}

public struct WorldParamsModel: Codable, Sendable, Equatable {
    public var seed: String = "aurelia"
    public var width: Int = 768
    public var landRatio: Double = 0.36
    public var plates: Int = 14
    public var mountains: Double = 1.0
    public var erosion: Double = 1.0
    public var rainfall: Double = 1.0
    public var temperature: Double = 0.0
    public var latNorth: Int = 64
    public var latSouth: Int = 14
    public var coastRoughness: Double = 0.55
    public var globe: Bool = false
    public var earth: Bool = false
    public var earthReal: Bool = false
    public var earthRes: String = "15m"
    public var naming: String = "auto"
    public var settlements: Bool = true
    public var setting: String = "classic"
    public var terrainVariant: Int = 0
    public var placeVariant: Int = 0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? "aurelia"
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 768
        landRatio = try c.decodeIfPresent(Double.self, forKey: .landRatio) ?? 0.36
        plates = try c.decodeIfPresent(Int.self, forKey: .plates) ?? 14
        mountains = try c.decodeIfPresent(Double.self, forKey: .mountains) ?? 1.0
        erosion = try c.decodeIfPresent(Double.self, forKey: .erosion) ?? 1.0
        rainfall = try c.decodeIfPresent(Double.self, forKey: .rainfall) ?? 1.0
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.0
        latNorth = try c.decodeIfPresent(Int.self, forKey: .latNorth) ?? 64
        latSouth = try c.decodeIfPresent(Int.self, forKey: .latSouth) ?? 14
        coastRoughness = try c.decodeIfPresent(Double.self, forKey: .coastRoughness) ?? 0.55
        globe = try c.decodeIfPresent(Bool.self, forKey: .globe) ?? false
        earth = try c.decodeIfPresent(Bool.self, forKey: .earth) ?? false
        earthReal = try c.decodeIfPresent(Bool.self, forKey: .earthReal) ?? false
        earthRes = try c.decodeIfPresent(String.self, forKey: .earthRes) ?? "15m"
        naming = try c.decodeIfPresent(String.self, forKey: .naming) ?? "auto"
        settlements = try c.decodeIfPresent(Bool.self, forKey: .settlements) ?? true
        setting = try c.decodeIfPresent(String.self, forKey: .setting) ?? "classic"
        terrainVariant = try c.decodeIfPresent(Int.self, forKey: .terrainVariant) ?? 0
        placeVariant = try c.decodeIfPresent(Int.self, forKey: .placeVariant) ?? 0
    }

    public mutating func apply(preset: WorldPreset) {
        earth = false
        earthReal = false
        globe = preset.globe
        landRatio = preset.landRatio
        plates = preset.plates
        mountains = preset.mountains
        coastRoughness = preset.coastRoughness
        rainfall = preset.rainfall
        temperature = preset.temperature
        latNorth = preset.latNorth
        latSouth = preset.latSouth
    }

    public mutating func apply(source: WorldSourceMode) {
        switch source {
        case .random:
            earth = false
            earthReal = false
            globe = false
            latNorth = 64
            latSouth = 14
        case .earth:
            earth = true
            earthReal = false
            globe = true
            latNorth = 84
            latSouth = -58
        case .earthReal:
            earth = true
            earthReal = true
            globe = true
            latNorth = 84
            latSouth = -58
        }
    }
}

public struct AtlasOptsModel: Codable, Sendable, Equatable {
    public var labels: Bool = true
    public var contours: Bool = true
    public var graticule: Bool = true
    public var hachures: Bool = false
    public var political: String? = nil
    public var ornaments: Bool = true
    public var fontPreset: String = "theme"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        labels = try c.decodeIfPresent(Bool.self, forKey: .labels) ?? true
        contours = try c.decodeIfPresent(Bool.self, forKey: .contours) ?? true
        graticule = try c.decodeIfPresent(Bool.self, forKey: .graticule) ?? true
        hachures = try c.decodeIfPresent(Bool.self, forKey: .hachures) ?? false
        political = try c.decodeIfPresent(String.self, forKey: .political)
        ornaments = try c.decodeIfPresent(Bool.self, forKey: .ornaments) ?? false
        fontPreset = try c.decodeIfPresent(String.self, forKey: .fontPreset) ?? "theme"
    }
}

public struct WorldRealmInfo: Codable, Sendable {
    public let name: String
    public let color: Int
    public let cells: Int
}

public struct WorldCityInfo: Codable, Sendable {
    public let index: Int?
    public let name: String
    public let zh: String?
    public let ja: String?
    public let x: Double
    public let y: Double
    public let kind: String
    public let realmName: String?

    public init(
        index: Int? = nil,
        name: String,
        zh: String? = nil,
        ja: String? = nil,
        x: Double,
        y: Double,
        kind: String,
        realmName: String? = nil
    ) {
        self.index = index
        self.name = name
        self.zh = zh
        self.ja = ja
        self.x = x
        self.y = y
        self.kind = kind
        self.realmName = realmName
    }

    private enum CodingKeys: String, CodingKey {
        case index, name, zh, ja, x, y, kind, realmName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decodeIfPresent(Int.self, forKey: .index)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        zh = try c.decodeIfPresent(String.self, forKey: .zh)
        ja = try c.decodeIfPresent(String.self, forKey: .ja)
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        realmName = try c.decodeIfPresent(String.self, forKey: .realmName)
    }
}

public struct WorldSummary: Codable, Sendable {
    public let elapsedMs: Int
    public let W: Int
    public let H: Int
    public let seed: String
    public let title: String
    public let worldName: String
    public let worldNameZh: String
    public let worldNameJa: String
    public let landPercent: Double
    public let maxElevationKm: Double
    public let riversCount: Int
    public let realmsCount: Int
    public let citiesCount: Int
    public let labelsCount: Int
    public let kmPerCell: Double?
    public let realms: [WorldRealmInfo]
    public let cities: [WorldCityInfo]
    public let trenchKm: Double?
    public let lakesCount: Int?
    public let spanKm: Int?
    public let hasFrozenTerrain: Bool?
    public let hasSketch: Bool?
    public let hasClimateEdits: Bool?
    public let hasRegionEdits: Bool?
    public let editableLabels: [WorldLabelModel]?
    public let human: WorldHumanSummary?
    public let continents: [WorldContinentInfo]?
    public let areas: [WorldAreaModel]?

    private enum CodingKeys: String, CodingKey {
        case elapsedMs, W, H, seed, title, worldName, worldNameZh, worldNameJa
        case landPercent, maxElevationKm, riversCount, realmsCount, citiesCount, labelsCount
        case kmPerCell, realms, cities
        case trenchKm, lakesCount, spanKm, hasFrozenTerrain, hasSketch
        case hasClimateEdits, hasRegionEdits, editableLabels, human, continents, areas
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        elapsedMs = try c.decodeIfPresent(Int.self, forKey: .elapsedMs) ?? 0
        W = try c.decodeIfPresent(Int.self, forKey: .W) ?? 0
        H = try c.decodeIfPresent(Int.self, forKey: .H) ?? 0
        seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        worldName = try c.decodeIfPresent(String.self, forKey: .worldName) ?? ""
        worldNameZh = try c.decodeIfPresent(String.self, forKey: .worldNameZh) ?? worldName
        worldNameJa = try c.decodeIfPresent(String.self, forKey: .worldNameJa) ?? worldName
        landPercent = try c.decodeIfPresent(Double.self, forKey: .landPercent) ?? 0
        maxElevationKm = try c.decodeIfPresent(Double.self, forKey: .maxElevationKm) ?? 0
        riversCount = try c.decodeIfPresent(Int.self, forKey: .riversCount) ?? 0
        realmsCount = try c.decodeIfPresent(Int.self, forKey: .realmsCount) ?? 0
        citiesCount = try c.decodeIfPresent(Int.self, forKey: .citiesCount) ?? 0
        labelsCount = try c.decodeIfPresent(Int.self, forKey: .labelsCount) ?? 0
        kmPerCell = try c.decodeIfPresent(Double.self, forKey: .kmPerCell)
        realms = try c.decodeIfPresent([WorldRealmInfo].self, forKey: .realms) ?? []
        cities = try c.decodeIfPresent([WorldCityInfo].self, forKey: .cities) ?? []
        trenchKm = try c.decodeIfPresent(Double.self, forKey: .trenchKm)
        lakesCount = try c.decodeIfPresent(Int.self, forKey: .lakesCount)
        spanKm = try c.decodeIfPresent(Int.self, forKey: .spanKm)
        hasFrozenTerrain = try c.decodeIfPresent(Bool.self, forKey: .hasFrozenTerrain)
        hasSketch = try c.decodeIfPresent(Bool.self, forKey: .hasSketch)
        hasClimateEdits = try c.decodeIfPresent(Bool.self, forKey: .hasClimateEdits)
        hasRegionEdits = try c.decodeIfPresent(Bool.self, forKey: .hasRegionEdits)
        editableLabels = try c.decodeIfPresent([WorldLabelModel].self, forKey: .editableLabels)
        human = try c.decodeIfPresent(WorldHumanSummary.self, forKey: .human)
        continents = try c.decodeIfPresent([WorldContinentInfo].self, forKey: .continents)
        areas = try c.decodeIfPresent([WorldAreaModel].self, forKey: .areas)
    }
}

public struct WorldLabelModel: Codable, Sendable, Equatable, Identifiable {
    public let index: Int
    public let kind: String
    public let name: String
    public let zh: String
    public let ja: String
    public let x: Double
    public let y: Double

    public var id: Int { index }

    public init(index: Int, kind: String, name: String, zh: String, ja: String = "", x: Double, y: Double) {
        self.index = index
        self.kind = kind
        self.name = name
        self.zh = zh
        self.ja = ja
        self.x = x
        self.y = y
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "city"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        zh = try c.decodeIfPresent(String.self, forKey: .zh) ?? name
        ja = try c.decodeIfPresent(String.self, forKey: .ja) ?? ""
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
    }
}

public enum EditorBaseView: String, CaseIterable, Sendable, Codable {
    case auto
    case relief
    case elevation
    case temperature
    case rain
    case regions
    case sketch
}

/// Zero-copy extracted raw terrain fields from JavaScriptCore TypedArrays for Metal Compute shaders.
public struct WorldFieldData: Sendable {
    public let width: Int
    public let height: Int
    public let elevation: Data       // Float32[W * H]
    public let water: Data           // Float32[W * H]
    public let biome: Data           // UInt8[W * H]
    public let coastDist: Data       // Float32[W * H]
    public let flow: Data            // Float32[W * H]
    public let realm: Data           // Int16[W * H]
    public let temperature: Data     // Float32[W * H]
    public let precipitation: Data   // Float32[W * H]
}

public struct WorldSnapshot: Sendable {
    public let summary: WorldSummary
    public let fields: WorldFieldData
}

public struct SettlementParamsModel: Codable, Sendable, Equatable {
    public var seed: String = "thornwick"
    public var population: Int = 4000
    public var culture: String = "western"
    public var magic: Int = 0
    public var walls: String = "auto"
    public var regularity: Double = 0.2
    public var radial: Double = 0.3
    public var spread: Double = 0.15
    public var river: Bool = true
    public var coast: Bool = false
    public var hills: Bool = false
    public var relief: Double = 0.4
    public var farms: Bool = true
    public var farmland: Double = 0.4
    public var capital: Bool = false
    public var function: String = "balanced"
    public var motif: String = "auto"
    public var plan: String = "organic"
    public var planStrength: Double = 0.7
    public var wallBend: Double = 0.35
    public var terrainSeed: String = ""
    public var flat: Bool = false
    public var counts: [String: Int] = [:]
    public var name: String? = nil
    public var nameZh: String? = nil
    public var nameJa: String? = nil

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? "thornwick"
        population = try c.decodeIfPresent(Int.self, forKey: .population) ?? 4000
        culture = try c.decodeIfPresent(String.self, forKey: .culture) ?? "western"
        magic = try c.decodeIfPresent(Int.self, forKey: .magic) ?? 0
        walls = try c.decodeIfPresent(String.self, forKey: .walls) ?? "auto"
        regularity = try c.decodeIfPresent(Double.self, forKey: .regularity) ?? 0.2
        radial = try c.decodeIfPresent(Double.self, forKey: .radial) ?? 0.3
        spread = try c.decodeIfPresent(Double.self, forKey: .spread) ?? 0.15
        river = try c.decodeIfPresent(Bool.self, forKey: .river) ?? true
        coast = try c.decodeIfPresent(Bool.self, forKey: .coast) ?? false
        hills = try c.decodeIfPresent(Bool.self, forKey: .hills) ?? false
        relief = try c.decodeIfPresent(Double.self, forKey: .relief) ?? 0.4
        farms = try c.decodeIfPresent(Bool.self, forKey: .farms) ?? true
        farmland = try c.decodeIfPresent(Double.self, forKey: .farmland) ?? 0.4
        capital = try c.decodeIfPresent(Bool.self, forKey: .capital) ?? false
        function = try c.decodeIfPresent(String.self, forKey: .function) ?? "balanced"
        motif = try c.decodeIfPresent(String.self, forKey: .motif) ?? "auto"
        plan = try c.decodeIfPresent(String.self, forKey: .plan) ?? "organic"
        planStrength = try c.decodeIfPresent(Double.self, forKey: .planStrength) ?? 0.7
        wallBend = try c.decodeIfPresent(Double.self, forKey: .wallBend) ?? 0.35
        terrainSeed = try c.decodeIfPresent(String.self, forKey: .terrainSeed) ?? ""
        flat = try c.decodeIfPresent(Bool.self, forKey: .flat) ?? false
        counts = try c.decodeIfPresent([String: Int].self, forKey: .counts) ?? [:]
        name = try c.decodeIfPresent(String.self, forKey: .name)
        nameZh = try c.decodeIfPresent(String.self, forKey: .nameZh)
        nameJa = try c.decodeIfPresent(String.self, forKey: .nameJa)
    }
}

public struct SettlementOptsModel: Codable, Sendable, Equatable {
    public var labels: Bool = true
    public var contours: Bool = true
    public var ornaments: Bool = true
    public var view: String = "map"     // "map" | "zoning"
    public var hidden: [String] = []

    public var isZoning: Bool {
        get { view == "zoning" }
        set { view = newValue ? "zoning" : "map" }
    }

    public init() {}
}

public struct SettlementSummary: Codable, Sendable {
    public let elapsedMs: Int
    public let title: String
    public let name: String
    public let nameZh: String
    public let nameJa: String
    public let population: Int
    public let culture: String
    public let width: Double
    public let height: Double
    public let wardsCount: Int
    public let buildingsCount: Int
    public let roadsCount: Int
    public let houses: Int?
    public let households: Int?
    public let areaHa: Double?
    public let densityPerHa: Double?
    public let spanKm: Double?
    public let gatesCount: Int?
    public let crossingsCount: Int?
    public let resolvedCounts: [String: Int]?
    public let landUseStats: [SettlementLandUseStat]?
    public let peopleStats: [SettlementPeopleStat]?
    public let regions: [SettlementRegionModel]?

    private enum CodingKeys: String, CodingKey {
        case elapsedMs, title, name, nameZh, nameJa, population, culture
        case width, height, wardsCount, buildingsCount, roadsCount
        case houses, households, areaHa, densityPerHa, spanKm, gatesCount, crossingsCount
        case resolvedCounts, landUseStats, peopleStats, regions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        elapsedMs = try c.decodeIfPresent(Int.self, forKey: .elapsedMs) ?? 0
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        nameZh = try c.decodeIfPresent(String.self, forKey: .nameZh) ?? name
        nameJa = try c.decodeIfPresent(String.self, forKey: .nameJa) ?? ""
        population = try c.decodeIfPresent(Int.self, forKey: .population) ?? 0
        culture = try c.decodeIfPresent(String.self, forKey: .culture) ?? ""
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 0
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? 0
        wardsCount = try c.decodeIfPresent(Int.self, forKey: .wardsCount) ?? 0
        buildingsCount = try c.decodeIfPresent(Int.self, forKey: .buildingsCount) ?? 0
        roadsCount = try c.decodeIfPresent(Int.self, forKey: .roadsCount) ?? 0
        houses = try c.decodeIfPresent(Int.self, forKey: .houses)
        households = try c.decodeIfPresent(Int.self, forKey: .households)
        areaHa = try c.decodeIfPresent(Double.self, forKey: .areaHa)
        densityPerHa = try c.decodeIfPresent(Double.self, forKey: .densityPerHa)
        spanKm = try c.decodeIfPresent(Double.self, forKey: .spanKm)
        gatesCount = try c.decodeIfPresent(Int.self, forKey: .gatesCount)
        crossingsCount = try c.decodeIfPresent(Int.self, forKey: .crossingsCount)
        resolvedCounts = try c.decodeIfPresent([String: Int].self, forKey: .resolvedCounts)
        landUseStats = try c.decodeIfPresent([SettlementLandUseStat].self, forKey: .landUseStats)
        peopleStats = try c.decodeIfPresent([SettlementPeopleStat].self, forKey: .peopleStats)
        regions = try c.decodeIfPresent([SettlementRegionModel].self, forKey: .regions)
    }
}

public struct GrowParamsModel: Codable, Sendable, Equatable {
    public var seed: String = "aki"
    public var culture: String = "wa"
    public var horizon: Int = 3000
    public var river: Bool = true
    public var coast: Bool = false
    public var hills: Bool = false
    public var relief: Double = 0.3
    public var flat: Bool = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? "aki"
        culture = try c.decodeIfPresent(String.self, forKey: .culture) ?? "wa"
        horizon = try c.decodeIfPresent(Int.self, forKey: .horizon) ?? 3000
        river = try c.decodeIfPresent(Bool.self, forKey: .river) ?? true
        coast = try c.decodeIfPresent(Bool.self, forKey: .coast) ?? false
        hills = try c.decodeIfPresent(Bool.self, forKey: .hills) ?? false
        relief = try c.decodeIfPresent(Double.self, forKey: .relief) ?? 0.3
        flat = try c.decodeIfPresent(Bool.self, forKey: .flat) ?? false
    }
}

public struct GrowSummary: Codable, Sendable, Equatable {
    public let elapsedMs: Int
    public let seed: String
    public let culture: String
    public let tick: Int
    public let population: Int
    public let horizon: Int
    public let lotsCount: Int
    public let fieldsCount: Int
    public let roadsCount: Int
    public let completed: Bool
    public let households: Int?
    public let width: Double?
    public let height: Double?
    public let flat: Bool?
    public let lotsByUse: [GrowUseStat]?
    public let roadsByKind: [GrowRoadStat]?

    private enum CodingKeys: String, CodingKey {
        case elapsedMs, seed, culture, tick, population, horizon
        case lotsCount, fieldsCount, roadsCount, completed
        case households, width, height, flat, lotsByUse, roadsByKind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        elapsedMs = try c.decodeIfPresent(Int.self, forKey: .elapsedMs) ?? 0
        seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? ""
        culture = try c.decodeIfPresent(String.self, forKey: .culture) ?? ""
        tick = try c.decodeIfPresent(Int.self, forKey: .tick) ?? 0
        population = try c.decodeIfPresent(Int.self, forKey: .population) ?? 0
        horizon = try c.decodeIfPresent(Int.self, forKey: .horizon) ?? 0
        lotsCount = try c.decodeIfPresent(Int.self, forKey: .lotsCount) ?? 0
        fieldsCount = try c.decodeIfPresent(Int.self, forKey: .fieldsCount) ?? 0
        roadsCount = try c.decodeIfPresent(Int.self, forKey: .roadsCount) ?? 0
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
        households = try c.decodeIfPresent(Int.self, forKey: .households)
        width = try c.decodeIfPresent(Double.self, forKey: .width)
        height = try c.decodeIfPresent(Double.self, forKey: .height)
        flat = try c.decodeIfPresent(Bool.self, forKey: .flat)
        lotsByUse = try c.decodeIfPresent([GrowUseStat].self, forKey: .lotsByUse)
        roadsByKind = try c.decodeIfPresent([GrowRoadStat].self, forKey: .roadsByKind)
    }
}

// MARK: - P1.5 Stage 2 Additions (purely additive, backwards compatible)

public enum WorldInspectorTab: String, CaseIterable, Sendable, Codable {
    case terrain, nature, human, appearance, stats
}

public enum WorldCanvasMode: String, CaseIterable, Sendable, Codable {
    case paper, areas, aerial, holo, edit
}

public enum AerialLookID: String, CaseIterable, Sendable, Codable {
    case natural, neutral, negative, slide, tungsten, faded, mono, sepia
}

public enum SettlementCanvasMode: String, CaseIterable, Sendable, Codable {
    case map, regions, town3d
}

public enum HoloPaletteID: String, CaseIterable, Sendable, Codable {
    case tactical, crimson, phosphor, arctic
}

public enum Town3DStyleMode: String, CaseIterable, Sendable, Codable {
    case realistic, painted, line
}

public enum WorldBrushTool: String, CaseIterable, Sendable, Codable {
    case pan, raise, lower, flatten
    case warm, cool, wet, dry
    case continentPick, continentNew, continentAdd, continentRemove
    case placePick, placeAdd
    case sketchLand, sketchSea, sketchRidge
}

public enum SettlementInspectorTab: String, CaseIterable, Sendable, Codable {
    case generate, features, style, regions, stats
}

public enum GrowInspectorTab: String, CaseIterable, Sendable, Codable {
    case inspector, map
}

public enum GrowTool: String, CaseIterable, Sendable, Codable {
    case select, road, build, terrain, demolish
}

public struct PluginInfoModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let desc: String
    public let dev: Bool
    public let required: Bool
    public let enabled: Bool
    public let requires: [String]

    public init(id: String, name: String, desc: String = "", dev: Bool = false, required: Bool = false, enabled: Bool = true, requires: [String] = []) {
        self.id = id
        self.name = name
        self.desc = desc
        self.dev = dev
        self.required = required
        self.enabled = enabled
        self.requires = requires
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        desc = try c.decodeIfPresent(String.self, forKey: .desc) ?? ""
        dev = try c.decodeIfPresent(Bool.self, forKey: .dev) ?? false
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        requires = try c.decodeIfPresent([String].self, forKey: .requires) ?? []
    }
}

public struct FeatureDefModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let group: String
    public let name: String
    public let magic: Int
    public let minPop: Int

    public init(id: String, group: String = "", name: String = "", magic: Int = 0, minPop: Int = 0) {
        self.id = id
        self.group = group
        self.name = name
        self.magic = magic
        self.minPop = minPop
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        magic = try c.decodeIfPresent(Int.self, forKey: .magic) ?? 0
        minPop = try c.decodeIfPresent(Int.self, forKey: .minPop) ?? 0
    }
}

public struct LandUseDefModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let color: String

    public init(id: String, name: String = "", color: String = "#888888") {
        self.id = id
        self.name = name
        self.color = color
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#888888"
    }
}

public struct WorldHumanRealmInfo: Codable, Sendable, Equatable, Identifiable {
    public let i: Int
    public let name: String
    public let zh: String
    public let ja: String
    public let counties: Int
    public let provinces: Int
    public let roleName: String
    public let x: Double
    public let y: Double

    public var id: Int { i }

    public init(i: Int, name: String = "", zh: String = "", ja: String = "", counties: Int = 0, provinces: Int = 0, roleName: String = "", x: Double = 0, y: Double = 0) {
        self.i = i
        self.name = name
        self.zh = zh
        self.ja = ja
        self.counties = counties
        self.provinces = provinces
        self.roleName = roleName
        self.x = x
        self.y = y
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        i = try c.decodeIfPresent(Int.self, forKey: .i) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        zh = try c.decodeIfPresent(String.self, forKey: .zh) ?? name
        ja = try c.decodeIfPresent(String.self, forKey: .ja) ?? ""
        counties = try c.decodeIfPresent(Int.self, forKey: .counties) ?? 0
        provinces = try c.decodeIfPresent(Int.self, forKey: .provinces) ?? 0
        roleName = try c.decodeIfPresent(String.self, forKey: .roleName) ?? ""
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
    }
}

public struct WorldHumanSummary: Codable, Sendable, Equatable {
    public let towns: Int
    public let counties: Int
    public let provinces: Int
    public let cultures: Int
    public let realms: [WorldHumanRealmInfo]

    public init(towns: Int = 0, counties: Int = 0, provinces: Int = 0, cultures: Int = 0, realms: [WorldHumanRealmInfo] = []) {
        self.towns = towns
        self.counties = counties
        self.provinces = provinces
        self.cultures = cultures
        self.realms = realms
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        towns = try c.decodeIfPresent(Int.self, forKey: .towns) ?? 0
        counties = try c.decodeIfPresent(Int.self, forKey: .counties) ?? 0
        provinces = try c.decodeIfPresent(Int.self, forKey: .provinces) ?? 0
        cultures = try c.decodeIfPresent(Int.self, forKey: .cultures) ?? 0
        realms = try c.decodeIfPresent([WorldHumanRealmInfo].self, forKey: .realms) ?? []
    }
}

public struct WorldContinentInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: Int
    public let name: String
    public let zh: String
    public let ja: String
    public let cells: Int

    public init(id: Int, name: String = "", zh: String = "", ja: String = "", cells: Int = 0) {
        self.id = id
        self.name = name
        self.zh = zh
        self.ja = ja
        self.cells = cells
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        zh = try c.decodeIfPresent(String.self, forKey: .zh) ?? name
        ja = try c.decodeIfPresent(String.self, forKey: .ja) ?? ""
        cells = try c.decodeIfPresent(Int.self, forKey: .cells) ?? 0
    }
}

public struct WorldAreaModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: String
    public let name: String
    public let zh: String
    public let ja: String
    public let at: [Double]
    public let poly: [[Double]]
    public let cells: Int

    public init(id: String, kind: String, name: String = "", zh: String = "", ja: String = "", at: [Double] = [0, 0], poly: [[Double]] = [], cells: Int = 0) {
        self.id = id
        self.kind = kind
        self.name = name
        self.zh = zh
        self.ja = ja
        self.at = at
        self.poly = poly
        self.cells = cells
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "continent"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        zh = try c.decodeIfPresent(String.self, forKey: .zh) ?? name
        ja = try c.decodeIfPresent(String.self, forKey: .ja) ?? ""
        at = try c.decodeIfPresent([Double].self, forKey: .at) ?? [0, 0]
        poly = try c.decodeIfPresent([[Double]].self, forKey: .poly) ?? []
        cells = try c.decodeIfPresent(Int.self, forKey: .cells) ?? 0
    }
}

public struct ProbeCardModel: Codable, Sendable, Equatable {
    public let title: String
    public let rows: [[String]]
    public let cityIndex: Int?

    public init(title: String, rows: [[String]] = [], cityIndex: Int? = nil) {
        self.title = title
        self.rows = rows
        self.cityIndex = cityIndex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        rows = try c.decodeIfPresent([[String]].self, forKey: .rows) ?? []
        cityIndex = try c.decodeIfPresent(Int.self, forKey: .cityIndex)
    }
}

public struct PlaceCardModel: Codable, Sendable, Equatable {
    public let labelIndex: Int
    public let name: String
    public let zh: String
    public let ja: String
    public let kind: String
    public let x: Double
    public let y: Double
    public let population: Int
    public let cultureId: String
    public let cultureName: String
    public let realmName: String
    public let settlementParams: SettlementParamsModel?

    public init(labelIndex: Int, name: String = "", zh: String = "", ja: String = "", kind: String = "city", x: Double = 0, y: Double = 0, population: Int = 0, cultureId: String = "", cultureName: String = "", realmName: String = "", settlementParams: SettlementParamsModel? = nil) {
        self.labelIndex = labelIndex
        self.name = name
        self.zh = zh
        self.ja = ja
        self.kind = kind
        self.x = x
        self.y = y
        self.population = population
        self.cultureId = cultureId
        self.cultureName = cultureName
        self.realmName = realmName
        self.settlementParams = settlementParams
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        labelIndex = try c.decodeIfPresent(Int.self, forKey: .labelIndex) ?? -1
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        zh = try c.decodeIfPresent(String.self, forKey: .zh) ?? name
        ja = try c.decodeIfPresent(String.self, forKey: .ja) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "city"
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
        population = try c.decodeIfPresent(Int.self, forKey: .population) ?? 0
        cultureId = try c.decodeIfPresent(String.self, forKey: .cultureId) ?? ""
        cultureName = try c.decodeIfPresent(String.self, forKey: .cultureName) ?? ""
        realmName = try c.decodeIfPresent(String.self, forKey: .realmName) ?? ""
        settlementParams = try c.decodeIfPresent(SettlementParamsModel.self, forKey: .settlementParams)
    }
}

public struct SettlementLandUseStat: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let color: String
    public let ha: Double
    public let share: Double

    public init(id: String, name: String = "", color: String = "#888888", ha: Double = 0, share: Double = 0) {
        self.id = id
        self.name = name
        self.color = color
        self.ha = ha
        self.share = share
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#888888"
        ha = try c.decodeIfPresent(Double.self, forKey: .ha) ?? 0
        share = try c.decodeIfPresent(Double.self, forKey: .share) ?? 0
    }
}

public struct SettlementPeopleTrade: Codable, Sendable, Equatable {
    public let name: String
    public let households: Int
    public let people: Int

    public init(name: String = "", households: Int = 0, people: Int = 0) {
        self.name = name
        self.households = households
        self.people = people
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        households = try c.decodeIfPresent(Int.self, forKey: .households) ?? 0
        people = try c.decodeIfPresent(Int.self, forKey: .people) ?? 0
    }
}

public struct SettlementPeopleStat: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let households: Int
    public let people: Int
    public let trades: [SettlementPeopleTrade]

    public init(
        id: String = "",
        name: String = "",
        households: Int = 0,
        people: Int = 0,
        trades: [SettlementPeopleTrade] = []
    ) {
        self.id = id.isEmpty ? name : id
        self.name = name
        self.households = households
        self.people = people
        self.trades = trades
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? name
        households = try c.decodeIfPresent(Int.self, forKey: .households) ?? 0
        people = try c.decodeIfPresent(Int.self, forKey: .people) ?? 0
        trades = try c.decodeIfPresent([SettlementPeopleTrade].self, forKey: .trades) ?? []
    }
}

public struct SettlementRegionModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let zh: String
    public let ja: String
    public let at: [Double]
    public let poly: [[Double]]
    public let size: Double

    public init(
        id: String,
        name: String = "",
        zh: String = "",
        ja: String = "",
        at: [Double] = [0, 0],
        poly: [[Double]] = [],
        size: Double = 0
    ) {
        self.id = id
        self.name = name
        self.zh = zh
        self.ja = ja
        self.at = at
        self.poly = poly
        self.size = size
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        zh = try c.decodeIfPresent(String.self, forKey: .zh) ?? name
        ja = try c.decodeIfPresent(String.self, forKey: .ja) ?? ""
        at = try c.decodeIfPresent([Double].self, forKey: .at) ?? [0, 0]
        poly = try c.decodeIfPresent([[Double]].self, forKey: .poly) ?? []
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? 0
    }
}

public struct SettlementHistoryInfo: Codable, Sendable, Equatable {
    public let minPop: Int
    public let maxPop: Int
    public let currentPop: Int

    public init(minPop: Int = 0, maxPop: Int = 0, currentPop: Int = 0) {
        self.minPop = minPop
        self.maxPop = maxPop
        self.currentPop = currentPop
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minPop = try c.decodeIfPresent(Int.self, forKey: .minPop) ?? 0
        maxPop = try c.decodeIfPresent(Int.self, forKey: .maxPop) ?? 0
        currentPop = try c.decodeIfPresent(Int.self, forKey: .currentPop) ?? 0
    }
}

public struct GrowUseStat: Codable, Sendable, Equatable, Identifiable {
    public let use: String
    public let name: String
    public let total: Int
    public let manual: Int

    public var id: String { use }

    public init(use: String, name: String = "", total: Int = 0, manual: Int = 0) {
        self.use = use
        self.name = name
        self.total = total
        self.manual = manual
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        use = try c.decodeIfPresent(String.self, forKey: .use) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? use
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? (try c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        manual = try c.decodeIfPresent(Int.self, forKey: .manual) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(use, forKey: .use)
        try c.encode(name, forKey: .name)
        try c.encode(total, forKey: .total)
        try c.encode(manual, forKey: .manual)
    }

    private enum CodingKeys: String, CodingKey {
        case use, name, total, manual, count
    }
}

public struct GrowRoadStat: Codable, Sendable, Equatable, Identifiable {
    public let kind: String
    public let name: String
    public let count: Int
    public let manual: Int
    public let lengthM: Double

    public var id: String { kind }

    public init(kind: String, name: String = "", count: Int = 0, manual: Int = 0, lengthM: Double = 0) {
        self.kind = kind
        self.name = name
        self.count = count
        self.manual = manual
        self.lengthM = lengthM
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? kind
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        manual = try c.decodeIfPresent(Int.self, forKey: .manual) ?? 0
        lengthM = try c.decodeIfPresent(Double.self, forKey: .lengthM) ?? 0
    }
}

public struct GrowSelectionModel: Codable, Sendable, Equatable {
    public let kind: String
    public let id: Int
    public let title: String
    public let rows: [[String]]

    public init(kind: String = "none", id: Int = -1, title: String = "", rows: [[String]] = []) {
        self.kind = kind
        self.id = id
        self.title = title
        self.rows = rows
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "none"
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? -1
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        rows = try c.decodeIfPresent([[String]].self, forKey: .rows) ?? []
    }
}

public struct GrowActionResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let error: String?
    public let summary: GrowSummary?

    public init(ok: Bool, error: String? = nil, summary: GrowSummary? = nil) {
        self.ok = ok
        self.error = error
        self.summary = summary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
        summary = try c.decodeIfPresent(GrowSummary.self, forKey: .summary)
    }
}

public struct ContinentBrushResult: Codable, Sendable, Equatable {
    public let selectedId: Int
    public let continents: [WorldContinentInfo]

    public init(selectedId: Int = -1, continents: [WorldContinentInfo] = []) {
        self.selectedId = selectedId
        self.continents = continents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectedId = try c.decodeIfPresent(Int.self, forKey: .selectedId) ?? -1
        continents = try c.decodeIfPresent([WorldContinentInfo].self, forKey: .continents) ?? []
    }
}

/// Compact sheet metadata accompanying a binary DisplayList stream (zero Swift DisplayItem tree).
public struct MapSheetMeta: Codable, Sendable {
    public let elapsedMs: Int
    public let width: Double
    public let height: Double
    public let M: Double
    public let MW: Double
    public let MH: Double
    public let paper: [Int]
    public let clipCount: Int
    public let opsBytes: Int
    public let stringCount: Int
    public let labelK: Double?
    public let chromeRimPt: Double?

    public var paperRGB: SIMD3<Float> {
        guard paper.count >= 3 else { return SIMD3<Float>(0.93, 0.91, 0.85) }
        return SIMD3<Float>(Float(paper[0]) / 255.0, Float(paper[1]) / 255.0, Float(paper[2]) / 255.0)
    }
}

public struct RasterizedMapPacket: Sendable {
    public let meta: MapSheetMeta
    public let raster: VectorDisplayListRasterizer.RasterResult
}

public struct ViewportOverlayMeta: Codable, Sendable {
    public let elapsedMs: Int
    public let widthPx: Int
    public let heightPx: Int
    public let rimPt: Double?
    public let opsBytes: Int
    public let stringCount: Int
}

public struct ViewportOverlayPacket: Sendable {
    public let meta: ViewportOverlayMeta
    public let raster: VectorDisplayListRasterizer.RasterResult
}

public struct ViewportDualOverlayMeta: Codable, Sendable {
    public let elapsedMs: Int
    public let rimPt: Double
    public let labelsWidthPx: Int
    public let labelsHeightPx: Int
    public let labelsRectPt: [Double]
    public let chromeWidthPx: Int
    public let chromeHeightPx: Int
    public let chromeRectPt: [Double]
}

public struct ViewportDualOverlayPacket: Sendable {
    public let meta: ViewportDualOverlayMeta
    public let labelsRaster: VectorDisplayListRasterizer.RasterResult
    public let chromeRaster: VectorDisplayListRasterizer.RasterResult
}

/// Persisted `.storykit` / `.carto` project payload for native save/open & library entries.
public struct StoryKitProjectDocument: Codable, Sendable {
    public var version: Int = 2
    public var module: String = "world"
    public var worldParams: WorldParamsModel
    public var atlasStyle: String
    public var atlasOpts: AtlasOptsModel
    public var settlementParams: SettlementParamsModel
    public var settleTheme: String
    public var settleOpts: SettlementOptsModel
    public var growParams: GrowParamsModel?
    public var growTheme: String?
    public var worldEditsJSON: String?
    public var growStateJSON: String?
    public var disabledPlugins: [String]?

    public init(
        version: Int = 2,
        module: String = "world",
        worldParams: WorldParamsModel,
        atlasStyle: String,
        atlasOpts: AtlasOptsModel,
        settlementParams: SettlementParamsModel,
        settleTheme: String,
        settleOpts: SettlementOptsModel,
        growParams: GrowParamsModel? = nil,
        growTheme: String? = nil,
        worldEditsJSON: String? = nil,
        growStateJSON: String? = nil,
        disabledPlugins: [String]? = nil
    ) {
        self.version = version
        self.module = module
        self.worldParams = worldParams
        self.atlasStyle = atlasStyle
        self.atlasOpts = atlasOpts
        self.settlementParams = settlementParams
        self.settleTheme = settleTheme
        self.settleOpts = settleOpts
        self.growParams = growParams
        self.growTheme = growTheme
        self.worldEditsJSON = worldEditsJSON
        self.growStateJSON = growStateJSON
        self.disabledPlugins = disabledPlugins
    }

    private enum CodingKeys: String, CodingKey {
        case version, module, worldParams, atlasStyle, atlasOpts, settlementParams
        case settleTheme, settleOpts, growParams, growTheme
        case worldEditsJSON, growStateJSON, disabledPlugins
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 2
        module = try c.decodeIfPresent(String.self, forKey: .module) ?? "world"
        worldParams = try c.decodeIfPresent(WorldParamsModel.self, forKey: .worldParams) ?? WorldParamsModel()
        atlasStyle = try c.decodeIfPresent(String.self, forKey: .atlasStyle) ?? "classic"
        atlasOpts = try c.decodeIfPresent(AtlasOptsModel.self, forKey: .atlasOpts) ?? AtlasOptsModel()
        settlementParams = try c.decodeIfPresent(SettlementParamsModel.self, forKey: .settlementParams) ?? SettlementParamsModel()
        settleTheme = try c.decodeIfPresent(String.self, forKey: .settleTheme) ?? "classic"
        settleOpts = try c.decodeIfPresent(SettlementOptsModel.self, forKey: .settleOpts) ?? SettlementOptsModel()
        growParams = try c.decodeIfPresent(GrowParamsModel.self, forKey: .growParams)
        growTheme = try c.decodeIfPresent(String.self, forKey: .growTheme)
        worldEditsJSON = try c.decodeIfPresent(String.self, forKey: .worldEditsJSON)
        growStateJSON = try c.decodeIfPresent(String.self, forKey: .growStateJSON)
        disabledPlugins = try c.decodeIfPresent([String].self, forKey: .disabledPlugins)
    }
}

public struct LibraryEntry: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let seed: String
    public let module: String
    public let style: String
    public let savedAt: Date
    public let document: StoryKitProjectDocument

    public static func == (lhs: LibraryEntry, rhs: LibraryEntry) -> Bool {
        lhs.id == rhs.id && lhs.savedAt == rhs.savedAt
    }
}

public enum MemoryMetrics {
    /// Physical memory footprint in MB (matches macOS Activity Monitor "Memory" column).
    public static func physicalFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}

// MARK: - P2 3D Models (Holo & Town3D)

public struct HoloOptionsModel: Codable, Sendable, Equatable {
    public var palette: HoloPaletteID = .tactical
    public var exaggeration: Double = 1.0
    public var showLabels: Bool = true
    public var showHUD: Bool = true

    public init() {}
}

public struct AerialOptionsModel: Codable, Sendable, Equatable {
    public var look: AerialLookID = .natural
    public var exaggeration: Double = 1.4
    public var timeOfDay: Double = 14.0
    public var sunAzimuth: Double = 225.0
    public var sunElevation: Double = 36.0
    public var clouds: Bool = true
    public var haze: Bool = true
    public var miniatures: Bool = true
    public var stage: Bool = true
    public var showLabels: Bool = true
    public var dayCycle: Bool = false

    public init() {}
}

public struct Town3DOptionsModel: Codable, Sendable, Equatable {
    public var style: Town3DStyleMode = .realistic
    public var timeOfDay: Double = 14.5
    public var sunAzimuth: Double = 225.0
    public var sunElevation: Double = 42.0
    public var haze: Bool = true
    public var stage: Bool = true
    public var showLabels: Bool = true
    public var wear: Double = 0.5

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case style, timeOfDay, sunAzimuth, sunElevation, haze, stage, showLabels, wear
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = try c.decodeIfPresent(Town3DStyleMode.self, forKey: .style) ?? .realistic
        timeOfDay = try c.decodeIfPresent(Double.self, forKey: .timeOfDay) ?? 14.5
        sunAzimuth = try c.decodeIfPresent(Double.self, forKey: .sunAzimuth) ?? 225.0
        sunElevation = try c.decodeIfPresent(Double.self, forKey: .sunElevation) ?? 42.0
        haze = try c.decodeIfPresent(Bool.self, forKey: .haze) ?? true
        stage = try c.decodeIfPresent(Bool.self, forKey: .stage) ?? true
        showLabels = try c.decodeIfPresent(Bool.self, forKey: .showLabels) ?? true
        wear = try c.decodeIfPresent(Double.self, forKey: .wear) ?? 0.5
    }
}

public struct HoloMassModel: Codable, Sendable, Equatable {
    public let id: Int
    public let cells: Int
    public let x: Double
    public let y: Double
    public let peak: Double
    public let peakX: Double
    public let peakY: Double
}

public struct HoloLabelModel: Codable, Sendable, Equatable {
    public let name: String
    public let kind: String
    public let gx: Double
    public let gy: Double
    public let elevKm: Double
    public let importance: Int
}

public struct HoloBuildMeta: Codable, Sendable, Equatable {
    public let W: Int
    public let H: Int
    public let peak: Double
    public let massCount: Int
    public let masses: [HoloMassModel]
    public let labels: [HoloLabelModel]
    public let elapsedMs: Int
}

public struct HoloFieldBuffers: Sendable {
    public let meta: HoloBuildMeta
    public let ground: Data     // Float32[W*H]
    public let landBlur: Data   // Float32[W*H]
    public let near: Data       // Int32[W*H]

    public init(meta: HoloBuildMeta, ground: Data, landBlur: Data, near: Data) {
        self.meta = meta
        self.ground = ground
        self.landBlur = landBlur
        self.near = near
    }
}

public struct Town3DLabelModel: Codable, Sendable, Equatable {
    public let name: String
    public let kind: String
    public let x: Double
    public let z: Double
}

public struct Town3DBuildMeta: Codable, Sendable, Equatable {
    public let width: Double
    public let height: Double
    public let culture: String
    public let storey: Double?
    public let coreColor: [Double]?
    public let coreCourse: [Double]?
    public let population: Int
    public let maxPopulation: Int
    public let buildingVerts: Int
    public let terrainVerts: Int
    public let terrainIndices: Int
    public let waterIndices: Int
    public let rimVerts: Int
    public let treeCount: Int
    public let tris: Int
    public let buildMs: Int
    public let labels: [Town3DLabelModel]
}

public struct Town3DMeshBuffers: Sendable {
    public let meta: Town3DBuildMeta
    public let bPos: Data       // Float32[buildingVerts * 3]
    public let bNrm: Data       // Int8[buildingVerts * 4]
    public let bCol: Data       // UInt8[buildingVerts * 4]
    public let bUv: Data        // Float32[buildingVerts * 3]
    public let bLife: Data      // Float32[buildingVerts * 3]
    public let tPos: Data       // Float32[terrainVerts * 3]
    public let tNrm: Data       // Int8[terrainVerts * 3]
    public let tNrm2: Data      // Int8[terrainVerts * 3]
    public let tCarve: Data     // Float32[terrainVerts * 4]
    public let tIdx: Data       // UInt32[terrainIndices]
    public let tWet: Data       // UInt32[waterIndices]
    public let tRim: Data       // Float32[rimVerts * 3]
    public let treeInst: Data   // Float32[treeCount * 6]
    public let treeAttr: Data   // UInt8[treeCount * 12]

    public init(
        meta: Town3DBuildMeta,
        bPos: Data, bNrm: Data, bCol: Data, bUv: Data, bLife: Data,
        tPos: Data, tNrm: Data, tNrm2: Data, tCarve: Data, tIdx: Data, tWet: Data, tRim: Data,
        treeInst: Data, treeAttr: Data
    ) {
        self.meta = meta
        self.bPos = bPos
        self.bNrm = bNrm
        self.bCol = bCol
        self.bUv = bUv
        self.bLife = bLife
        self.tPos = tPos
        self.tNrm = tNrm
        self.tNrm2 = tNrm2
        self.tCarve = tCarve
        self.tIdx = tIdx
        self.tWet = tWet
        self.tRim = tRim
        self.treeInst = treeInst
        self.treeAttr = treeAttr
    }
}

public struct AerialCityKitModel: Codable, Sendable {
    public let name: String
    public let x: Double
    public let y: Double
    public let kind: String
    public let weight: Double
    public let roof: String         // "gable" | "hip" | "flat"
    public let plan: String         // "grid" | "organic"
    public let landmark: String     // "spire" | "dome" | "pagoda" | "keep"
    public let walls: [String]
    public let roofs: [String]
    public let landmarkRoof: String
    public let rampart: String
    public let size: [Double]       // [hw, hd, hh]
}

public struct AerialBundleMeta: Codable, Sendable {
    public let W: Int
    public let H: Int
    public let colorW: Int
    public let colorH: Int
    public let kmPerCell: Double
    public let seed: String
    public let elapsedMs: Int
    public let cities: [AerialCityKitModel]
}

public struct AerialBundleData: Sendable {
    public let meta: AerialBundleMeta
    public let relief: Data        // Float32 [W * H]
    public let colorRGBA: Data     // UInt8 [colorW * colorH * 4]
    public let maskRGBA: Data      // UInt8 [W * H * 4] (forest, sand, arid, horizonAO)
    public let mask2RGBA: Data     // UInt8 [W * H * 4] (riparian, 0, wetland, saltflat)
    public let roadRiverRGBA: Data // UInt8 [colorW * colorH * 4] (road, major, river, carve)
}
