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
    /// Active home's Real-time Sliders setting. Sliders read this while the thumb is moving.
    @Published private(set) var realTimeSliders = false
    @Published private(set) var trackerStatus: NetworkStatus = .stopped
    @Published var widgetUpdateVersions: [String: Int] = [:]
    @Published private(set) var rowInputs: [SitemapRowInput] = []
    @Published var navigationPath: [LinkedPageNavigation] = []
    private(set) var rowInputLayoutVersion = 0

    let networkTracker = MainActorNetworkTracker.shared
    /// Made only for a connection of the page's home. Commands queued while there was none are
    /// sent as soon as there is one.
    var openAPIService: OpenAPIService? {
        didSet {
            if openAPIService != nil {
                flushQueuedCommands()
            }
        }
    }

    private var activeConnectionInfo: ConnectionInfo?
    var serverProperties: OpenHABServerProperties?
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
    /// Set when the page's view disappeared, cleared when it appears again. A page off screen
    /// does not start loading on its own: started there, it kept loading in the background,
    /// alongside the page shown, when its view went away without disappearing a second time.
    private(set) var isOffScreen = false
    private var lastUIUpdateAt: Date = .distantPast
    private var coalescedLongPollUpdateCount = 0
    private var pendingLongPollPage: OpenHABPage?
    private var pendingLinkedPageNavigation: LinkedPageNavigation?
    private var longPollDebounceTask: Task<Void, Never>?
    private var foregroundObserverTask: Task<Void, Never>?
    private var preferencesObserverTask: Task<Void, Never>?
    private var rowInputRebuildTask: Task<Void, Never>?
    /// The current home, from the preferences stream; nil until it first reports. The sitemap is
    /// the home's, so only a connection made for it is used.
    private(set) var homeId: UUID?
    /// Whether page handling was put off because the home was not known yet.
    private(set) var isWaitingForHome = false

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
        isOffScreen = false
    }

    /// The page's view disappeared: it stops, and stays stopped until it appears again.
    func markDisappeared() {
        isOffScreen = true
        stopPageHandling()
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

    /// Takes the current home's preferences: its id, and for the root page its sitemap.
    /// Linked pages keep the sitemap their caller set, and stop when the home changes, since it
    /// is the previous home's.
    func applyHomePreferences(_ prefs: HomePreferences) {
        // Linked pages keep the sitemap the caller opened. They still show sliders,
        // so the preference is applied before the returns below.
        realTimeSliders = prefs.realTimeSliders
        let homeWasKnown = homeId != nil
        let homeDidChange = homeWasKnown && homeId != prefs.id
        homeId = prefs.id

        if isLinkedPage {
            if homeDidChange {
                stopPageHandling()
            } else if !homeWasKnown, isWaitingForHome {
                startPageHandling(forceRestart: true, reason: "home-known")
            }
            return
        }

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
        } else {
            guard !newSitemap.isEmpty, newSitemap != defaultSitemap else { return }
            defaultSitemap = newSitemap
        }
        startPageHandling(forceRestart: true, reason: homeDidChange ? "home-switched" : "settings-updated")
    }

    /// Whether `connection` was made for the current home. False while the home is not known
    /// yet: a page made during a home switch can't tell the new home's connection from the
    /// previous one's until the preferences stream reports, which it does right away.
    func belongsToCurrentHome(_ connection: ConnectionInfo) -> Bool {
        connection.isFor(home: homeId)
    }

    /// The active connection once it was made for the current home; before the home is known,
    /// any, which the caller then checks with `belongsToCurrentHome`.
    private func waitForCurrentHomeConnection() async -> ConnectionInfo? {
        if let homeId {
            await NetworkTracker.shared.waitForActiveConnection(for: homeId)
        } else {
            await NetworkTracker.shared.waitForActiveConnection()
        }
    }

    /// Stops loading while the active connection is for another home, as during a home
    /// switch, where the new home and its connection arrive one after the other. The page starts
    /// again when the other one arrives: the connection through `handleActiveConnectionChange`,
    /// the home through `applyHomePreferences`.
    private func waitForCurrentHomeConnection(reason: String) {
        logger.info("Waiting for a connection to the current home (reason: \(reason, privacy: .public))")
        isWaitingForHome = homeId == nil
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
        guard !isOffScreen else {
            logger.info("Not loading the page while it is off screen (reason: \(reason, privacy: .public))")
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

        // The run holds the page only while it handles a result, not while it waits for the next
        // one: a page whose view went away is freed, and its deinit cancels the run. A run that
        // held it throughout kept a page nobody showed loading in the background.
        pageHandlingTask = Task { [weak self] in
            defer { self?.finishPageHandling(runID) }
            guard let prepared = await self?.preparePageHandling(
                runID: runID,
                reason: reason,
                recreateService: recreateService
            ) else {
                return
            }
            var run = prepared.run
            do {
                for try await event in prepared.events {
                    guard let self, try await handlePageEvent(event, run: &run) else { return }
                }
            } catch {
                self?.endPageHandling(run, error: error)
            }
        }
    }

    private func finishPageHandling(_ runID: UUID) {
        guard activePageHandlingID == runID else { return }
        pageHandlingTask = nil
        activePageHandlingID = nil
    }

    private func endPageHandling(_ run: SitemapPageHandlingRun, error: any Error) {
        var diagnostics = run.diagnostics
        diagnostics.log(
            status: error is CancellationError ? "cancelled" : "failed",
            page: currentPage,
            rowCount: rowInputs.count,
            errorDescription: error.localizedDescription
        )
        handlePageHandlingError(error)
    }

    /// Everything a run does before it follows the page: the sitemap, the connection and the
    /// service. Nil when the run ends there.
    private func preparePageHandling(runID: UUID,
                                     reason: String,
                                     recreateService: Bool) async -> (events: AsyncThrowingStream<SitemapPageEvent, any Error>, run: SitemapPageHandlingRun)? {
        var run = SitemapPageHandlingRun(
            id: runID,
            diagnostics: SitemapInitialLoadMeasurement(
                reason: reason,
                isLinkedPage: isLinkedPage,
                hasCurrentPage: currentPage != nil,
                connectionWasReady: networkTracker.activeConnection != nil,
                pipelineStartedAt: Date()
            )
        )

        do {
            guard await ensureSitemapAvailableForHandling() else {
                run.diagnostics.log(
                    status: "failed",
                    page: currentPage,
                    rowCount: rowInputs.count,
                    errorDescription: "No sitemap available"
                )
                return nil
            }

            run.diagnostics.beginConnectionSelection()
            guard let activeConnection = await waitForConnectionForHandling() else {
                run.diagnostics.log(
                    status: "failed",
                    page: currentPage,
                    rowCount: rowInputs.count,
                    errorDescription: "No active connection"
                )
                return nil
            }
            guard belongsToCurrentHome(activeConnection) else {
                run.diagnostics.log(
                    status: "failed",
                    page: currentPage,
                    rowCount: rowInputs.count,
                    errorDescription: "Active connection belongs to another home"
                )
                waitForCurrentHomeConnection(reason: reason)
                return nil
            }

            run.diagnostics.beginServiceSetup(connection: activeConnection.configuration)
            try setupServiceIfNeeded(activeConnection: activeConnection, forceRecreate: recreateService)
            if serverProperties == nil {
                serverProperties = try? await openAPIService?.getRoot()
            }
            // A home switch while this run waited replaced the sitemap name and cancelled the
            // run: going on would ask this run's server, the previous home's, for the new name.
            try Task.checkCancellation()

            if defaultSitemapLabel.isEmpty {
                run.diagnostics.beginLabelFetch()
                await fetchSitemapLabel()
                try Task.checkCancellation()
            }

            guard let service = openAPIService else {
                run.diagnostics.log(
                    status: "failed",
                    page: currentPage,
                    rowCount: rowInputs.count,
                    errorDescription: "Sitemap service unavailable"
                )
                return nil
            }

            run.diagnostics.beginInitialRequest()
            let events = SitemapPageLoader.stream(
                sitemapName: defaultSitemap,
                pageId: pageId,
                service: service,
                shouldRetry: shouldRetryLongPolling
            ) { _, requestMs, willRetry in
                Task { @MainActor in
                    SitemapDiagnostics.logLongPoll(
                        requestMs: requestMs,
                        returnedPage: false,
                        status: willRetry ? "retry" : "failed",
                        responseGapMs: nil
                    )
                }
            }
            return (events, run)
        } catch {
            endPageHandling(run, error: error)
            return nil
        }
    }

    /// Shows one result of the page. False when the run ends with it: the run is stale, or SSE
    /// takes over.
    private func handlePageEvent(_ event: SitemapPageEvent, run: inout SitemapPageHandlingRun) async throws -> Bool {
        try Task.checkCancellation()
        let runID = run.id
        guard activePageHandlingID == runID else {
            logger.info("Ignoring stale page result for run \(runID.uuidString, privacy: .public)")
            return false
        }

        let responseAt = Date()

        switch event {
        case let .initialFetch(page):
            isLoading = false
            isUpdating = false
            run.diagnostics.beginUIPreparation()
            if let page {
                await updateUI(with: page, origin: .initialPoll)
                // The page may have stopped or restarted while its rows were built.
                try Task.checkCancellation()
                guard activePageHandlingID == runID else { return false }
            }
            run.diagnostics.log(
                status: page == nil ? "empty" : "success",
                page: page,
                rowCount: rowInputs.count
            )
            if shouldUseSSE() {
                logger.info("Using SSE for sitemap updates")
                let ssePageId = currentPage?.pageId.isEmpty == false ? currentPage!.pageId : defaultSitemap
                await startSSE(sitemap: defaultSitemap, pageId: ssePageId)
                return false // SSE takes over; stream task cancelled via onTermination
            }
            logger.info("Using long polling for sitemap updates")
        case let .longPoll(page, requestMs):
            let responseGapMs = run.lastResponseAt.map { Int((responseAt.timeIntervalSince($0) * 1000).rounded()) }
            SitemapDiagnostics.logLongPoll(
                requestMs: requestMs,
                returnedPage: true,
                status: "success",
                responseGapMs: responseGapMs
            )
            scheduleLongPollUIUpdate(page: page, runID: runID)
        }

        run.lastResponseAt = responseAt
        return true
    }

    private func ensureSitemapAvailableForHandling() async -> Bool {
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
            if activeConnectionInfo?.configuration != activeConnection.configuration {
                // The connection changed while the page was off screen: the service and the
                // server's properties are the previous connection's.
                openAPIService = nil
                serverProperties = nil
            }
            activeConnectionInfo = activeConnection
            openHABRootUrl = activeConnection.configuration.url
            return activeConnection
        }
        activeConnectionInfo = nil

        guard let activeConnection = await waitForCurrentHomeConnection() else {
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

    private func setupServiceIfNeeded(activeConnection: ConnectionInfo, forceRecreate: Bool = false) throws {
        if forceRecreate || openAPIService == nil {
            openAPIService = try makeSitemapService(for: activeConnection)
            if forceRecreate {
                logger.info("Recreated OpenAPIService for fresh sitemap polling")
            }
        }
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
        guard let activeConnection = await waitForCurrentHomeConnection() else {
            throw SitemapPageError.noActiveConnection
        }
        // Another home's server would discover, and save, a sitemap of the wrong home.
        guard belongsToCurrentHome(activeConnection) else {
            throw SitemapPageError.noActiveConnection
        }

        activeConnectionInfo = activeConnection
        openAPIService = try makeSitemapService(for: activeConnection)
        serverProperties = try? await openAPIService?.getRoot()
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
            guard let service = openAPIService else {
                logger.error("Could not setup service for sitemap discovery")
                return
            }

            let sitemaps = try await service.openHABSitemaps()

            // Filter out _default sitemap if there are multiple sitemaps available
            let filteredSitemaps = sitemaps.count > 1 ? sitemaps.filter { $0.name != "_default" } : sitemaps

            switch filteredSitemaps.count {
            case 1:
                // Auto-select the only available sitemap
                defaultSitemap = filteredSitemaps[0].name
                defaultSitemapLabel = filteredSitemaps[0].label
                // swiftformat:disable:next redundantSelf
                logger.info("Auto-selected single sitemap: \(self.defaultSitemap, privacy: .public)")

                // Save as default for future launches
                let sitemapToSave1 = defaultSitemap
                await Preferences.shared.modifyActiveHome { @Sendable homePreferences in
                    homePreferences.defaultSitemap = sitemapToSave1
                }
            case 2...:
                // Multiple sitemaps available - select the first one
                defaultSitemap = filteredSitemaps[0].name
                defaultSitemapLabel = filteredSitemaps[0].label
                // swiftformat:disable:next redundantSelf
                logger.info("Auto-selected first sitemap from \(filteredSitemaps.count, privacy: .public) available: \(self.defaultSitemap, privacy: .public)")

                // Save as default for future launches
                let sitemapToSave2 = defaultSitemap
                await Preferences.shared.modifyActiveHome { @Sendable homePreferences in
                    homePreferences.defaultSitemap = sitemapToSave2
                }
            default:
                logger.error("No sitemaps available")
                error = SitemapPageError.serviceUnavailable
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
        guard let activeConnection else { return }

        logger.info("SitemapPageViewModel tracker connection \(activeConnection.configuration.publicLogDescription, privacy: .public)")

        guard belongsToCurrentHome(activeConnection) else {
            waitForCurrentHomeConnection(reason: "connection-of-other-home")
            return
        }
        guard !isOffScreen else {
            // No request for a page nobody sees: its run takes the connection when it appears again.
            logger.info("Page off screen, not switching it to the new connection yet")
            return
        }

        // Skip if already connected to this URL — avoids restarting long-polling
        // when the NetworkTracker re-evaluates to the same connection
        let connectionDidChange = openHABRootUrl != activeConnection.configuration.url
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
        let previousURL = activeConnectionInfo?.configuration.url
        let newURL = connection.configuration.url
        let connectionDidChange = previousURL != newURL

        // Save the active connection information
        activeConnectionInfo = connection
        openHABRootUrl = newURL
        if connectionDidChange {
            serverProperties = nil
        }
        ssePreferred = true

        do {
            // Setup the OpenAPI service based on the new connection
            openAPIService = try makeSitemapService(for: connection)
            serverProperties = try? await openAPIService?.getRoot()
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

/// Whether long polling tries again after `error`. Outside the view model, so that the page
/// stream doesn't hold the page.
private func shouldRetryLongPolling(after error: any Error) -> Bool {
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
