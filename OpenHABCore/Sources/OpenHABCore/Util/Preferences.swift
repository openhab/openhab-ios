// Copyright (c) 2010-2026 Contributors to the openHAB project
//
// See the NOTICE file(s) distributed with this work for additional
// information.
//
// This program and the accompanying materials are made available under the
// terms of the Eclipse Public License 2.0 which is available at
// http://www.eclipse.org/legal/epl-2.0
//
// SPDX-License-Identifier: EPL-2.0

@preconcurrency import Combine
import os.log

@propertyWrapper
public struct UserDefault<T: Sendable> {
    private let key: String
    private let defaultValue: T
    private let isHomeProperty: Bool
    private let subject: CurrentValueSubject<T, Never>
    private let defaults: UserDefaults

    public var wrappedValue: T {
        get {
            let preferenceValue = defaults.object(forKey: key)
            if let converted = preferenceValue as? T {
                return converted
            }
            if let preferenceValue {
                Logger.preferences.error("Preference value \(key) was \(String(describing: preferenceValue)) but did not conform to \(T.self). Replace with default value.")
            } else {
                Logger.preferences.info("Preference value \(key) was set for the first time. Using default value.")
            }
            defaults.set(defaultValue, forKey: key)
            return defaultValue
        }
        set {
            let prefKey = key
            Logger.preferences.debug("Preference \(prefKey) will be changed to value \(String(describing: newValue), privacy: .private)")
            defaults.set(newValue, forKey: key)
            subject.send(newValue)
        }
    }

    public var projectedValue: AnyPublisher<T, Never> {
        subject.eraseToAnyPublisher()
    }

    public init(_ key: String, defaultValue: T, isHomeProperty: Bool = false) {
        self.key = key
        self.defaultValue = defaultValue
        self.isHomeProperty = isHomeProperty
        let d = UserDefaults(suiteName: "group.org.openhab.app")!
        defaults = d
        let currentValue = (d.object(forKey: key) as? T) ?? defaultValue
        subject = CurrentValueSubject(currentValue)
    }
}

@propertyWrapper
public struct UserDefaultObject<T: Codable & Sendable> {
    private let key: String
    private let defaultValue: T
    private let isHomeProperty: Bool
    private let subject: CurrentValueSubject<T, Never>
    private let defaults: UserDefaults

    public var wrappedValue: T {
        get {
            let preferenceValue = defaults.object(forKey: key)
            if let data = preferenceValue as? Data,
               let decoded = try? JSONDecoder().decode(T.self, from: data) {
                return decoded
            }
            if let preferenceValue {
                Logger.preferences.error("Preference value \(key) was \(String(describing: preferenceValue)) but did not conform to \(T.self). Replace with default value.")
            } else {
                Logger.preferences.info("Preference value \(key) was set for the first time. Using default value.")
            }
            defaults.set(try? JSONEncoder().encode(defaultValue), forKey: key)
            return defaultValue
        }
        set {
            let prefKey = key
            guard let encoded = try? JSONEncoder().encode(newValue) else {
                Logger.preferences.debug("Preference \(prefKey) conversion of new value \(String(describing: newValue), privacy: .private) failed, do not store.")
                return
            }
            Logger.preferences.debug("Preference \(prefKey) will be changed to value \(String(describing: newValue), privacy: .private)")
            defaults.set(encoded, forKey: key)
            subject.send(newValue)
        }
    }

    public var projectedValue: AnyPublisher<T, Never> {
        subject.eraseToAnyPublisher()
    }

    init(_ key: String, defaultValue: T, isHomeProperty: Bool = false) {
        self.key = key
        self.defaultValue = defaultValue
        self.isHomeProperty = isHomeProperty
        let d = UserDefaults(suiteName: "group.org.openhab.app")!
        defaults = d
        let currentValue: T = if let data = d.object(forKey: key) as? Data,
                                 let decoded = try? JSONDecoder().decode(T.self, from: data) {
            decoded
        } else {
            defaultValue
        }
        subject = CurrentValueSubject(currentValue)
    }
}

/// How a home's avatar is represented. The single source of truth for both icon
/// and photo modes — replaces the three separate optional fields (`avatarIconName`,
/// `avatarColor`, `avatarImagePath`) with an explicit discriminated union.
///
/// Crop parameters use plain `Double` scalars so this type lives in `OpenHABCore`
/// without a CoreGraphics dependency. The app target converts to `CGPoint`/`CGFloat`
/// in `AvatarImageHelper`.
///
/// `nil` in `HomePreferences.avatarMode` means "use default icon".
public enum AvatarMode: Equatable, Sendable {
    /// SF Symbol icon with a background color (hex string).
    case icon(name: String, color: String)
    /// Custom photo. Crop is stored as a square in image-point space:
    /// `(originX, originY)` is the top-left corner of the crop, `size` is
    /// the side length — all in the original image's logical-pixel coordinate
    /// system. `background` is a hex color string for the region outside the photo.
    case image(originX: Double, originY: Double, size: Double, background: String)
}

public struct HomePreferences: Codable, Equatable, Sendable {
    public let id: UUID
    public var defaultView = "web"
    public var demomode = true
    public var realTimeSliders = false
    public var iconType = 0
    public var defaultSitemap = "demo"
    public var sortSitemapsBy = 0
    /// Backing store for `sitemapNameLabelDisplayMode`. Optional on purpose: synthesized
    /// `Codable` throws `keyNotFound` for a missing *non-optional* key (even one
    /// with a default), which would discard the whole home. Optional decodes a
    /// missing key as `nil`. Never read this directly — use `sitemapNameLabelDisplayMode`.
    private var sitemapNameLabelDisplayModeStorage: SitemapNameLabelDisplayMode?

    /// Which sitemap field(s) to show in menus and pickers. Resolves to the
    /// default (`.label`) when unset — both for fresh installs and for homes saved
    /// before this setting existed — so callers never have to handle `nil`.
    public var sitemapNameLabelDisplayMode: SitemapNameLabelDisplayMode {
        get { SitemapNameLabelDisplayMode.resolved(sitemapNameLabelDisplayModeStorage) }
        set { sitemapNameLabelDisplayModeStorage = newValue }
    }

    public var defaultMainUIPath = ""
    public var alwaysAllowWebRTC = false
    public var sitemapForWatch = "watch"
    public var localConnectionConfig: ConnectionConfiguration = .localDefault
    public var remoteConnectionConfig: ConnectionConfiguration = .remoteDefault
    public var sitemapForWatchLabel = "watch"
    public var homeName = "Home#1"
    public var sseCommandItem = ""
    public var sitemapForCarPlay = ""

    /// How the home's avatar is displayed. `nil` means "use default icon".
    /// Old data is migrated from the legacy `avatarIconName`/`avatarColor` fields in `init(from:)`.
    public var avatarMode: AvatarMode?

    /// Visible sections in order, stored as raw strings so that renamed or removed
    /// sections are silently dropped on decode rather than failing. nil → all sections
    /// in canonical order. Visibility is encoded by presence: absent = hidden.
    private var sectionOrderStorage: [String]?

    /// The visible toolbar menu sections for this home, in display order.
    /// Sections absent from the array are hidden. Defaults to all sections in canonical order.
    public var sectionOrder: [MenuSection] {
        get {
            guard let storage = sectionOrderStorage else { return MenuSection.allCases }
            return storage.compactMap { MenuSection(rawValue: $0) }
        }
        set { sectionOrderStorage = newValue.map(\.rawValue) }
    }

    /// Collapsed (not expanded) sections stored as raw strings. nil or empty → all expanded.
    /// Storing collapsed (not expanded) means new sections default to expanded automatically,
    /// and removed sections in the set are silently dropped via compactMap on decode.
    private var collapsedSectionsStorage: Set<String>?

    /// The sections currently collapsed in the toolbar menu. Defaults to none (all expanded).
    public var collapsedSections: Set<MenuSection> {
        get {
            guard let storage = collapsedSectionsStorage else { return [] }
            return Set(storage.compactMap { MenuSection(rawValue: $0) })
        }
        set { collapsedSectionsStorage = Set(newValue.map(\.rawValue)) }
    }

    /// When true, the remote URL is excluded from data-connection attempts.
    /// Independent of `supportsNotifications` (the openHAB Cloud push toggle).
    /// Non-optional with `decodeIfPresent` default so existing homes keep remote enabled.
    public var disableRemoteConnection = false

    /// The connection configurations the network tracker uses for this home: the shared
    /// demo connection in demo mode, otherwise the local and remote connections. Two demo
    /// homes therefore resolve to the same set, which is why the tracker does not
    /// re-publish when switching between them.
    public var trackedConnections: [ConnectionConfiguration] {
        if demomode {
            return [.demo]
        }
        return disableRemoteConnection ? [localConnectionConfig] : [localConnectionConfig, remoteConnectionConfig]
    }

    /// The connections to the home's servers, with the home's credentials. Sitemap and item
    /// names are a home's own, and during a home switch the active connection may still be the
    /// previous home's. A URL alone can't tell: two homes can share one, e.g. the openHAB Cloud
    /// with different accounts. A connection is the home's only when it equals one of these,
    /// which the network tracker's connections do, as it tracks `trackedConnections`.
    public var serverConnections: Set<ConnectionConfiguration> {
        Set(trackedConnections)
    }

    fileprivate init(id: UUID) {
        self.id = id
    }

    /// Custom decoder so that stored data from older app versions that are missing
    /// fields added later (e.g. alwaysAllowWebRTC, defaultMainUIPath, siteMapForWatchLabel)
    /// still decodes successfully. Without this, synthesized Codable requires every field
    /// to be present and silently falls back to the struct default via `try?` in
    /// UserDefaultObject — resetting homeName to "Home#1" for those users.
    public nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        defaultView = try container.decodeIfPresent(String.self, forKey: .defaultView) ?? "web"
        demomode = try container.decodeIfPresent(Bool.self, forKey: .demomode) ?? true
        realTimeSliders = try container.decodeIfPresent(Bool.self, forKey: .realTimeSliders) ?? false
        iconType = try container.decodeIfPresent(Int.self, forKey: .iconType) ?? 0
        defaultSitemap = try container.decodeIfPresent(String.self, forKey: .defaultSitemap) ?? "demo"
        sortSitemapsBy = try container.decodeIfPresent(Int.self, forKey: .sortSitemapsBy) ?? 0
        defaultMainUIPath = try container.decodeIfPresent(String.self, forKey: .defaultMainUIPath) ?? ""
        alwaysAllowWebRTC = try container.decodeIfPresent(Bool.self, forKey: .alwaysAllowWebRTC) ?? false
        sitemapForWatch = try container.decodeIfPresent(String.self, forKey: .sitemapForWatch) ?? "watch"
        // Role-aware decode: supportsNotifications defaults to false for local, true for remote,
        // so legacy stored configs written before that field existed keep the correct behavior.
        localConnectionConfig = try ConnectionConfiguration.decode(from: container, forKey: .localConnectionConfig, defaultNotifications: false) ?? .localDefault
        remoteConnectionConfig = try ConnectionConfiguration.decode(from: container, forKey: .remoteConnectionConfig, defaultNotifications: true) ?? .remoteDefault
        sitemapForWatchLabel = try container.decodeIfPresent(String.self, forKey: .sitemapForWatchLabel) ?? "watch"
        homeName = try container.decodeIfPresent(String.self, forKey: .homeName) ?? "Home#1"
        sseCommandItem = try container.decodeIfPresent(String.self, forKey: .sseCommandItem) ?? ""
        // Fields added on this branch. Optional — missing key decodes as nil.
        sitemapNameLabelDisplayModeStorage = try container.decodeIfPresent(SitemapNameLabelDisplayMode.self, forKey: .sitemapNameLabelDisplayModeStorage)
        sitemapForCarPlay = try container.decodeIfPresent(String.self, forKey: .sitemapForCarPlay) ?? ""
        sectionOrderStorage = try container.decodeIfPresent([String].self, forKey: .sectionOrderStorage)
        collapsedSectionsStorage = try container.decodeIfPresent(Set<String>.self, forKey: .collapsedSectionsStorage)
        disableRemoteConnection = try container.decodeIfPresent(Bool.self, forKey: .disableRemoteConnection) ?? false
        // Try new field first; fall back to migrating legacy fields.
        if let mode = try container.decodeIfPresent(AvatarMode.self, forKey: .avatarMode) {
            avatarMode = mode
        } else {
            // Migration: avatarIconName + avatarColor → .icon; avatarImagePath had no
            // recoverable crop settings so photo mode can't be migrated.
            enum LegacyKeys: String, CodingKey { case avatarIconName, avatarColor }
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            if let iconName = try legacy.decodeIfPresent(String.self, forKey: .avatarIconName) {
                let color = try legacy.decodeIfPresent(String.self, forKey: .avatarColor)
                avatarMode = .icon(name: iconName, color: color ?? "#3478F6")
            } else {
                avatarMode = nil
            }
        }
    }

    /// Sets or clears `section` in the collapsed set.
    public mutating func setSection(_ section: MenuSection, expanded: Bool) {
        var collapsed = collapsedSections
        if expanded {
            collapsed.remove(section)
        } else {
            collapsed.insert(section)
        }
        collapsedSections = collapsed
    }
}

public struct ApplicationPreferences: Codable, Equatable, Sendable {
    enum CodingKeys: String, CodingKey {
        case showSearchField
        case sitemapDiagnosticsLogging
    }

    public var showSearchField = true
    public var sitemapDiagnosticsLogging = false

    public nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showSearchField = try container.decodeIfPresent(Bool.self, forKey: .showSearchField) ?? true
        sitemapDiagnosticsLogging = try container.decodeIfPresent(Bool.self, forKey: .sitemapDiagnosticsLogging) ?? false
    }

    public init(showSearchField: Bool = true,
                sitemapDiagnosticsLogging: Bool = false) {
        self.showSearchField = showSearchField
        self.sitemapDiagnosticsLogging = sitemapDiagnosticsLogging
    }
}

// MARK: !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

// MARK: !!

// MARK: When making changes to Preferences, always consider a migration for existing users. Otherwise, they risk to loose their existing preferences.

// MARK: !!

// MARK: !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

/// Snapshot of all screensaver-related Preferences fields. Sendable, so it can cross actor boundaries.
public struct ScreenSaverPreferences: Sendable {
    public var isEnabled: Bool
    public var showsTime: Bool
    public var showsDate: Bool
    public var idleInterval: Double
    public var movementInterval: Double
    public var fontName: String
    public var timeFontSizeRatio: Double
    public var dateFontRelativeSize: Double
    public var enablesAutoDimming: Bool
    public var dimLevel: Double
    public var wakeBrightnessLevel: Double
    public var showsSeconds: Bool
    public var uses24HourTime: Bool
    public var fadeDuration: Double
    public var restoresBrightness: Bool

    public init(isEnabled: Bool, showsTime: Bool, showsDate: Bool, idleInterval: Double,
                movementInterval: Double, fontName: String, timeFontSizeRatio: Double,
                dateFontRelativeSize: Double, enablesAutoDimming: Bool, dimLevel: Double,
                wakeBrightnessLevel: Double, showsSeconds: Bool, uses24HourTime: Bool,
                fadeDuration: Double, restoresBrightness: Bool) {
        self.isEnabled = isEnabled
        self.showsTime = showsTime
        self.showsDate = showsDate
        self.idleInterval = idleInterval
        self.movementInterval = movementInterval
        self.fontName = fontName
        self.timeFontSizeRatio = timeFontSizeRatio
        self.dateFontRelativeSize = dateFontRelativeSize
        self.enablesAutoDimming = enablesAutoDimming
        self.dimLevel = dimLevel
        self.wakeBrightnessLevel = wakeBrightnessLevel
        self.showsSeconds = showsSeconds
        self.uses24HourTime = uses24HourTime
        self.fadeDuration = fadeDuration
        self.restoresBrightness = restoresBrightness
    }
}

private final class CancellableBox: @unchecked Sendable {
    var cancellable: AnyCancellable?
}

public actor Preferences {
    public static let shared = Preferences()

    private static let defaultHomeId = UUID()

    /// Used by migration methods to read old keys directly from the suite.
    private let sharedDefaults = UserDefaults(suiteName: "group.org.openhab.app")!

    @UserDefaultObject("currentHomePreferences", defaultValue: HomePreferences(id: defaultHomeId))
    private var _currentHomePreferences: HomePreferences

    @UserDefault("sendCrashReports", defaultValue: false)
    public var sendCrashReports: Bool

    @UserDefault("idleOff", defaultValue: false)
    public var idleOff: Bool

    @UserDefaultObject(
        "applicationPreferences",
        defaultValue:
        ApplicationPreferences()
    )
    public private(set) var applicationPreferences: ApplicationPreferences

    @UserDefault("screensaverEnabled", defaultValue: false)
    public var screensaverEnabled: Bool

    @UserDefault("screensaverShowsTime", defaultValue: true)
    public var screensaverShowsTime: Bool

    @UserDefault("screensaverShowsDate", defaultValue: true)
    public var screensaverShowsDate: Bool

    @UserDefault("screensaverIdleInterval", defaultValue: 120.0)
    public var screensaverIdleInterval: Double

    @UserDefault("screensaverMovementInterval", defaultValue: 8.0)
    public var screensaverMovementInterval: Double

    @UserDefault("screensaverFontName", defaultValue: "")
    public var screensaverFontName: String

    @UserDefault("screensaverTimeFontRatio", defaultValue: 0.2)
    public var screensaverTimeFontRatio: Double

    @UserDefault("screensaverDateFontRatio", defaultValue: 0.4)
    public var screensaverDateFontRatio: Double

    @UserDefault("screensaverEnableDimming", defaultValue: true)
    public var screensaverEnableDimming: Bool

    @UserDefault("screensaverDimLevel", defaultValue: 0.3)
    public var screensaverDimLevel: Double

    @UserDefault("screensaverShowsSeconds", defaultValue: false)
    public var screensaverShowsSeconds: Bool

    @UserDefault("screensaverUse24Hour", defaultValue: false)
    public var screensaverUse24Hour: Bool

    @UserDefault("screensaverFadeDuration", defaultValue: 2.0)
    public var screensaverFadeDuration: Double

    @UserDefault("screensaverRestoreBrightness", defaultValue: true)
    public var screensaverRestoreBrightness: Bool

    @UserDefault("screensaverWakeBrightness", defaultValue: 1.0)
    public var screensaverWakeBrightness: Double

    @UserDefault("hideStatusBar", defaultValue: false)
    public var hideStatusBar: Bool

    @UserDefault("hideNavigationBar", defaultValue: false)
    public var hideNavigationBar: Bool

    @UserDefault("currentWebViewPath", defaultValue: "")
    public var currentWebViewPath: String

    /// The last pages the user visited, per home. Kept out of `HomePreferences` because we save
    /// this every time they open a page, and saving a home also writes to the Keychain.
    @UserDefaultObject("webRouteStates", defaultValue: [UUID: WebRouteSnapshot]())
    private var webRouteStates: [UUID: WebRouteSnapshot]

    /// settings for different homes
    @UserDefaultObject("homeOrder", defaultValue: [UUID]())
    public private(set) var homeOrder: [UUID]

    @UserDefaultObject("storedHomes", defaultValue: [:])
    public private(set) var storedHomes: [UUID: HomePreferences]

    /// the currently applied settings set from storedHomes
    @UserDefaultObject("activeHomeId", defaultValue: defaultHomeId)
    private var activeHomeId: UUID

    @UserDefault("didMigrateToSharedDefaults", defaultValue: false)
    private var didMigrateToSharedDefaults: Bool

    @UserDefault("didMigrateToMultipleHomes", defaultValue: false)
    private var didMigrateToMultipleHomes: Bool

    @UserDefault("didMigrateCredentialsToKeychain", defaultValue: false)
    private var didMigrateCredentialsToKeychain: Bool

    private var internalPreferenceChangeOngoing = false
    private var migrationChecked = false

    private func internalPreferenceChange(_ change: () -> Void) {
        internalPreferenceChangeOngoing = true
        change()
        internalPreferenceChangeOngoing = false
    }

    /// migrationChecked is set to true BEFORE calling any migration method to prevent
    /// re-entrant calls (modifyActiveHome → currentHomePreferences → ensureMigrated).
    private func ensureMigrated() {
        guard !migrationChecked else { return }
        migrationChecked = true
        initializeStoredHomes()
        migrateToSharedDefaultsIfRequired()
        migrateToMultipleHomesIfRequired()
        migrateCredentialsToKeychainIfRequired()
    }
}

extension AvatarMode: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, name, color, originX, originY, size, background
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let typeName = try c.decode(String.self, forKey: .type)
        switch typeName {
        case "icon":
            self = try .icon(
                name: c.decode(String.self, forKey: .name),
                color: c.decode(String.self, forKey: .color)
            )
        case "image":
            self = try .image(
                originX: c.decode(Double.self, forKey: .originX),
                originY: c.decode(Double.self, forKey: .originY),
                size: c.decode(Double.self, forKey: .size),
                background: c.decode(String.self, forKey: .background)
            )
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown AvatarMode: \(typeName)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .icon(name, color):
            try c.encode("icon", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(color, forKey: .color)
        case let .image(x, y, s, bg):
            try c.encode("image", forKey: .type)
            try c.encode(x, forKey: .originX)
            try c.encode(y, forKey: .originY)
            try c.encode(s, forKey: .size)
            try c.encode(bg, forKey: .background)
        }
    }
}

// MARK: App extension access

public extension Preferences {
    static func prepareForAppExtensionAccess() async {
        _ = await Preferences.shared.listStoredHomes()
    }
}

// MARK: Credential-injecting accessors

public extension Preferences {
    /// The active home preferences with credentials injected from Keychain.
    var currentHomePreferences: HomePreferences {
        ensureMigrated()
        var prefs = _currentHomePreferences
        if let creds = CredentialsStore.retrieve(homeId: prefs.id, type: .local) {
            prefs.localConnectionConfig.username = creds.username
            prefs.localConnectionConfig.password = creds.password
        }
        if let creds = CredentialsStore.retrieve(homeId: prefs.id, type: .remote) {
            prefs.remoteConnectionConfig.username = creds.username
            prefs.remoteConnectionConfig.password = creds.password
        }
        return prefs
    }

    /// Publisher of active home preferences changes. Each emitted value has credentials injected from Keychain.
    var currentHomePreferencesPublisher: AnyPublisher<HomePreferences, Never> {
        $_currentHomePreferences
            .map { prefs in
                var p1 = prefs
                if let creds = CredentialsStore.retrieve(homeId: p1.id, type: .local) {
                    p1.localConnectionConfig.username = creds.username
                    p1.localConnectionConfig.password = creds.password
                }
                if let creds = CredentialsStore.retrieve(homeId: p1.id, type: .remote) {
                    p1.remoteConnectionConfig.username = creds.username
                    p1.remoteConnectionConfig.password = creds.password
                }
                return p1
            }
            .eraseToAnyPublisher()
    }

    /// AsyncStream that emits current home preferences (with credentials) immediately then on every change.
    /// Use in SwiftUI `.task {}` to keep a `@State` property in sync without manual cancellation.
    var currentHomePreferencesStream: AsyncStream<HomePreferences> {
        ensureMigrated()
        return makeStream(currentHomePreferencesPublisher)
    }

    /// AsyncStream that emits `applicationPreferences` immediately then on every change.
    var applicationPreferencesStream: AsyncStream<ApplicationPreferences> {
        makeStream($applicationPreferences)
    }

    /// AsyncStream that emits `sendCrashReports` immediately then on every change.
    var sendCrashReportsStream: AsyncStream<Bool> {
        makeStream($sendCrashReports)
    }

    private func makeStream<T: Sendable>(_ publisher: AnyPublisher<T, Never>) -> AsyncStream<T> {
        AsyncStream { continuation in
            let box = CancellableBox()
            box.cancellable = publisher.sink { value in continuation.yield(value) }
            continuation.onTermination = { _ in box.cancellable?.cancel() }
        }
    }

    /// Returns a stored home's preferences with credentials injected from Keychain, or nil if not found.
    /// Mirrors what `currentHomePreferences` does for the active home, but works for any stored home UUID.
    func storedHomeWithCredentials(forId homeId: UUID) -> HomePreferences? {
        guard var home = storedHomes[homeId] else { return nil }
        if let creds = CredentialsStore.retrieve(homeId: homeId, type: .local) {
            home.localConnectionConfig.username = creds.username
            home.localConnectionConfig.password = creds.password
        }
        if let creds = CredentialsStore.retrieve(homeId: homeId, type: .remote) {
            home.remoteConnectionConfig.username = creds.username
            home.remoteConnectionConfig.password = creds.password
        }
        return home
    }
}

// MARK: Multiple homes

public extension Preferences {
    func listStoredHomes() -> [UUID] {
        ensureMigrated()
        let existing = Set(storedHomes.keys)
        // Return homes in persisted order, filtered to homes that still exist.
        let ordered = homeOrder.filter { existing.contains($0) }
        // Append any homes not yet in homeOrder (migration / new installs).
        let known = Set(ordered)
        let unordered = storedHomes.keys
            .filter { !known.contains($0) }
            .sorted { storedHomes[$0]?.homeName ?? "" <= storedHomes[$1]?.homeName ?? "" }
        return ordered + unordered
    }

    /// Persists a new home display order. Only UUIDs that exist in `storedHomes` are kept.
    func updateHomeOrder(_ order: [UUID]) {
        homeOrder = order.filter { storedHomes[$0] != nil }
    }

    func createAndLoadNewStoredSettings(homeName: String) {
        activeHomeId = UUID()
        var newHome = HomePreferences(id: activeHomeId)
        newHome.homeName = homeName
        homeOrder += [activeHomeId]
        loadHomePreferences(newHome)
    }

    func renameHome(_ homeId: UUID, newHomeName: String) {
        if homeId == activeHomeId {
            modifyActiveHome {
                $0.homeName = newHomeName
            }
        } else {
            var stored = storedHomes
            stored[homeId]?.homeName = newHomeName
            storedHomes = stored
        }
    }

    /// helper function for when we update the remote connection cloudUserId for notifications
    func setCloudUserId(_ cloudUserId: String?, for homeId: UUID) {
        if homeId == activeHomeId {
            modifyActiveHome { homePreferences in
                homePreferences.remoteConnectionConfig.cloudUserId = cloudUserId
            }
        } else {
            var stored = storedHomes
            var home = stored[homeId]
            home?.remoteConnectionConfig.cloudUserId = cloudUserId
            stored[homeId] = home
            storedHomes = stored
        }
    }

    func deleteStoredHome(_ homeId: UUID) {
        guard homeId != activeHomeId else {
            // cannot remove current home
            return
        }
        var stored = storedHomes
        stored.removeValue(forKey: homeId)
        storedHomes = stored
        homeOrder = homeOrder.filter { $0 != homeId }
        CredentialsStore.delete(homeId: homeId, type: .local)
        CredentialsStore.delete(homeId: homeId, type: .remote)
    }

    func switchActiveHome(to homeId: UUID) {
        guard let storedHome = storedHomes[homeId] else {
            // we have not stored our settings in that list yet
            return
        }

        activeHomeId = homeId

        loadHomePreferences(storedHome)
    }

    private func initializeStoredHomes() {
        if storedHomes.isEmpty {
            // first there might be no stored preferences, if no preference was changed since the update
            storeActiveHome()
        }
        // Migrate existing homes into homeOrder if it hasn't been populated yet
        // (first launch after this feature, or fresh install). Alphabetical sort
        // matches the previous listStoredHomes() behaviour so existing users see
        // no change until they reorder manually.
        if homeOrder.isEmpty, !storedHomes.isEmpty {
            homeOrder = storedHomes
                .sorted { $0.value.homeName <= $1.value.homeName }
                .map(\.key)
        }
    }

    private func loadHomePreferences(_ preferences: HomePreferences) {
        internalPreferenceChange {
            _currentHomePreferences = preferences
        }
        storeActiveHome() // store home settings in case they were not yet there
    }

    private func storeActiveHome() {
        var all = storedHomes
        let homeId = activeHomeId
        all[homeId] = currentHomePreferences
        storedHomes = all
        Logger.preferences.debug("Stored preferences for current home \(homeId.uuidString)")
    }

    func modifyActiveHome(modificationFunction: (inout HomePreferences) -> Void) {
        var homePreferences = currentHomePreferences // credentials injected from Keychain
        modificationFunction(&homePreferences)
        // Persist credentials to Keychain before storing the rest to UserDefaults
        CredentialsStore.store(
            username: homePreferences.localConnectionConfig.username,
            password: homePreferences.localConnectionConfig.password,
            homeId: homePreferences.id,
            type: .local
        )
        CredentialsStore.store(
            username: homePreferences.remoteConnectionConfig.username,
            password: homePreferences.remoteConnectionConfig.password,
            homeId: homePreferences.id,
            type: .remote
        )
        _currentHomePreferences = homePreferences // encodes without credentials
        storeActiveHome()
    }

    /// Changes the active home only while it is `homeId`. A result that took a while to arrive,
    /// such as a sitemap discovered on the home's server, belongs to the home it was asked for,
    /// which a home switch may have replaced in the meantime.
    /// - Returns: Whether the home was changed.
    @discardableResult
    func modifyActiveHome(ifStill homeId: UUID, modificationFunction: @Sendable (inout HomePreferences) -> Void) -> Bool {
        guard activeHomeId == homeId else { return false }
        modifyActiveHome(modificationFunction: modificationFunction)
        return true
    }

    func modifyApplicationPreferences(modificationFunction: @Sendable (inout ApplicationPreferences) -> Void) {
        var applicationPreferences = applicationPreferences
        modificationFunction(&applicationPreferences)
        self.applicationPreferences = applicationPreferences
    }

    func setIdleOff(_ value: Bool) {
        idleOff = value
    }

    func setSendCrashReports(_ value: Bool) {
        sendCrashReports = value
    }

    func setHideStatusBar(_ value: Bool) {
        hideStatusBar = value
    }

    func setHideNavigationBar(_ value: Bool) {
        hideNavigationBar = value
    }

    func setCurrentWebViewPath(_ value: String) {
        currentWebViewPath = value
    }

    /// The pages we remember for this home, or nil if there are none or they are too old.
    /// Ones that are too old get deleted here, so they can never come back.
    func webRouteSnapshot(for homeId: UUID) -> WebRouteSnapshot? {
        guard let snapshot = webRouteStates[homeId] else { return nil }
        guard snapshot.isFresh() else {
            setWebRouteSnapshot(nil, for: homeId)
            return nil
        }
        return snapshot
    }

    func setWebRouteSnapshot(_ snapshot: WebRouteSnapshot?, for homeId: UUID) {
        var all = webRouteStates
        all[homeId] = snapshot
        webRouteStates = all
    }

    /// Returns a snapshot of all screensaver settings in one actor call.
    func screensaverPreferences() -> ScreenSaverPreferences {
        ScreenSaverPreferences(
            isEnabled: screensaverEnabled,
            showsTime: screensaverShowsTime,
            showsDate: screensaverShowsDate,
            idleInterval: screensaverIdleInterval,
            movementInterval: screensaverMovementInterval,
            fontName: screensaverFontName,
            timeFontSizeRatio: screensaverTimeFontRatio,
            dateFontRelativeSize: screensaverDateFontRatio,
            enablesAutoDimming: screensaverEnableDimming,
            dimLevel: screensaverDimLevel,
            wakeBrightnessLevel: screensaverWakeBrightness,
            showsSeconds: screensaverShowsSeconds,
            uses24HourTime: screensaverUse24Hour,
            fadeDuration: screensaverFadeDuration,
            restoresBrightness: screensaverRestoreBrightness
        )
    }

    /// Writes all screensaver settings from a snapshot in one actor call.
    func saveScreenSaverSettings(_ prefs: ScreenSaverPreferences) {
        screensaverEnabled = prefs.isEnabled
        screensaverShowsTime = prefs.showsTime
        screensaverShowsDate = prefs.showsDate
        screensaverIdleInterval = prefs.idleInterval
        screensaverMovementInterval = prefs.movementInterval
        screensaverFontName = prefs.fontName
        screensaverTimeFontRatio = prefs.timeFontSizeRatio
        screensaverDateFontRatio = prefs.dateFontRelativeSize
        screensaverEnableDimming = prefs.enablesAutoDimming
        screensaverDimLevel = prefs.dimLevel
        screensaverWakeBrightness = prefs.wakeBrightnessLevel
        screensaverShowsSeconds = prefs.showsSeconds
        screensaverUse24Hour = prefs.uses24HourTime
        screensaverFadeDuration = prefs.fadeDuration
        screensaverRestoreBrightness = prefs.restoresBrightness
    }

    /// Modify an arbitrary stored home by UUID.  If `homeId` matches the active home,
    /// delegates to `modifyActiveHome` so that `currentHomePreferences` stays in sync.
    func modifyStoredHome(_ homeId: UUID, modificationFunction: @Sendable (inout HomePreferences) -> Void) {
        if homeId == activeHomeId {
            modifyActiveHome(modificationFunction: modificationFunction)
        } else {
            var stored = storedHomes
            guard stored[homeId] != nil else { return }
            modificationFunction(&stored[homeId]!)
            let home = stored[homeId]!
            CredentialsStore.store(
                username: home.localConnectionConfig.username,
                password: home.localConnectionConfig.password,
                homeId: homeId,
                type: .local
            )
            CredentialsStore.store(
                username: home.remoteConnectionConfig.username,
                password: home.remoteConnectionConfig.password,
                homeId: homeId,
                type: .remote
            )
            storedHomes = stored
        }
    }
}

public extension Preferences {
    func firstStoredHome(where predicate: (HomePreferences) -> Bool) -> (id: UUID, record: HomePreferences)? {
        ensureMigrated()
        for (uuid, record) in storedHomes {
            guard predicate(record) else { continue }
            return (uuid, record)
        }
        return nil
    }

    func storedHome(forCloudUserId id: String) -> HomePreferences? {
        guard var home = firstStoredHome(where: { $0.remoteConnectionConfig.cloudUserId == id })?.record else {
            return nil
        }
        if let creds = CredentialsStore.retrieve(homeId: home.id, type: .local) {
            home.localConnectionConfig.username = creds.username
            home.localConnectionConfig.password = creds.password
        }
        if let creds = CredentialsStore.retrieve(homeId: home.id, type: .remote) {
            home.remoteConnectionConfig.username = creds.username
            home.remoteConnectionConfig.password = creds.password
        }
        return home
    }
}

// MARK: Migration

extension Preferences {
    private func migrateToSharedDefaultsIfRequired() {
        guard !didMigrateToSharedDefaults else { return }

        modifyActiveHome { currentHomePreferences in
            currentHomePreferences.localConnectionConfig.url = UserDefaults.standard.string(forKey: "localUrl") ?? currentHomePreferences.localConnectionConfig.url
            currentHomePreferences.localConnectionConfig.alwaysSendBasicAuth = UserDefaults.standard.object(forKey: "alwaysSendCreds") as? Bool ?? currentHomePreferences.localConnectionConfig.alwaysSendBasicAuth
            currentHomePreferences.localConnectionConfig.ignoreSSL = UserDefaults.standard.object(forKey: "ignoreSSL") as? Bool ?? currentHomePreferences.localConnectionConfig.ignoreSSL
            currentHomePreferences.remoteConnectionConfig.url = UserDefaults.standard.string(forKey: "remoteUrl") ?? currentHomePreferences.remoteConnectionConfig.url
            currentHomePreferences.remoteConnectionConfig.username = UserDefaults.standard.string(forKey: "username") ?? currentHomePreferences.remoteConnectionConfig.username
            currentHomePreferences.remoteConnectionConfig.password = UserDefaults.standard.string(forKey: "password") ?? currentHomePreferences.remoteConnectionConfig.password
            currentHomePreferences.remoteConnectionConfig.alwaysSendBasicAuth = UserDefaults.standard.object(forKey: "alwaysSendCreds") as? Bool ?? currentHomePreferences.remoteConnectionConfig.alwaysSendBasicAuth
            currentHomePreferences.remoteConnectionConfig.ignoreSSL = UserDefaults.standard.object(forKey: "ignoreSSL") as? Bool ?? currentHomePreferences.remoteConnectionConfig.ignoreSSL
            currentHomePreferences.demomode = UserDefaults.standard.object(forKey: "demomode") as? Bool ?? currentHomePreferences.demomode
            currentHomePreferences.realTimeSliders = UserDefaults.standard.object(forKey: "realTimeSliders") as? Bool ?? currentHomePreferences.realTimeSliders
            currentHomePreferences.iconType = UserDefaults.standard.object(forKey: "iconType") as? Int ?? currentHomePreferences.iconType
            currentHomePreferences.defaultSitemap = UserDefaults.standard.string(forKey: "defaultSitemap") ?? currentHomePreferences.defaultSitemap
        }

        idleOff = UserDefaults.standard.object(forKey: "idleOff") as? Bool ?? idleOff
        sendCrashReports = UserDefaults.standard.object(forKey: "sendCrashReports") as? Bool ?? sendCrashReports

        didMigrateToSharedDefaults = true
        // this was done implicitly
        didMigrateToMultipleHomes = true
    }

    private func migrateToMultipleHomesIfRequired() {
        guard !didMigrateToMultipleHomes else { return }

        migrateToSharedDefaultsIfRequired()

        let oldLocalUrl = sharedDefaults.string(forKey: "localUrl")
        let oldRemoteUrl = sharedDefaults.string(forKey: "remoteUrl")
        let oldUsername = sharedDefaults.string(forKey: "username")
        let oldPassword = sharedDefaults.string(forKey: "password")
        let oldAlwaysSendCreds = sharedDefaults.object(forKey: "alwaysSendCreds") as? Bool
        let oldIgnoreSSL = sharedDefaults.object(forKey: "ignoreSSL") as? Bool

        // Create new configuration
        var newLocalConfiguration = currentHomePreferences.localConnectionConfig
        newLocalConfiguration.url = oldLocalUrl ?? newLocalConfiguration.url
        newLocalConfiguration.alwaysSendBasicAuth = oldAlwaysSendCreds ?? newLocalConfiguration.alwaysSendBasicAuth
        newLocalConfiguration.ignoreSSL = oldIgnoreSSL ?? newLocalConfiguration.ignoreSSL

        var newRemoteConfiguration = currentHomePreferences.remoteConnectionConfig
        newRemoteConfiguration.url = oldRemoteUrl ?? newRemoteConfiguration.url
        newRemoteConfiguration.username = oldUsername ?? newRemoteConfiguration.username
        newRemoteConfiguration.password = oldPassword ?? newRemoteConfiguration.password
        newRemoteConfiguration.alwaysSendBasicAuth = oldAlwaysSendCreds ?? newRemoteConfiguration.alwaysSendBasicAuth
        newRemoteConfiguration.ignoreSSL = oldIgnoreSSL ?? newRemoteConfiguration.ignoreSSL

        // Save to Preferences
        modifyActiveHome { [sharedDefaults] currentHomePreferences in
            currentHomePreferences.defaultView = sharedDefaults.string(forKey: "defaultView") ?? currentHomePreferences.defaultView
            currentHomePreferences.demomode = sharedDefaults.object(forKey: "demomode") as? Bool ?? currentHomePreferences.demomode
            currentHomePreferences.realTimeSliders = sharedDefaults.object(forKey: "realTimeSliders") as? Bool ?? currentHomePreferences.realTimeSliders
            currentHomePreferences.iconType = sharedDefaults.object(forKey: "iconType") as? Int ?? currentHomePreferences.iconType
            currentHomePreferences.defaultSitemap = sharedDefaults.string(forKey: "defaultSitemap") ?? currentHomePreferences.defaultSitemap
            currentHomePreferences.sortSitemapsBy = sharedDefaults.object(forKey: "sortSitemapsBy") as? Int ?? currentHomePreferences.sortSitemapsBy
            currentHomePreferences.defaultMainUIPath = sharedDefaults.string(forKey: "defaultMainUIPath") ?? currentHomePreferences.defaultMainUIPath
            currentHomePreferences.alwaysAllowWebRTC = sharedDefaults.object(forKey: "alwaysAllowWebRTC") as? Bool ?? currentHomePreferences.alwaysAllowWebRTC
            currentHomePreferences.sitemapForWatch = sharedDefaults.string(forKey: "sitemapForWatch") ?? currentHomePreferences.sitemapForWatch
            currentHomePreferences.localConnectionConfig = newLocalConfiguration
            currentHomePreferences.remoteConnectionConfig = newRemoteConfiguration
            currentHomePreferences.sitemapForWatchLabel = sharedDefaults.string(forKey: "sitemapForWatchLabel") ?? currentHomePreferences.sitemapForWatchLabel
        }

        didMigrateToMultipleHomes = true
    }

    private func migrateCredentialsToKeychainIfRequired() {
        guard !didMigrateCredentialsToKeychain else { return }

        // storedHomes decodes from JSON; init(from:) uses decodeIfPresent so old credentials are still read
        for (homeId, home) in storedHomes {
            CredentialsStore.store(
                username: home.localConnectionConfig.username,
                password: home.localConnectionConfig.password,
                homeId: homeId,
                type: .local
            )
            CredentialsStore.store(
                username: home.remoteConnectionConfig.username,
                password: home.remoteConnectionConfig.password,
                homeId: homeId,
                type: .remote
            )
        }

        didMigrateCredentialsToKeychain = true
    }
}

// MARK: All connections

public extension Preferences {
    var storedHomesStream: AsyncStream<[UUID: HomePreferences]> {
        makeStream($storedHomes)
    }

    static func getNotificationConnection(of homeConfig: HomePreferences) -> ConnectionConfiguration? {
        getNotificationConnection(of: homeConfig.trackedConnections)
    }

    /// this will support mutliple connection configs, right now we just pass in the remote config
    static func getNotificationConnection(of connections: [ConnectionConfiguration?]) -> ConnectionConfiguration? {
        connections
            .compactMap(\.self)
            .filter { $0.supportsNotifications == true }
            .sorted { $0.priority > $1.priority }
            .first
    }

    func getNotificationConnection() -> ConnectionConfiguration? {
        ensureMigrated()
        return Preferences.getNotificationConnection(of: [currentHomePreferences.remoteConnectionConfig])
    }
}

// MARK: - Sample Codable Model

public extension ConnectionConfiguration {
    static let localDefault = ConnectionConfiguration(
        url: "https://openhab.local:8443",
        username: "",
        password: "",
        alwaysSendBasicAuth: false,
        ignoreSSL: false,
        supportsNotifications: false,
        priority: 0
    )

    static let remoteDefault = ConnectionConfiguration(
        url: "https://myopenhab.org",
        username: "",
        password: "",
        alwaysSendBasicAuth: false,
        ignoreSSL: false,
        supportsNotifications: true,
        priority: 1
    )

    /// The single connection every demo home is tracked against, regardless of its
    /// stored local/remote configuration.
    static let demo = ConnectionConfiguration(
        url: "https://demo.openhab.org",
        username: "",
        password: "",
        priority: 0
    )
}
