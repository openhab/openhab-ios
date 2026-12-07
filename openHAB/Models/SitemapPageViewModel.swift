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
import OpenHABCore
import os.log
import SwiftUI

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.openhab.app", category: "SitemapPageViewModel")

@MainActor
class SitemapPageViewModel: ObservableObject {
    @Published var currentPage: OpenHABPage?
    @Published var searchText = "" {
        didSet {
            rebuildRowInputs()
        }
    }

    @Published var error: (any LocalizedError)?
    @Published var isLoading = true
    @Published var isUpdating = false
    @Published var openHABRootUrl: String?
    @Published var showSearchField = false
    @Published var commandStates: [String: WidgetCommandLifecycleState] = [:]
    @Published private(set) var trackerStatus: NetworkStatus = .stopped
    @Published var widgetUpdateVersions: [String: Int] = [:]
    @Published private(set) var rowInputs: [SitemapRowInput] = []
    @Published var navigationPath: [LinkedPageNavigation] = []
    private(set) var rowInputLayoutVersion = 0

    let networkTracker = MainActorNetworkTracker.shared
    var openAPIService: OpenAPIService?
    private var activeConnectionInfo: ConnectionInfo?
    var serverProperties: OpenHABServerProperties?
    /// The connection `openAPIService` and `serverProperties` are of. Two homes can share a
    /// server URL, so it is the whole configuration, credentials included.
    private(set) var serviceConfiguration: ConnectionConfiguration?
    private var pageHandlingTask: Task<Void, Never>?
    var sseStreamTask: Task<Void, Never>?
    private var foregroundRefreshTask: Task<Void, Never>?
    private var networkObserverTask: Task<Void, Never>?
    let commandDispatcher = WidgetCommandDispatcher()
    let sitemapEventStream = SitemapEventStream()
    var defaultSitemap = ""
    private var defaultSitemapLabel = ""
    private var fallbackTitle = ""
    @Published var pageId = ""
    private var isLinkedPage = false
    private var pageNetworkStatus: NetworkStatus?
    private var pageNetworkStatusAvailable = false
    var sseConnected = false
    var sseNeedsRefreshOnReconnect = false
    var ssePreferred = true
    private var activePageHandlingKey: String?
    private var activePageHandlingID: UUID?
    var commandStateResetTasks: [String: Task<Void, Never>] = [:]
    var commandStateVersions: [String: Int] = [:]
    var queuedCommands: [String: QueuedCommand] = [:]
    private var rowWidgetIndex: [RowID: OpenHABWidget] = [:]
    private var previousBuildRenderKeys: [WidgetRenderKey] = []
    private var previousBuildRowIDs: [RowID] = []
    var sliderValueOverrides: [String: Double] = [:]
    var sliderOverrideResetTasks: [String: Task<Void, Never>] = [:]
    var lastForegroundRefreshAt: Date = .distantPast
    private var isPageVisibleForRefresh = false
    private var lastUIUpdateAt: Date = .distantPast
    private var coalescedLongPollUpdateCount = 0
    private var pendingLongPollPage: OpenHABPage?
    private var pendingLinkedPageNavigation: LinkedPageNavigation?
    private var longPollDebounceTask: Task<Void, Never>?
    private var foregroundObserverTask: Task<Void, Never>?
    private var preferencesObserverTask: Task<Void, Never>?
    private var rowInputRebuildTask: Task<Void, Never>?
    /// The current home and the connections to its servers, from the preferences stream; nil
    /// until it first reports. The sitemap is the home's, so only its servers are asked for it.
    private(set) var homeId: UUID?
    private(set) var homeServers: Set<ConnectionIdentity>?
    /// Whether page handling was put off because the home was not known yet.
    private(set) var isWaitingForHome = false
    /// Whether page handling was put off until the active connection is one of the home's.
    private(set) var isWaitingForHomeConnection = false
    /// Whether this linked page's home is no longer the active one. The page is one of that
    /// home's sitemap, so it never starts again, even if a connection arrives before navigation
    /// removes it.
    private(set) var hasLeftHome = false

    var pageTitle: String {
        let title = currentPage?.title.labelValueTitle ?? ""

        if !title.isEmpty {
            return title
        }
        if !fallbackTitle.isEmpty {
            return fallbackTitle.labelValueTitle
        }
        if !defaultSitemapLabel.isEmpty {
            return defaultSitemapLabel.labelValueTitle
        }
        // SitemapPageView shows a redacted placeholder title when loading
        return ""
    }

    var isLinked: Bool {
        isLinkedPage
    }

    init() {
        startObservers()
    }

    init(pageUrl: String, title: String, pageId: String = "") {
        isLinkedPage = true

        // Extract sitemap name and pageId from the REST URL (…/sitemaps/{name}/{pageId})
        if let url = URL(string: pageUrl) {
            let parts = url.pathComponents
            if let idx = parts.firstIndex(of: "sitemaps"), idx + 1 < parts.count {
                defaultSitemap = parts[idx + 1]
            }
            if pageId.isEmpty {
                self.pageId = url.lastPathComponent
            } else {
                self.pageId = pageId
            }
        }

        startObservers()
        fallbackTitle = title
        defaultSitemapLabel = title

        // Set openHABRootUrl from current active connection for charts/images
        openHABRootUrl = networkTracker.activeConnection?.configuration.url
    }

    init(sitemapName: String, pageUrl: String, title: String, pageId: String) {
        defaultSitemap = sitemapName
        isLinkedPage = true
        startObservers()
        fallbackTitle = title
        defaultSitemapLabel = title
        self.pageId = pageId

        // Set openHABRootUrl from current active connection for charts/images
        openHABRootUrl = networkTracker.activeConnection?.configuration.url
    }

    init(sitemapName: String, initialNavigationPath: [LinkedPageNavigation] = []) {
        defaultSitemap = sitemapName
        navigationPath = initialNavigationPath
        startObservers()
        openHABRootUrl = networkTracker.activeConnection?.configuration.url
    }

    /// Initializes the view model with a fixed set of widgets, without loading or polling
    init(pageUrl: String = "", title: String = "Preview Page", pageId: String = "", widgets: [OpenHABWidget]) {
        isLinkedPage = !pageUrl.isEmpty
        fallbackTitle = title
        self.pageId = pageId
        currentPage = OpenHABPage(
            pageId: pageId.isEmpty ? UUID().uuidString : pageId,
            title: title,
            link: pageUrl,
            leaf: false,
            widgets: widgets,
            icon: ""
        )
        rebuildRowInputs()
    }

    private func startObservers() {
        trackerStatus = networkTracker.status

        // Observe connection and status changes together via the actor's own state stream.
        // Connection changes skip the initial value (initial load is triggered by .task in
        // the view); status changes are handled from the first emitted value, matching
        // trackerStatus's synchronous seed above.
        networkObserverTask = Task { [weak self] in
            var previousConnection = self?.networkTracker.activeConnection
            var previousStatus: NetworkStatus?
            for await state in await NetworkTracker.shared.stateStream() {
                if state.activeConnection != previousConnection {
                    previousConnection = state.activeConnection
                    await MainActor.run { [weak self] in
                        self?.handleActiveConnectionChange(state.activeConnection)
                    }
                }
                if state.status != previousStatus {
                    previousStatus = state.status
                    await MainActor.run { [weak self] in
                        self?.trackerStatus = state.status
                        if state.status == .connected {
                            self?.flushQueuedCommands()
                        }
                    }
                }
            }
        }

        // Observe active home preference changes. Restores the live observation that was
        // removed when Preferences was converted to a plain actor. The stream fires
        // immediately with the current value (initial sitemap load) and again on every
        // preference write (e.g. sitemap selection from the menu).
        preferencesObserverTask = Task { [weak self] in
            for await prefs in await Preferences.shared.currentHomePreferencesStream {
                await MainActor.run { [weak self] in
                    self?.applyHomePreferences(prefs)
                }
            }
        }

        // Observe application preference changes — fires immediately with the current value
        // and again on every write, replacing the one-shot loadSettings() read.
        Task { [weak self] in
            for await appPrefs in await Preferences.shared.applicationPreferencesStream {
                await MainActor.run { [weak self] in
                    self?.showSearchField = appPrefs.showSearchField
                }
            }
        }

        // Linked pages are not covered by SitemapNavigationView's scenePhase observer.
        // Observe UIApplication.didBecomeActiveNotification directly — more reliable than
        // scenePhase environment propagation through NavigationLink destinations.
        if isLinkedPage {
            foregroundObserverTask = Task { [weak self] in
                let notifications = NotificationCenter.default.notifications(
                    named: .appDidBecomeActive
                )
                for await _ in notifications {
                    await MainActor.run { [weak self] in
                        self?.refreshOnForeground()
                    }
                }
            }
        }
    }

    func rebuildRowInputs() {
        let pageKey = "\(defaultSitemap)|\(pageId)"
        let widgets = relevantWidgets
        rowInputRebuildTask?.cancel()
        rowInputRebuildTask = Task { [weak self, pageKey, widgets] in
            let result = await SitemapPageViewModel.buildRowInputs(pageKey: pageKey, widgets: widgets)
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.applySnapshotRowInputBuildResult(result, widgets: widgets)
            }
        }
    }

    func widget(for rowID: RowID) -> OpenHABWidget? {
        rowWidgetIndex[rowID]
    }

    func widgetUpdateVersion(for widgetId: String) -> Int {
        widgetUpdateVersions[widgetId] ?? 0
    }

    func sliderOverrideValue(for itemname: String?) -> Double? {
        guard let itemname, !itemname.isEmpty else { return nil }
        return sliderValueOverrides[itemname]
    }

    func setSliderOverrideValue(_ value: Double, for itemname: String?) {
        guard let itemname, !itemname.isEmpty else { return }
        sliderOverrideResetTasks[itemname]?.cancel()
        sliderOverrideResetTasks[itemname] = nil
        objectWillChange.send()
        sliderValueOverrides[itemname] = value
    }

    @discardableResult
    func syncSliderOverridesWithServerState(for widgets: [OpenHABWidget]) -> Int {
        clearSyncedSliderOverrides(using: widgets)
    }

    deinit {
        networkObserverTask?.cancel()
        foregroundObserverTask?.cancel()
        preferencesObserverTask?.cancel()
        pageHandlingTask?.cancel()
        sseStreamTask?.cancel()
        let stream = sitemapEventStream
        Task { await stream.stop() }
        foregroundRefreshTask?.cancel()
        longPollDebounceTask?.cancel()
        commandStateResetTasks.values.forEach { $0.cancel() }
        commandStateResetTasks.removeAll()
        sliderOverrideResetTasks.values.forEach { $0.cancel() }
        sliderOverrideResetTasks.removeAll()
        rowInputRebuildTask?.cancel()
    }
}

@MainActor
extension SitemapPageViewModel {
    private static func buildRowInputs(pageKey: String,
                                       widgets: [OpenHABWidget],
                                       previousRenderKeys: [WidgetRenderKey] = [],
                                       previousInputs: [SitemapRowInput] = [],
                                       previousRowIDs: [RowID] = []) async -> SnapshotRowInputBuildResult {
        let snapshots = widgets.map { WidgetMappingSnapshot(widget: $0) }
        return await Task.detached(priority: .userInitiated) {
            SitemapRowInputSnapshotBuilder.buildIncrementally(
                pageKey: pageKey,
                widgets: snapshots,
                previousRenderKeys: previousRenderKeys,
                previousInputs: previousInputs,
                previousRowIDs: previousRowIDs
            )
        }.value
    }

    func markAppeared() {
        isPageVisibleForRefresh = true
    }

    func stopPageHandling() {
        isPageVisibleForRefresh = false
        pageHandlingTask?.cancel()
        pageHandlingTask = nil
        sseStreamTask?.cancel()
        sseStreamTask = nil
        let stream = sitemapEventStream
        Task { await stream.stop() }
        foregroundRefreshTask?.cancel()
        foregroundRefreshTask = nil
        longPollDebounceTask?.cancel()
        longPollDebounceTask = nil
        pendingLongPollPage = nil
        coalescedLongPollUpdateCount = 0
        activePageHandlingKey = nil
        activePageHandlingID = nil
    }

    /// Takes the current home's preferences: its servers, and for the root page its sitemap.
    /// Linked pages keep the sitemap their caller set, and stay bound to their home: once it is
    /// no longer active they stop for good, since their page is that home's.
    func applyHomePreferences(_ prefs: HomePreferences) {
        let homeWasKnown = homeId != nil
        let homeDidChange = homeWasKnown && homeId != prefs.id
        // The home's connections were edited in place, e.g. its credentials: the page's service
        // is of a connection the home no longer has. Only the page on screen restarts; another
        // replaces its service when it is shown again.
        let serviceIsStale = !homeDidChange && isPageVisibleForRefresh
            && serviceConfiguration.map { !prefs.serverConnections.contains($0.identity) } ?? false

        if homeDidChange {
            discardCommandsOfPreviousHome()
        }
        if isLinkedPage {
            guard !hasLeftHome else { return }
            if homeDidChange {
                hasLeftHome = true
                stopPageHandling()
                return
            }
            homeId = prefs.id
            homeServers = prefs.serverConnections
            if !homeWasKnown, isWaitingForHome {
                startPageHandling(forceRestart: true, reason: "home-known")
            } else if serviceIsStale {
                startPageHandling(forceRestart: true, reason: "connections-edited")
            }
            return
        }

        homeId = prefs.id
        homeServers = prefs.serverConnections

        let newSitemap = prefs.defaultSitemap
        if !homeWasKnown, isWaitingForHome, newSitemap.isEmpty || newSitemap == defaultSitemap {
            // A page made during a home switch waited for its home before asking any server.
            startPageHandling(forceRestart: true, reason: "home-known")
            return
        }
        if homeDidChange {
            // Nothing of the previous home's sitemap applies to the new one: an empty name is
            // discovered on the new home's server.
            defaultSitemap = newSitemap
            defaultSitemapLabel = ""
            pageId = ""
            navigationPath = []
            pendingLinkedPageNavigation = nil
            currentPage = nil
            rebuildRowInputs()
        } else if !newSitemap.isEmpty, newSitemap != defaultSitemap {
            defaultSitemap = newSitemap
        } else if !serviceIsStale {
            return
        }
        // A restart with edited connections waits for the home's new one if it isn't active yet,
        // and replaces the service, which is of a connection the home no longer has.
        let reason = homeDidChange ? "home-switched" : serviceIsStale ? "connections-edited" : "settings-updated"
        startPageHandling(forceRestart: true, reason: reason)
    }

    /// Whether `connection` is one of the current home's, credentials included: two homes can
    /// share a server URL, e.g. the openHAB Cloud, with different accounts. False while the home
    /// is not known yet: a page made during a home switch can't tell the new home's connection
    /// from the previous one's until the preferences stream reports, which it does right away.
    func belongsToCurrentHome(_ connection: ConnectionInfo) -> Bool {
        guard !hasLeftHome else { return false }
        return homeServers?.contains(connection.configuration.identity) ?? false
    }

    /// Stops loading while the active connection is to another home's server, as during a home
    /// switch, where the new home and its connection arrive one after the other. The page starts
    /// again when the other one arrives: the connection through `handleActiveConnectionChange`,
    /// the home through `applyHomePreferences`.
    private func waitForCurrentHomeConnection(reason: String) {
        logger.info("Waiting for a connection to the current home (reason: \(reason, privacy: .public))")
        isWaitingForHome = homeServers == nil
        isWaitingForHomeConnection = true
        pageHandlingTask?.cancel()
        pageHandlingTask = nil
        sseStreamTask?.cancel()
        sseStreamTask = nil
        let stream = sitemapEventStream
        Task { await stream.stop() }
        longPollDebounceTask?.cancel()
        longPollDebounceTask = nil
        pendingLongPollPage = nil
        activePageHandlingKey = nil
        activePageHandlingID = nil
        // Both belong to the other server.
        openAPIService = nil
        serverProperties = nil
        serviceConfiguration = nil
        error = nil
        isLoading = currentPage == nil
        isUpdating = false
    }

    func refreshOnForeground() {
        // Only refresh pages that are currently visible. Off-screen pages are marked not visible via
        // stopPageHandling() when they disappear; they restart via .task when re-shown.
        guard isPageVisibleForRefresh else { return }
        // Coalesce repeated .active transitions from scene/system churn.
        let now = Date()
        guard now.timeIntervalSince(lastForegroundRefreshAt) > 0.75 else { return }
        lastForegroundRefreshAt = now

        guard foregroundRefreshTask == nil else { return }
        logger.info("FG refresh: scheduled")
        foregroundRefreshTask = Task { [weak self] in
            self?.startPageHandling(
                forceRestart: true,
                reason: "scene-became-active",
                preserveCurrentContent: true,
                recreateService: true
            )
            await MainActor.run {
                self?.foregroundRefreshTask = nil
            }
        }
    }

    func startPageHandling(forceRestart: Bool = false,
                           reason: String = "manual",
                           preserveCurrentContent: Bool = false,
                           recreateService: Bool = false) {
        guard !hasLeftHome else {
            logger.info("Not starting a page of a home that is no longer active (reason: \(reason, privacy: .public))")
            return
        }
        guard networkTracker.activeConnection != nil || networkTracker.status != .stopped else {
            logger.info("Deferring page load until NetworkTracker starts (reason: \(reason, privacy: .public))")
            error = nil
            if currentPage == nil {
                isLoading = true
            }
            isUpdating = false
            return
        }
        if let activeConnection = networkTracker.activeConnection, !belongsToCurrentHome(activeConnection) {
            waitForCurrentHomeConnection(reason: reason)
            return
        }
        isWaitingForHome = false
        isWaitingForHomeConnection = false

        let requestedKey = "\(defaultSitemap)|\(pageId)"
        if !forceRestart,
           let activeTask = pageHandlingTask,
           !activeTask.isCancelled,
           activePageHandlingKey == requestedKey {
            logger.info("Skipping duplicate page handling start for \(requestedKey, privacy: .public), reason: \(reason, privacy: .public)")
            return
        }

        pageHandlingTask?.cancel()
        sseStreamTask?.cancel()
        sseStreamTask = nil
        longPollDebounceTask?.cancel()
        longPollDebounceTask = nil
        pendingLongPollPage = nil
        lastUIUpdateAt = .distantPast
        coalescedLongPollUpdateCount = 0
        error = nil // Clear any previous errors when starting a new page handling session
        if reason != "sse-fallback" {
            ssePreferred = true
        }
        if preserveCurrentContent, currentPage != nil {
            isLoading = false
            isUpdating = true
        } else {
            isLoading = true // Show redacted view immediately
            isUpdating = false
        }

        let runID = UUID()
        activePageHandlingID = runID
        activePageHandlingKey = requestedKey

        logger.info("🚀 Starting page load and long polling flow (reason: \(reason, privacy: .public), run: \(runID.uuidString, privacy: .public), key: \(requestedKey, privacy: .public))")

        pageHandlingTask = Task {
            await runPageHandling(
                runID: runID,
                reason: reason,
                recreateService: recreateService
            )
        }
    }

    private func runPageHandling(runID: UUID,
                                 reason: String,
                                 recreateService: Bool) async {
        let pipelineStartedAt = Date()
        var diagnostics = SitemapInitialLoadMeasurement(
            reason: reason,
            isLinkedPage: isLinkedPage,
            hasCurrentPage: currentPage != nil,
            connectionWasReady: networkTracker.activeConnection != nil,
            pipelineStartedAt: pipelineStartedAt
        )

        defer {
            if activePageHandlingID == runID {
                pageHandlingTask = nil
                activePageHandlingID = nil
            }
        }

        do {
            guard await ensureSitemapAvailableForHandling() else {
                diagnostics.log(
                    status: "failed",
                    page: currentPage,
                    rowCount: rowInputs.count,
                    errorDescription: "No sitemap available"
                )
                return
            }

            diagnostics.beginConnectionSelection()
            guard let activeConnection = await waitForConnectionForHandling() else {
                diagnostics.log(
                    status: "failed",
                    page: currentPage,
                    rowCount: rowInputs.count,
                    errorDescription: "No active connection"
                )
                return
            }
            guard belongsToCurrentHome(activeConnection) else {
                diagnostics.log(
                    status: "failed",
                    page: currentPage,
                    rowCount: rowInputs.count,
                    errorDescription: "Active connection belongs to another home"
                )
                waitForCurrentHomeConnection(reason: reason)
                return
            }

            diagnostics.beginServiceSetup(connection: activeConnection.configuration)
            try setupServiceIfNeeded(activeConnection: activeConnection, forceRecreate: recreateService)
            if serverProperties == nil {
                await loadServerProperties()
            }
            // A home switch while this run waited replaced the sitemap name and cancelled the
            // run: going on would ask this run's server, the previous home's, for the new name.
            try Task.checkCancellation()

            if defaultSitemapLabel.isEmpty {
                diagnostics.beginLabelFetch()
                await fetchSitemapLabel()
                try Task.checkCancellation()
            }

            guard let service = openAPIService else {
                diagnostics.log(
                    status: "failed",
                    page: currentPage,
                    rowCount: rowInputs.count,
                    errorDescription: "Sitemap service unavailable"
                )
                return
            }

            var lastResponseAt: Date?
            diagnostics.beginInitialRequest()

            for try await event in SitemapPageLoader.stream(
                sitemapName: defaultSitemap,
                pageId: pageId,
                service: service,
                shouldRetry: shouldRetryLongPolling,
                onLongPollError: { _, requestMs, willRetry in
                    Task { @MainActor in
                        SitemapDiagnostics.logLongPoll(
                            requestMs: requestMs,
                            returnedPage: false,
                            status: willRetry ? "retry" : "failed",
                            responseGapMs: nil
                        )
                    }
                }
            ) {
                try Task.checkCancellation()
                guard activePageHandlingID == runID else {
                    logger.info("Ignoring stale page result for run \(runID.uuidString, privacy: .public)")
                    return
                }

                let responseAt = Date()

                switch event {
                case let .initialFetch(page):
                    isLoading = false
                    isUpdating = false
                    diagnostics.beginUIPreparation()
                    if let page {
                        await updateUI(with: page, origin: .initialPoll)
                    }
                    diagnostics.log(
                        status: page == nil ? "empty" : "success",
                        page: page,
                        rowCount: rowInputs.count
                    )
                    if shouldUseSSE() {
                        logger.info("Using SSE for sitemap updates")
                        let ssePageId = currentPage?.pageId.isEmpty == false ? currentPage!.pageId : defaultSitemap
                        await startSSE(sitemap: defaultSitemap, pageId: ssePageId)
                        return // SSE takes over; stream task cancelled via onTermination
                    }
                    logger.info("Using long polling for sitemap updates")
                case let .longPoll(page, requestMs):
                    let responseGapMs = lastResponseAt.map { Int((responseAt.timeIntervalSince($0) * 1000).rounded()) }
                    SitemapDiagnostics.logLongPoll(
                        requestMs: requestMs,
                        returnedPage: true,
                        status: "success",
                        responseGapMs: responseGapMs
                    )
                    scheduleLongPollUIUpdate(page: page, runID: runID)
                }

                lastResponseAt = responseAt
            }
        } catch {
            diagnostics.log(
                status: error is CancellationError ? "cancelled" : "failed",
                page: currentPage,
                rowCount: rowInputs.count,
                errorDescription: error.localizedDescription
            )
            handlePageHandlingError(error)
        }
    }

    private func ensureSitemapAvailableForHandling() async -> Bool {
        // Discovery asks the home's server for its sitemaps: it waits until the home is known.
        if defaultSitemap.isEmpty, homeId == nil {
            waitForCurrentHomeConnection(reason: "discovery-before-home-known")
            return false
        }
        if defaultSitemap.isEmpty {
            await discoverAndSelectSitemap()
        }
        guard !defaultSitemap.isEmpty else {
            logger.error("startPageHandling: Cannot run with empty sitemap after discovery")
            isLoading = false
            isUpdating = false
            return false
        }
        return true
    }

    private func waitForConnectionForHandling() async -> ConnectionInfo? {
        if let activeConnection = networkTracker.activeConnection {
            activeConnectionInfo = activeConnection
            openHABRootUrl = activeConnection.configuration.url
            return activeConnection
        }
        activeConnectionInfo = nil

        guard let activeConnection = await NetworkTracker.shared.waitForActiveConnection() else {
            logger.error("Failed to establish connection within timeout")
            isLoading = false
            isUpdating = false
            return nil
        }
        activeConnectionInfo = activeConnection
        openHABRootUrl = activeConnection.configuration.url
        serverProperties = nil
        return activeConnection
    }

    /// Makes sure the service is the one of `activeConnection`: a service kept from another
    /// connection, e.g. the previous home's, would ask that one's server.
    private func setupServiceIfNeeded(activeConnection: ConnectionInfo, forceRecreate: Bool = false) throws {
        if forceRecreate || openAPIService == nil || serviceConfiguration != activeConnection.configuration {
            try useService(for: activeConnection)
            if forceRecreate {
                logger.info("Recreated OpenAPIService for fresh sitemap polling")
            }
        }
    }

    /// Makes the service of `connection`, and forgets the properties of the previous
    /// connection's server when it was another.
    private func useService(for connection: ConnectionInfo) throws {
        let service = try makeSitemapService(for: connection)
        if serviceConfiguration != connection.configuration {
            serverProperties = nil
        }
        openAPIService = service
        serviceConfiguration = connection.configuration
        // Commands made while there was none go out now, over the home's connection.
        flushQueuedCommands()
    }

    /// Fetches the server properties of the current service, and keeps them only if the service
    /// is still of the same connection when they arrive.
    private func loadServerProperties() async {
        guard let service = openAPIService, let configuration = serviceConfiguration else { return }
        let properties = try? await service.getRoot()
        guard serviceConfiguration == configuration else { return }
        serverProperties = properties
    }

    private func scheduleLongPollUIUpdate(page: OpenHABPage, runID: UUID) {
        let minInterval: TimeInterval = 0.25
        let elapsed = Date().timeIntervalSince(lastUIUpdateAt)

        if elapsed >= minInterval {
            // Quiet period has elapsed — apply immediately, no delay.
            longPollDebounceTask?.cancel()
            longPollDebounceTask = nil
            pendingLongPollPage = nil
            lastUIUpdateAt = Date()
            SitemapDiagnostics.logLongPollDebounce(
                action: "immediate",
                elapsedMs: Int((elapsed * 1000).rounded()),
                remainingMs: 0,
                replacedPendingPage: false,
                coalescedUpdates: coalescedLongPollUpdateCount
            )
            coalescedLongPollUpdateCount = 0
            Task { @MainActor [weak self] in
                await self?.updateUI(with: page, origin: .longPolling)
            }
        } else {
            // Within burst window — store latest page and (re)schedule a deferred apply.
            // Earlier pending page is discarded; the newest server state always wins.
            let replacedPendingPage = pendingLongPollPage != nil
            coalescedLongPollUpdateCount += 1
            pendingLongPollPage = page
            longPollDebounceTask?.cancel()
            let remaining = minInterval - elapsed
            SitemapDiagnostics.logLongPollDebounce(
                action: "scheduled",
                elapsedMs: Int((elapsed * 1000).rounded()),
                remainingMs: Int((remaining * 1000).rounded()),
                replacedPendingPage: replacedPendingPage,
                coalescedUpdates: coalescedLongPollUpdateCount
            )
            let deferredStartedAt = Date()
            longPollDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard let self, !Task.isCancelled,
                      activePageHandlingID == runID,
                      let page = pendingLongPollPage else { return }
                pendingLongPollPage = nil
                lastUIUpdateAt = Date()
                SitemapDiagnostics.logLongPollDebounce(
                    action: "deferredApply",
                    elapsedMs: Int((Date().timeIntervalSince(deferredStartedAt) * 1000).rounded()),
                    remainingMs: 0,
                    replacedPendingPage: false,
                    coalescedUpdates: coalescedLongPollUpdateCount
                )
                coalescedLongPollUpdateCount = 0
                await updateUI(with: page, origin: .longPolling)
            }
        }
    }

    @MainActor
    private func updateUI(with page: OpenHABPage, origin: PageUpdateOrigin) async {
        let updateStartedAt = Date()
        logger.debug("Incoming sitemap update origin=\(origin.rawValue, privacy: .public), widgets=\(page.widgets.count)")
        let titleChanged = currentPage == nil || currentPage?.title != page.title
        let oldInputs = rowInputs
        let newWidgets = page.widgets

        // Phase 1: apply new page directly — no reconcile needed.
        // The new architecture (SitemapRowInput value types + WidgetRenderKey change detection)
        // does not rely on widget object identity.
        let applyStartedAt = Date()
        injectSendCommand(for: newWidgets)
        currentPage = page

        // Apply a pending linked-page navigation on the first non-nil page update, regardless
        // of origin. Checking only .initialPoll was insufficient because the loader emits
        // .initialFetch(nil) when the server returns no page, skipping updateUI entirely;
        // the next update arrives as .longPolling and the destination was never consumed.
        if let nav = pendingLinkedPageNavigation.take() {
            navigationPath.append(nav)
        }

        // Phase 2: slider override sync
        _ = clearSyncedSliderOverrides(using: newWidgets)
        let firstApplyMs = Int((Date().timeIntervalSince(applyStartedAt) * 1000).rounded())

        // Phase 3: row input rebuild (incremental — reuses inputs for unchanged rows)
        let pageKey = "\(defaultSitemap)|\(pageId)"
        let visibleWidgets = relevantWidgets
        let prevRenderKeys = previousBuildRenderKeys
        let prevRowIDs = previousBuildRowIDs
        let prevInputs = rowInputs
        rowInputRebuildTask?.cancel()
        rowInputRebuildTask = nil
        let buildStartedAt = Date()
        let rowInputBuildResult = await SitemapPageViewModel.buildRowInputs(
            pageKey: pageKey,
            widgets: visibleWidgets,
            previousRenderKeys: prevRenderKeys,
            previousInputs: prevInputs,
            previousRowIDs: prevRowIDs
        )
        let buildRowInputsMs = Int((Date().timeIntervalSince(buildStartedAt) * 1000).rounded())
        let snapshotApplyStartedAt = Date()
        applySnapshotRowInputBuildResult(rowInputBuildResult, widgets: visibleWidgets)
        let snapshotApplyMs = Int((Date().timeIntervalSince(snapshotApplyStartedAt) * 1000).rounded())

        let inputsChanged = rowInputs != oldInputs

        // Bump widget update versions only for rows whose content changed.
        // When count is stable, zip lets us pinpoint exactly which rows differ.
        // When structure changed (rows added/removed), fall back to bumping all.
        if inputsChanged {
            if rowInputs.count == oldInputs.count {
                for (newInput, oldInput) in zip(rowInputs, oldInputs) where newInput != oldInput {
                    if let widget = rowWidgetIndex[newInput.rowID] {
                        widgetUpdateVersions[widget.widgetId, default: 0] += 1
                    }
                }
            } else {
                trackWidgetUpdates(in: newWidgets)
            }
        }

        // Diagnostic logging — all O(N) analysis work is guarded so it never runs in production.
        if SitemapDiagnostics.isEnabled {
            let t0 = Date()
            let changedRowCount = rowInputs.count == oldInputs.count
                ? zip(rowInputs, oldInputs).count { $0.0 != $0.1 }
                : rowInputs.count
            let changedRowKinds = SitemapDiagnostics.changedRowKinds(from: oldInputs, to: rowInputs)
            let analysisMs = Int((Date().timeIntervalSince(t0) * 1000).rounded())
            SitemapDiagnostics.logUpdate(
                origin: origin,
                widgetCount: page.widgets.count,
                rowCount: rowInputs.count,
                inputsChanged: inputsChanged,
                titleChanged: titleChanged,
                reusedInputCount: rowInputBuildResult.reusedInputCount,
                changedRowCount: changedRowCount,
                changedRowKinds: changedRowKinds,
                analysisMs: analysisMs,
                buildRowInputsMs: buildRowInputsMs,
                applyStateMs: firstApplyMs + snapshotApplyMs,
                totalUpdateMs: Int((Date().timeIntervalSince(updateStartedAt) * 1000).rounded())
            )
            let iconSnapshot = await IconLoadDiagnostics.shared.snapshotAndReset()
            SitemapDiagnostics.logIconSummary(iconSnapshot)
        }
    }

    private func applySnapshotRowInputBuildResult(_ result: SnapshotRowInputBuildResult, widgets: [OpenHABWidget]) {
        var index: [RowID: OpenHABWidget] = [:]
        index.reserveCapacity(min(result.rowIDs.count, widgets.count))
        for (rowID, widget) in zip(result.rowIDs, widgets) {
            index[rowID] = widget
        }

        let rowInputLayoutChanged = SitemapRowLayoutIdentity.makeIdentities(from: result.inputs) !=
            SitemapRowLayoutIdentity.makeIdentities(from: rowInputs)

        rowWidgetIndex = index
        previousBuildRenderKeys = result.renderKeys
        previousBuildRowIDs = result.rowIDs
        if result.inputs != rowInputs {
            if rowInputLayoutChanged {
                rowInputLayoutVersion += 1
            }
            rowInputs = result.inputs
        }
    }

    private func trackWidgetUpdates(in widgets: [OpenHABWidget]) {
        for widget in widgets {
            widgetUpdateVersions[widget.widgetId, default: 0] += 1
        }
    }

    func clearSyncedSliderOverrides(using widgets: [OpenHABWidget]) -> Int {
        guard !sliderValueOverrides.isEmpty else { return 0 }
        var cleared = 0

        for widget in widgets {
            guard let item = widget.item else {
                cleared += clearSyncedSliderOverrides(using: widget.widgets)
                continue
            }

            let itemname = item.name
            guard let overrideValue = sliderValueOverrides[itemname] else {
                cleared += clearSyncedSliderOverrides(using: widget.widgets)
                continue
            }

            let serverValue = item.state?.parseAsNumber(format: item.stateDescription?.numberPattern).value ?? .nan
            guard serverValue.isFinite else {
                cleared += clearSyncedSliderOverrides(using: widget.widgets)
                continue
            }

            let threshold = max(widget.step, 0.001)
            if abs(serverValue - overrideValue) <= threshold {
                clearSliderOverride(for: itemname)
                cleared += 1
                logger.debug("Cleared slider override for \(itemname, privacy: .public) (server=\(serverValue), override=\(overrideValue))")
            }

            cleared += clearSyncedSliderOverrides(using: widget.widgets)
        }

        return cleared
    }

    func reload() async {
        do {
            isLoading = true
            try await setupConnection()
            // Fetch sitemap label if we don't have it yet
            if defaultSitemapLabel.isEmpty {
                await fetchSitemapLabel()
            }
            try await loadCurrentPage()
        } catch {
            self.error = error as? any LocalizedError
        }
        isLoading = false
    }

    private func setupConnection() async throws {
        guard let activeConnection = await NetworkTracker.shared.waitForActiveConnection() else {
            throw SitemapPageError.noActiveConnection
        }
        // Another home's server would discover, and save, a sitemap of the wrong home.
        guard belongsToCurrentHome(activeConnection) else {
            throw SitemapPageError.noActiveConnection
        }

        activeConnectionInfo = activeConnection
        try useService(for: activeConnection)
        await loadServerProperties()
    }

    private func loadCurrentPage() async throws {
        guard let service = openAPIService else { throw SitemapPageError.serviceUnavailable }

        guard let page = try await service.pollDataForPage(
            sitemapname: defaultSitemap,
            pageId: pageId,
            longPolling: false
        ) else {
            throw SitemapPageError.noData
        }

        injectSendCommand(for: page.widgets)
        currentPage = page
        let result = await SitemapPageViewModel.buildRowInputs(pageKey: "\(defaultSitemap)|\(pageId)", widgets: relevantWidgets)
        applySnapshotRowInputBuildResult(result, widgets: relevantWidgets)
    }

    private nonisolated func shouldRetryLongPolling(after error: any Error) -> Bool {
        if let urlError = OpenAPIErrorInspector.underlyingURLError(from: error) {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet, .cannotFindHost:
                return true
            default:
                break
            }
        }

        if let openAPIError = error as? OpenAPIServiceError {
            switch openAPIError {
            case let .undocumented(statusCode, _):
                return statusCode == 408 || statusCode == 499 || statusCode == 502 || statusCode == 503 || statusCode == 504
            case .badRequest, .notFound, .noRootURL, .unAuthorized:
                break
            }
        }

        return false
    }

    private func injectSendCommand(for widgets: [OpenHABWidget]) {
        for widget in widgets {
            widget.sendCommand = { [weak self] item, command in
                self?.sendCommand(item, commandToSend: command)
            }

            // If widget has nested children (e.g., frames/groups), inject recursively
            injectSendCommand(for: widget.widgets)
        }
    }

    @MainActor
    func configureSitemap(name: String, pageId: String?) {
        defaultSitemap = name
        defaultSitemapLabel = ""
        self.pageId = pageId ?? ""
        navigationPath = []
        pendingLinkedPageNavigation = nil
        error = nil
        ssePreferred = true
    }

    private func fetchSitemapLabel() async {
        guard let service = openAPIService else {
            logger.error("OpenAPI service not available for fetching sitemap label")
            return
        }

        do {
            let sitemaps = try await service.openHABSitemaps()

            // Find the sitemap matching our defaultSitemap name and get its label
            if let sitemap = sitemaps.first(where: { $0.name == defaultSitemap }) {
                defaultSitemapLabel = sitemap.label
                // swiftformat:disable:next redundantSelf
                logger.info("Found label '\(self.defaultSitemapLabel, privacy: .public)' for sitemap '\(self.defaultSitemap, privacy: .public)'")
            } else {
                // swiftformat:disable:next redundantSelf
                logger.warning("Could not find sitemap '\(self.defaultSitemap, privacy: .public)' in available sitemaps")
            }
        } catch {
            logger.warning("Failed to fetch sitemap label: \(error.localizedDescription, privacy: .public)")
            // Don't set error here as this is not critical - we can continue without the label
        }
    }

    private func discoverAndSelectSitemap() async {
        do {
            try await setupConnection()
            // setupConnection only proceeds on a connection of a known home.
            guard let service = openAPIService, let discoveringHome = homeId else {
                logger.error("Could not setup service for sitemap discovery")
                return
            }

            let sitemaps = try await service.openHABSitemaps()
            // A home switch while the list was on its way replaced the home: the list is the
            // previous home's, and choosing from it would make its sitemap the new home's.
            try Task.checkCancellation()
            guard homeId == discoveringHome else {
                logger.info("Home changed during sitemap discovery, ignoring the result")
                return
            }

            // Filter out _default sitemap if there are multiple sitemaps available
            let filteredSitemaps = sitemaps.count > 1 ? sitemaps.filter { $0.name != "_default" } : sitemaps

            guard let selected = filteredSitemaps.first else {
                logger.error("No sitemaps available")
                error = SitemapPageError.serviceUnavailable
                return
            }
            // Auto-select the only sitemap, or the first of several
            defaultSitemap = selected.name
            defaultSitemapLabel = selected.label
            logger.info("Auto-selected sitemap \(selected.name, privacy: .public) of \(filteredSitemaps.count, privacy: .public) available")

            // Save as default for future launches, unless the home has been switched meanwhile
            let sitemapToSave = selected.name
            await Preferences.shared.modifyActiveHome(ifStill: discoveringHome) { @Sendable homePreferences in
                homePreferences.defaultSitemap = sitemapToSave
            }
        } catch {
            // Don't mutate error state if this task was cancelled — a newer page-handling run
            // has already cleared self.error and started fresh; overwriting it here would
            // incorrectly block the new run's content from appearing.
            guard !Task.isCancelled else { return }
            logger.error("Failed to discover sitemaps: \(error.localizedDescription, privacy: .public)")
            self.error = error as? any LocalizedError ?? SitemapPageError.serviceUnavailable
        }
    }

    func handleActiveConnectionChange(_ activeConnection: ConnectionInfo?) {
        guard let activeConnection, !hasLeftHome else { return }

        logger.info("SitemapPageViewModel tracker connection \(activeConnection.configuration.publicLogDescription, privacy: .public)")

        guard belongsToCurrentHome(activeConnection) else {
            waitForCurrentHomeConnection(reason: "connection-of-other-home")
            return
        }
        // The home's connection arrived, possibly on the URL of the one it waited out, e.g.
        // after its credentials changed.
        if isWaitingForHomeConnection {
            Task {
                await handleActiveConnection(activeConnection)
            }
            return
        }

        // Skip if already on this connection — avoids restarting long-polling when the
        // NetworkTracker re-evaluates to the same connection. A connection to the same URL with
        // other credentials, e.g. after an edit, is another connection.
        let connectionDidChange = openHABRootUrl != activeConnection.configuration.url
            || serviceConfiguration.map { !$0.makesSameService(as: activeConnection.configuration) } ?? false
        let hasRunningPageTask = pageHandlingTask != nil && pageHandlingTask?.isCancelled == false
        let networkStatusDidChange = pageNetworkStatusChanged()
        guard connectionDidChange || (networkStatusDidChange && !hasRunningPageTask) else {
            return
        }

        Task {
            await handleActiveConnection(activeConnection)
        }
    }

    @discardableResult
    private func pageNetworkStatusChanged() -> Bool {
        logger.info("SitemapPageViewModel pageNetworkStatusChange")

        let currentStatus = MainActorNetworkTracker.shared.status

        // First run
        if !pageNetworkStatusAvailable {
            pageNetworkStatus = currentStatus
            pageNetworkStatusAvailable = true
            return false
        }

        if pageNetworkStatus == currentStatus {
            return false
        }
        pageNetworkStatus = currentStatus
        return true
    }

    private func handleActiveConnection(_ connection: ConnectionInfo) async {
        let newURL = connection.configuration.url
        // Credentials included: the same URL with others is another connection.
        let connectionDidChange = activeConnectionInfo.map { !$0.configuration.makesSameService(as: connection.configuration) } ?? true

        // Save the active connection information
        activeConnectionInfo = connection
        openHABRootUrl = newURL
        if connectionDidChange {
            serverProperties = nil
        }
        ssePreferred = true

        do {
            // Setup the OpenAPI service based on the new connection
            try useService(for: connection)
            await loadServerProperties()
            // Restart when connection changed, or when polling is currently inactive.
            let shouldRestart = connectionDidChange
                || pageHandlingTask == nil
                || pageHandlingTask?.isCancelled == true
            if shouldRestart {
                startPageHandling(forceRestart: true, reason: connectionDidChange ? "connection-changed" : "connection-recovered")
            }
        } catch {
            self.error = error as? any LocalizedError
        }
    }

    // swiftlint:disable:next async_without_await
    func selectSitemap() async {
        ssePreferred = true
        startPageHandling(forceRestart: true, reason: "select-sitemap")
    }

    private func makeSitemapService(for connection: ConnectionInfo) throws -> OpenAPIService {
        // Keep sitemap polling fresh after foreground transitions or long inactivity.
        // Long-term config disables URL cache and aligns with watchOS behavior.
        try OpenAPIService(
            connectionConfiguration: connection.configuration,
            serviceConfiguration: .longTerm
        )
    }
}
