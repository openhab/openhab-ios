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

import CommonUI
import Foundation
import OpenHABCore
import os.log
import SwiftUI

/// The active home and its connections, credentials included, as the iPhone sent them.
struct HomeConnections: Equatable {
    let id: UUID?
    let servers: Set<ConnectionConfiguration>?
    let local: ConnectionConfiguration?
    let remote: ConnectionConfiguration?

    init(home: HomePreferences?, local: ConnectionConfiguration?, remote: ConnectionConfiguration?) {
        id = home?.id
        servers = home?.serverConnections
        self.local = local
        self.remote = remote
    }

    @MainActor
    init(_ settings: AppSettings) {
        self.init(home: settings.activeHome, local: settings.localConnectionConfig, remote: settings.remoteConnectionConfig)
    }
}

/// The watch sitemap and the home it is of.
private struct SitemapOfHome: Equatable {
    let sitemap: String
    let home: HomeConnections
}

@MainActor
@Observable
final class UserData {
    static let shared = UserData()

    var widgets: [OpenHABWidget] = [] {
        didSet { refreshVisibleWidgets() }
    }

    /// The widgets the page shows, after hiding the invisible ones.
    private(set) var visibleWidgets: [OpenHABWidget] = []
    /// The title the page shows. Kept apart from `openHABSitemapPage`, whose title changes in place.
    private(set) var pageTitle: String?
    var showAlert = false
    var errorDescription = ""
    var showCertificateAlert = false
    var certificateErrorDescription = ""
    var isLoadingSitemap = false

    // Cache last successful widgets to prevent empty state during reconnections
    private var cachedWidgets: [OpenHABWidget] = []
    private var currentlyLoadingSitemap: String?
    /// The home the running page handling is for, and its connections; nil when it started
    /// before the iPhone had sent a home.
    private var pageHandlingHomeId: UUID?
    private var pageHandlingServers: Set<ConnectionConfiguration>?
    /// The home the page on screen came from, and its connections. Its controls send commands
    /// to those connections only, and only while that home is active: during a home switch the
    /// previous home's page stays on screen until the next one's arrives.
    private(set) var shownPageHomeId: UUID?
    private var shownPageServers: Set<ConnectionConfiguration>?
    /// Page ID of a linked page, `nil` for the root page.
    private var linkedPageId: String?
    /// The home of the page a linked page was opened from. The linked page is a page of that
    /// home's sitemap: it only ever loads while that home is active.
    private var linkedPageHomeId: UUID?
    /// The sitemap of the page a linked page was opened from: its page id is only valid there,
    /// even if another watch sitemap is selected meanwhile.
    private var linkedPageSitemap: String?
    /// The sitemap of the page on screen, which links on it are pages of.
    private(set) var shownPageSitemap: String?
    private var lastObservedConnectionURL: String?
    /// Incremented each time a new pageHandlingTask is created. The task captures its own
    /// generation at creation time and only clears shared state when the generation still matches,
    /// preventing a completing old task from wiping out a newly started task for the same sitemap.
    private var taskGeneration = 0
    /// Set while the page is off screen or the app is in the background. Page handling stays
    /// stopped then, so only the visible page follows the server, and only in the foreground.
    private var isPaused = false

    // @ObservationIgnored prevents the @Observable macro from generating @MainActor-isolated
    // backing storage, keeping these as plain stored properties that deinit can cancel.
    @ObservationIgnored private nonisolated(unsafe) var pageHandlingTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var networkObservationTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var haveContextObservationTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var sitemapObservationTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var connectionConfigObservationTask: Task<Void, Never>?
    @ObservationIgnored private let sitemapEventStream = SitemapEventStream()
    @ObservationIgnored private var eventsDuringReload = SitemapEventReplayLog()
    // nonisolated(unsafe): [any NSObjectProtocol] is not Sendable; without this the compiler
    // rejects the deinit removeObserver call, yet also warns that the annotation has no effect —
    // a known Swift diagnostics contradiction; the annotation IS required for deinit access.
    @ObservationIgnored private nonisolated(unsafe) var notificationObservers: [any NSObjectProtocol] = []
    var isPolling = false

    var openHABSitemapPage: OpenHABPage? {
        didSet { showTitle(openHABSitemapPage?.title) }
    }

    var currentClientDelegate: HTTPClientDelegate?

    init(preview: Bool = false) {
        #if DEBUG
        if preview {
            let data = PreviewConstants.sitemapJson
            do {
                let sitemapPage = try data.decoded(as: Components.Schemas.PageDTO.self)
                openHABSitemapPage = OpenHABPage(sitemapPage)
                widgets = openHABSitemapPage?.widgets ?? []
                decorateWidgetsWithSendCommand(widgets)
                // Property observers don't run in an initializer.
                refreshVisibleWidgets()
                showTitle(openHABSitemapPage?.title)
            } catch {
                Logger.userData.error("Should not throw \(error.localizedDescription)")
            }
        }
        #endif
    }

    /// Initializes UserData for a linked page navigation, from a page of `sitemap` of the home `homeId`.
    init(linkedPage: OpenHABPage, homeId: UUID?, sitemap: String?) {
        // Use the pageId directly from the linkedPage object
        let extractedPageId = linkedPage.pageId
        linkedPageId = extractedPageId
        linkedPageHomeId = homeId
        linkedPageSitemap = sitemap

        Logger.userData.info("Initializing UserData for linked page: '\(linkedPage.title)' with pageId: '\(extractedPageId)', link: '\(linkedPage.link)'")

        setupNotificationObservers()
        observeHomeOfLinkedPage()

        // Assign to pageHandlingTask so pausePageHandling() can cancel this setup task
        // before it runs if the view disappears while it is still queued on the main actor
        // (e.g. rapid navigation). Without this, pausePageHandling() finds pageHandlingTask == nil,
        // cancels nothing, and the task later starts an uncancellable long-poll that leaks the
        // UserData instance via a retain cycle.
        pageHandlingTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            let sitemapName = pageSitemap
            guard !sitemapName.isEmpty else {
                Logger.userData.error("Cannot load linked page: no sitemap configured")
                errorDescription = "No sitemap configured"
                showAlert = true
                return
            }
            Logger.userData.info("Starting page handling for sitemap: \(sitemapName), pageId: \(extractedPageId)")
            // Clear pageHandlingTask before calling startPageHandling so it sees nil and
            // takes the clean "no running task" path rather than cancelling itself.
            pageHandlingTask = nil
            startPageHandling(sitemapName: sitemapName, pageId: extractedPageId, force: true)
        }
    }

    init() {
        setupNotificationObservers()
        observeHaveReceivedAppContext()
        observeSitemapForWatch()
        observeConnectionConfigs()

        networkObservationTask = Task { [weak self] in
            // Obtain the stream without capturing self, so self is not held across suspensions.
            // stateStream() is now a pure AsyncStream (no Combine). The loop re-runs on every
            // NetworkState change, not only when activeConnection changes, but handleConnectionEvent
            // no-ops on an unchanged URL so behavior is correct.
            let stream = await NetworkTracker.shared.stateStream()
            for await state in stream {
                guard let self else { break }
                handleConnectionEvent(state.activeConnection)
            }
        }
    }

    /// Updates the network when the iPhone's application context has arrived: at launch when it
    /// already has, and on each later change to true.
    private func observeHaveReceivedAppContext(settings: AppSettings = .shared) {
        haveContextObservationTask = Task { @MainActor [weak self] in
            for await haveContext in AsyncStream.observing({ settings.haveReceivedAppContext }) where haveContext {
                await self?.updateNetwork()
            }
        }
    }

    /// Sets up notification observers for certificate validation and changes
    private func setupNotificationObservers() {
        let evaluateServerTrust = NotificationCenter.default.addObserver(
            forName: .evaluateServerTrust,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let summary = notification.userInfo?["summary"] as? String,
                  let domain = notification.userInfo?["domain"] as? String,
                  let delegate = notification.object as? HTTPClientDelegate else { return }
            DispatchQueue.main.async {
                self.certificateErrorDescription = String(format: String(localized: "ssl_certificate_invalid", comment: ""), summary, domain)
                self.currentClientDelegate = delegate
                self.showCertificateAlert = true
            }
        }

        let evaluateCertificateMismatch = NotificationCenter.default.addObserver(
            forName: .evaluateCertificateMismatch,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let summary = notification.userInfo?["summary"] as? String,
                  let domain = notification.userInfo?["domain"] as? String,
                  let delegate = notification.object as? HTTPClientDelegate else { return }
            DispatchQueue.main.async {
                self.certificateErrorDescription = String(format: String(localized: "ssl_certificate_no_match", comment: ""), summary, domain)
                self.currentClientDelegate = delegate
                self.showCertificateAlert = true
            }
        }

        let acceptedCertificatesChanged = NotificationCenter.default.addObserver(
            forName: .acceptedServerCertificatesChanged,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in
                await NetworkTracker.shared.restartTracking()
            }
        }

        notificationObservers = [evaluateServerTrust, evaluateCertificateMismatch, acceptedCertificatesChanged]
    }

    /// Handles a single connection-change event. Called once per value emitted by the network stream;
    /// returns immediately so the task loop can release self between events.
    private func handleConnectionEvent(_ activeConnection: ConnectionInfo?) {
        guard let activeConnection else {
            if let lastObservedConnectionURL {
                Logger.userData.info("Network connection became unavailable (previous: \(lastObservedConnectionURL, privacy: .public))")
                self.lastObservedConnectionURL = nil
            } else {
                Logger.userData.debug("Network connection stream emitted nil (no active connection)")
            }
            return
        }

        if lastObservedConnectionURL != activeConnection.configuration.url {
            if let previousConnectionURL = lastObservedConnectionURL {
                Logger.userData.info("Network connection changed: \(previousConnectionURL, privacy: .public) -> \(activeConnection.configuration.url, privacy: .public)")
            } else {
                Logger.userData.info("Network connection became available: \(activeConnection.configuration.url, privacy: .public)")
            }
            lastObservedConnectionURL = activeConnection.configuration.url
        } else {
            Logger.userData.debug("Network connection still active: \(activeConnection.configuration.url, privacy: .public)")
        }

        if !AppSettings.shared.haveReceivedAppContext {
            AppMessageService.singleton.requestApplicationContext()
            errorDescription = String(localized: "settings_not_received", comment: "")
            showAlert = true
            return
        }

        AppSettings.shared.openHABRootUrl = activeConnection.configuration.url
        AppSettings.shared.openHABVersion = activeConnection.version

        let sitemapName = AppSettings.shared.sitemapForWatch
        if !sitemapName.isEmpty {
            if let task = pageHandlingTask, !task.isCancelled {
                if currentlyLoadingSitemap == sitemapName,
                   pageHandlingServers?.contains(activeConnection.configuration) == false {
                    // Two homes can name their watch sitemaps alike: the page is still the previous home's.
                    Logger.userData.debug("Page handling task is for another home, forcing reload: \(sitemapName)")
                    startPageHandling(sitemapName: sitemapName, force: true)
                } else if currentlyLoadingSitemap == sitemapName {
                    Logger.userData.debug("Page handling task already running for correct sitemap: \(sitemapName)")
                } else {
                    Logger.userData.debug("Page handling task for wrong sitemap, forcing reload: \(sitemapName)")
                    startPageHandling(sitemapName: sitemapName, force: true)
                }
            } else {
                Logger.userData.debug("Starting page handling for sitemap: \(sitemapName) after network became available")
                startPageHandling(sitemapName: sitemapName, force: false)
            }
        }
    }

    func updateNetwork() async {
        // The home the iPhone has sent knows about demo mode and a disabled remote connection
        guard let home = AppSettings.shared.activeHome else {
            Logger.userData.warning("No home received from the iPhone yet")
            return
        }
        await NetworkTracker.shared.startTracking(for: home)
    }

    func startPageHandling(sitemapName: String, pageId: String = "", force: Bool = false) {
        Logger.userData.debug("startPageHandling called - sitemap: \(sitemapName), pageId: \(pageId), force: \(force)")
        guard !isPaused else {
            Logger.userData.debug("Page handling is paused, starting when the page is visible again")
            return
        }

        // Handle concurrent loads based on force parameter
        if let task = pageHandlingTask, !task.isCancelled {
            if currentlyLoadingSitemap == sitemapName {
                if force {
                    Logger.userData.debug("Cancelling existing task for same sitemap (force=true)")
                    task.cancel()
                } else {
                    Logger.userData.debug("Same sitemap already loading and force=false, skipping")
                    return
                }
            } else {
                Logger.userData.debug("Cancelling existing task for different sitemap")
                task.cancel()
            }
        }
        // The sitemap is the active home's: every request of this task goes to its connections.
        let home = AppSettings.shared.activeHome
        let servers = home?.serverConnections
        guard prepareForPage(of: home) else { return }
        currentlyLoadingSitemap = sitemapName
        pageHandlingHomeId = home?.id
        pageHandlingServers = servers
        taskGeneration += 1
        let capturedGeneration = taskGeneration

        pageHandlingTask = Task {
            defer {
                // Use the captured generation rather than sitemap name: a force-refresh of the same
                // sitemap would set currentlyLoadingSitemap to the same string, so the name check
                // would incorrectly clear the new task's slot when the old task finishes.
                if taskGeneration == capturedGeneration {
                    Logger.userData.debug("Clearing page handling task for: \(sitemapName)")
                    pageHandlingTask = nil
                    currentlyLoadingSitemap = nil
                }
            }

            do {
                isLoadingSitemap = true

                // Always ensure tracking is running before waiting.
                // startTracking is idempotent for unchanged active configurations.
                await updateNetwork()

                // The sitemap is the active home's: right after a home switch the connection
                // can still be to the previous home's server, which doesn't know it.
                var connectionInfo = await waitForActiveHomeConnection(servers)
                // A cancelled wait returns nil too: a task replaced, e.g. by a home switch, must
                // neither retry nor report a timeout over the next home's page.
                try Task.checkCancellation()

                if connectionInfo == nil {
                    Logger.userData.warning("No connection to the active home after 20 s; restarting network tracking once and retrying")
                    await updateNetwork()
                    connectionInfo = await waitForActiveHomeConnection(servers)
                    try Task.checkCancellation()
                }

                guard let connectionInfo else {
                    Logger.userData.error("No active connection available after timeout")
                    errorDescription = String(localized: "settings_not_received", comment: "")
                    showAlert = true
                    isLoadingSitemap = false
                    return
                }

                Logger.userData.debug("Using connection: \(connectionInfo.configuration.url)")
                let service = try OpenAPIService(
                    connectionConfiguration: connectionInfo.configuration,
                    serviceConfiguration: .longTerm
                )

                if SitemapUpdatePolicy.usesEvents(serverVersion: connectionInfo.version) {
                    let page = try await service.pollDataForPage(sitemapname: sitemapName, pageId: pageId, longPolling: false)
                    try Task.checkCancellation()
                    isLoadingSitemap = false
                    if let page {
                        show(page)
                    }
                    let eventPageId = [page?.pageId, pageId].compactMap(\.self).first { !$0.isEmpty } ?? sitemapName
                    guard await !followEvents(
                        sitemapName: sitemapName,
                        pageId: eventPageId,
                        connectionInfo: connectionInfo,
                        servers: servers
                    ) else {
                        return
                    }
                    Logger.userData.info("Sitemap events unavailable for \(sitemapName), falling back to long polling")
                }

                Logger.userData.debug("Starting long polling for sitemap: \(sitemapName)")
                for try await event in SitemapPageLoader.stream(
                    sitemapName: sitemapName,
                    pageId: pageId,
                    service: service
                ) {
                    try Task.checkCancellation()
                    // Always clear loading state on the first event, even if the server
                    // returned no page data on the initial fetch.
                    isLoadingSitemap = false
                    let page: OpenHABPage? = switch event {
                    case let .initialFetch(page): page
                    case let .longPoll(page, _): page
                    }
                    guard let page else { continue }
                    show(page)
                }
            } catch is CancellationError {
                return
            } catch {
                // A replaced task's request can fail with another error once cancelled.
                guard !Task.isCancelled else { return }
                Logger.userData.error("Page handling failed for sitemap '\(sitemapName)': \(error.localizedDescription)")

                // Use cached widgets if available instead of clearing completely
                if cachedWidgets.isEmpty {
                    Logger.userData.warning("No cached widgets available, showing empty state")
                    widgets = []
                } else {
                    widgets = cachedWidgets
                    Logger.userData.info("Using \(self.cachedWidgets.count) cached widgets during connection failure")
                }
                errorDescription = error.localizedDescription
                showAlert = true
                isLoadingSitemap = false
                // Note: NetworkTracker will automatically handle failover to remote if local fails
            }
        }
    }

    /// The active connection as soon as it is one of the home's `servers`, or nil after the
    /// timeout. Before the iPhone has sent a home, `servers` is nil and any connection counts.
    private func waitForActiveHomeConnection(_ servers: Set<ConnectionConfiguration>?, timeoutSeconds: Double = 20) async -> ConnectionInfo? {
        await withTaskGroup(of: ConnectionInfo?.self) { group in
            group.addTask { await NetworkTracker.shared.waitForActiveConnection(toAnyOf: servers) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    /// Follows the page again after `pausePageHandling()`, starting from a fresh snapshot of it.
    /// Does nothing unless paused, which includes the page's first appearance.
    func resumePageHandling() {
        guard isPaused else { return }
        isPaused = false
        let sitemapName = pageSitemap
        guard !sitemapName.isEmpty else { return }
        startPageHandling(sitemapName: sitemapName, pageId: linkedPageId ?? "", force: true)
    }

    /// Stops following the page, including its event stream and pending reloads, while the page
    /// is off screen, e.g. under a pushed page or another tab, or the app is in the background.
    func pausePageHandling() {
        isPaused = true
        pageHandlingTask?.cancel()
        pageHandlingTask = nil
        isPolling = false
        isLoadingSitemap = false
    }

    /// Sends a command of a control on a page of the home `pageHomeId`, over its `pageServers`.
    func sendCommand(_ item: OpenHABItem?,
                     command: String?,
                     pageHomeId: UUID?,
                     pageServers: Set<ConnectionConfiguration>?) async {
        guard let item, let command else { return }
        let sitemapName = shownPageSitemap ?? pageSitemap
        let pageId = openHABSitemapPage?.pageId ?? ""
        let sourcePrefix = (!sitemapName.isEmpty && !pageId.isEmpty) ? "org.openhab.ui.basic$\(sitemapName):\(pageId)" : nil
        // An item of the same name in another home is another item.
        let activeHome = AppSettings.shared.activeHome
        guard pageHomeId == activeHome?.id, pageServers == activeHome?.serverConnections else {
            Logger.userData.info("Not sending '\(command)' to '\(item.name)': its page is of a home that is no longer active")
            return
        }
        do {
            try await NetworkTracker.shared.send(
                to: item,
                command: command,
                sourcePrefix: sourcePrefix,
                deviceId: AppSettings.deviceId,
                onAnyOf: pageServers
            )
        } catch {
            Logger.userData.error("Failed to send command '\(command)' to '\(item.name)': \(error.localizedDescription)")
        }
    }

    // swiftlint:disable:next async_without_await
    func refreshUrl(force: Bool = false) async {
        guard AppSettings.shared.haveReceivedAppContext, !pageSitemap.isEmpty else { return }

        showAlert = false
        startPageHandling(sitemapName: pageSitemap, pageId: linkedPageId ?? "", force: force)
    }

    /// Updates existing widget instances instead of replacing them to preserve @ObservedObject references
    private func updateWidgets(with newWidgets: [OpenHABWidget]) {
        let existingWidgetsMap = Dictionary(uniqueKeysWithValues: widgets.map { ($0.widgetId, $0) })

        // Check if the widget list structure changed (count, order, or IDs)
        let structureChanged = widgets.count != newWidgets.count
            || !zip(widgets, newWidgets).allSatisfy { $0.widgetId == $1.widgetId }
        var visibilityChanged = false

        for newWidget in newWidgets {
            if let existingWidget = existingWidgetsMap[newWidget.widgetId] {
                // Update existing widget's properties in place — this triggers
                // per-row re-renders via @ObservedObject without rebuilding the list
                existingWidget.label = newWidget.label
                existingWidget.type = newWidget.type
                existingWidget.icon = newWidget.icon
                existingWidget.state = newWidget.state
                existingWidget.text = newWidget.text
                existingWidget.inputHint = newWidget.inputHint
                existingWidget.encoding = newWidget.encoding
                existingWidget.isLeaf = newWidget.isLeaf
                existingWidget.item = newWidget.item
                existingWidget.iconColor = newWidget.iconColor
                existingWidget.labelcolor = newWidget.labelcolor
                existingWidget.valuecolor = newWidget.valuecolor
                existingWidget.url = newWidget.url
                existingWidget.period = newWidget.period
                existingWidget.service = newWidget.service
                existingWidget.legend = newWidget.legend
                existingWidget.refresh = newWidget.refresh
                existingWidget.height = newWidget.height
                existingWidget.forceAsItem = newWidget.forceAsItem
                existingWidget.minValue = newWidget.minValue
                existingWidget.maxValue = newWidget.maxValue
                existingWidget.step = newWidget.step
                existingWidget.pattern = newWidget.pattern
                existingWidget.unit = newWidget.unit
                existingWidget.switchSupport = newWidget.switchSupport
                existingWidget.mappings = newWidget.mappings
                // Keep the widgets on screen as the children, so an event applied through the
                // parent reaches them.
                existingWidget.widgets = newWidget.widgets.map { existingWidgetsMap[$0.widgetId] ?? $0 }
                existingWidget.linkedPage = newWidget.linkedPage
                visibilityChanged = visibilityChanged || existingWidget.visibility != newWidget.visibility
                existingWidget.visibility = newWidget.visibility
                existingWidget.staticIcon = newWidget.staticIcon
                existingWidget.labelSource = newWidget.labelSource
                existingWidget.releaseOnly = newWidget.releaseOnly
                existingWidget.row = newWidget.row
                existingWidget.column = newWidget.column
                existingWidget.releaseCommand = newWidget.releaseCommand
                existingWidget.command = newWidget.command
                existingWidget.stateless = newWidget.stateless
                existingWidget.yAxisDecimalPattern = newWidget.yAxisDecimalPattern
            }
        }

        // Wire sendCommand closures directly to UserData rather than copying
        // from the page's decorated widgets. The page object is a local variable
        // that gets deallocated after each poll cycle (when the title doesn't
        // change), which kills the [weak page] closures set by
        // decorateWithSendCommand. By capturing [weak self] (UserData) instead,
        // the closures remain alive for the lifetime of the view hierarchy.
        let allWidgets = structureChanged
            ? newWidgets.map { existingWidgetsMap[$0.widgetId] ?? $0 }
            : widgets
        decorateWidgetsWithSendCommand(allWidgets)

        // Only reassign the array when the list structure actually changed
        // (widgets added, removed, or reordered). This avoids a full
        // ScrollView rebuild that resets the scroll position.
        if structureChanged {
            widgets = allWidgets
        } else if visibilityChanged {
            refreshVisibleWidgets()
        }
    }

    /// Sets sendCommand closures on widgets that go directly to UserData,
    /// bypassing the OpenHABPage closure chain and its weak-reference lifetime issues.
    /// Each closure carries the home of the page the widget is on, taken now: a command queued
    /// while the next home's page is installed is still checked against the widget's own home.
    private func decorateWidgetsWithSendCommand(_ widgets: [OpenHABWidget]) {
        let pageHomeId = shownPageHomeId
        let pageServers = shownPageServers
        for widget in widgets {
            widget.sendCommand = { [weak self] item, command in
                Task { await self?.sendCommand(item, command: command, pageHomeId: pageHomeId, pageServers: pageServers) }
            }
        }
    }

    deinit {
        // pageHandlingTask strongly captures self, creating a retain cycle that keeps self alive
        // until the task finishes. For linked-page instances the cycle is broken by pausePageHandling()
        // (called from .onDisappear), which cancels the task and nils pageHandlingTask; by the time
        // deinit runs, the task has already completed and pageHandlingTask is nil. The cancel() call
        // here is therefore a no-op in the normal path but harmless as a safety net.
        pageHandlingTask?.cancel()
        networkObservationTask?.cancel()
        haveContextObservationTask?.cancel()
        sitemapObservationTask?.cancel()
        connectionConfigObservationTask?.cancel()
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }
}

// MARK: - Following the page

private extension UserData {
    /// The sitemap this page loads: a linked page's is the one it was opened from, the root
    /// page's the selected watch sitemap.
    var pageSitemap: String {
        linkedPageSitemap ?? AppSettings.shared.sitemapForWatch
    }

    /// Follows the page through the server's sitemap events until the task is cancelled. Returns
    /// `false` when the events aren't available, so the caller falls back to long polling.
    func followEvents(sitemapName: String,
                      pageId: String,
                      connectionInfo: ConnectionInfo,
                      servers: Set<ConnectionConfiguration>?) async -> Bool {
        await sitemapEventStream.startMonitoringNetworkIfNeeded(initialConnection: connectionInfo)
        // Only the home's servers know the sitemap: the stream doesn't follow a switch to another home's.
        let stream = await sitemapEventStream.stream(
            sitemap: sitemapName,
            pageId: pageId,
            servers: servers
        )
        var hasConnected = false
        var reloadTask: Task<Void, Never>?
        defer { reloadTask?.cancel() }
        // Reloads alongside the events, retrying until it succeeds, so a failed reload doesn't
        // leave missed changes on screen. A newer reload replaces a pending one.
        func reload() {
            reloadTask?.cancel()
            reloadTask = Task { await self.reloadPageUntilShown(sitemapName: sitemapName, pageId: pageId, servers: servers) }
        }

        for await output in stream {
            switch output {
            case .connected:
                Logger.userData.debug("Sitemap events connected for \(sitemapName)/\(pageId)")
                hasConnected = true
                // Fetch the page again: it catches what changed before the subscription existed,
                // or while the stream was down.
                reload()
            case let .disconnected(error):
                Logger.userData.warning("Sitemap events disconnected: \(error?.localizedDescription ?? "nil")")
                guard SitemapUpdatePolicy.shouldFallBackToLongPolling(after: error, hasConnected: hasConnected) else { continue }
                await sitemapEventStream.stop()
                return false
            case let .event(message):
                if needsPageReload(after: message, sitemapName: sitemapName) {
                    reload()
                }
            }
        }
        return true
    }

    /// Handles a sitemap event. Returns whether the page has to be fetched again.
    func needsPageReload(after message: SitemapEventMessage, sitemapName: String) -> Bool {
        switch message {
        case .alive:
            return false
        case .sitemapChanged:
            Logger.userData.info("Sitemap \(sitemapName) changed, reloading page")
            return true
        case let .widget(event):
            guard apply(event) else { return false }
            Logger.userData.info("Widget \(event.widgetId ?? "") needs the page reloaded")
            return true
        case let .unknown(raw):
            Logger.userData.debug("Unknown sitemap event: \(raw)")
            return false
        }
    }

    /// Applies a widget event to the widgets on screen, and keeps it for reloads in flight.
    /// Returns whether the page has to be fetched again.
    func apply(_ event: OpenHABSitemapWidgetEvent) -> Bool {
        eventsDuringReload.record(event)
        return applyToScreen(event)
    }

    func applyToScreen(_ event: OpenHABSitemapWidgetEvent) -> Bool {
        if let page = openHABSitemapPage, event.widgetId == page.pageId, let label = event.label {
            page.title = label
            showTitle(label)
            return false
        }
        let result = widgets.apply(event: event)
        if result == .applied, event.visibility != nil {
            refreshVisibleWidgets()
        }
        return SitemapUpdatePolicy.needsPageReload(after: result)
    }

    /// Fetches the page again until it is shown or the task is cancelled.
    func reloadPageUntilShown(sitemapName: String, pageId: String, servers: Set<ConnectionConfiguration>?) async {
        var failedAttempts = 0
        while !Task.isCancelled {
            guard await !reloadPage(sitemapName: sitemapName, pageId: pageId, servers: servers) else { return }
            failedAttempts += 1
            try? await Task.sleep(for: SitemapUpdatePolicy.reloadRetryDelay(afterFailedAttempts: failedAttempts))
        }
    }

    /// Fetches the page again over the active connection, once it is one of the home's
    /// `servers`, and shows it with the events that arrived meanwhile applied on top. Returns
    /// whether it was shown. During a home switch the tracker can already be on the next home's
    /// server, which doesn't know this sitemap.
    func reloadPage(sitemapName: String, pageId: String, servers: Set<ConnectionConfiguration>?) async -> Bool {
        let reload = eventsDuringReload.beginReload()
        let page: OpenHABPage?
        do {
            page = try await NetworkTracker.shared.pollDataForPage(sitemapname: sitemapName, pageId: pageId, onAnyOf: servers)
        } catch {
            eventsDuringReload.endReload(reload)
            if !(error is CancellationError) {
                Logger.userData.warning("Reloading page \(sitemapName)/\(pageId) failed: \(error.localizedDescription)")
            }
            return false
        }
        let missedEvents = eventsDuringReload.endReload(reload)
        guard !Task.isCancelled else { return false }
        guard let page else {
            Logger.userData.warning("Reloading page \(sitemapName)/\(pageId) returned no page")
            return false
        }
        show(page)
        // An event that needs another reload already asked for one when it first arrived.
        for event in missedEvents {
            _ = applyToScreen(event)
        }
        return true
    }

    /// Filters the widgets again. Visibility isn't published, so this runs whenever it may have
    /// changed. Only a different list is published, which keeps the scroll position otherwise.
    func refreshVisibleWidgets() {
        let visible = sitemapVisibleWidgets(widgets)
        guard !visible.elementsEqual(visibleWidgets, by: ===) else { return }
        visibleWidgets = visible
    }

    func showTitle(_ title: String?) {
        guard pageTitle != title else { return }
        pageTitle = title
    }

    /// Removes the page on screen when it isn't of `home` and its current connections. Returns
    /// whether a page of `home` may load here: a linked page is a page of the home it was opened
    /// from, whatever it has shown so far.
    func prepareForPage(of home: HomePreferences?) -> Bool {
        guard linkedPageId == nil || linkedPageHomeId == home?.id else {
            Logger.userData.info("Not starting a linked page of a home that is no longer active")
            dropShownPage()
            isLoadingSitemap = false
            return false
        }
        if let shownHomeId = shownPageHomeId, shownHomeId != home?.id {
            // The page on screen is the previous home's: its controls must not reach the home
            // now active.
            dropShownPage()
        } else if shownPageServers != nil, shownPageServers != home?.serverConnections {
            // The home's connections changed, e.g. its credentials: fetch the page over the new ones.
            dropShownPage()
        }
        return true
    }

    /// Stops the page task, and removes the page on screen with its controls, when they are of
    /// another home than `home`, or of its previous connections.
    func leavePageOfOtherHome(_ home: HomeConnections) {
        let pageHomeId = shownPageHomeId ?? pageHandlingHomeId
        let pageServers = shownPageServers ?? pageHandlingServers
        guard pageHomeId != nil || pageServers != nil,
              pageHomeId != home.id || pageServers != home.servers else { return }
        Logger.userData.info("Leaving the page of a previous home or its previous connections")
        taskGeneration += 1
        pageHandlingTask?.cancel()
        pageHandlingTask = nil
        currentlyLoadingSitemap = nil
        pageHandlingHomeId = nil
        pageHandlingServers = nil
        isLoadingSitemap = false
        dropShownPage()
    }

    /// Removes the page on screen, and with it its controls, when it is no longer the active home's.
    private func dropShownPage() {
        Logger.userData.info("Removing the page of a previous home or its previous connections")
        shownPageHomeId = nil
        shownPageServers = nil
        shownPageSitemap = nil
        cachedWidgets = []
        widgets = []
        openHABSitemapPage = nil
    }

    /// Shows a page of the running page handling's home. Only the current page task shows a page:
    /// the others are cancelled and check for that before they do.
    func show(_ page: OpenHABPage) {
        shownPageHomeId = pageHandlingHomeId
        shownPageServers = pageHandlingServers
        shownPageSitemap = currentlyLoadingSitemap
        // Only update page object when title changes to avoid
        // publishing a change and resetting scroll position
        if openHABSitemapPage?.title != page.title {
            openHABSitemapPage = page
        }
        updateWidgets(with: page.widgets)
        if !page.widgets.isEmpty {
            cachedWidgets = page.widgets
        }
    }
}

// MARK: - Observing the iPhone's settings

private extension UserData {
    /// Starts page handling for the watch sitemap once it and the active home have stayed
    /// unchanged for 300 ms, including for the stored values at launch. Two homes can name their
    /// watch sitemaps alike, and share server URLs with different accounts: a new home, or new
    /// connections of the same home, restart the page too.
    func observeSitemapForWatch(settings: AppSettings = .shared) {
        sitemapObservationTask = Task { @MainActor [weak self] in
            let sitemaps = AsyncStream.observing {
                SitemapOfHome(sitemap: settings.sitemapForWatch, home: HomeConnections(settings))
            }
            await sitemaps.debounce(for: .milliseconds(300)) { [weak self] value in
                guard let self else { return }
                // Before anything else: the next home may have no watch sitemap to replace the page.
                leavePageOfOtherHome(value.home)
                let sitemap = value.sitemap
                guard !sitemap.isEmpty else {
                    Logger.userData.debug("Sitemap observer: empty sitemap, ignoring")
                    return
                }
                let currentSitemap = currentlyLoadingSitemap
                let homeChanged = pageHandlingHomeId != value.home.id || pageHandlingServers != value.home.servers
                let force = currentSitemap != sitemap || homeChanged
                Logger.userData.debug("Sitemap change detected - current: \(currentSitemap ?? "nil"), new: \(sitemap), home changed: \(homeChanged), force: \(force)")
                startPageHandling(sitemapName: sitemap, force: force)
            }
        }
    }

    /// Keeps a linked page to the home it was opened from. Only the root page follows the iPhone's
    /// settings, so a linked page on screen during a home switch removes its page itself. When only
    /// the home's connections change, it fetches its page again over the new ones.
    func observeHomeOfLinkedPage(settings: AppSettings = .shared) {
        sitemapObservationTask = Task { @MainActor [weak self] in
            for await home in AsyncStream.observing({ HomeConnections(settings) }) {
                guard let self else { return }
                leavePageOfOtherHome(home)
                let sitemapName = pageSitemap
                guard home.id == linkedPageHomeId, pageHandlingTask == nil, !isPaused, !sitemapName.isEmpty else { continue }
                startPageHandling(sitemapName: sitemapName, pageId: linkedPageId ?? "", force: true)
            }
        }
    }

    /// Updates the network once the active home and its connections, credentials included, have
    /// stayed unchanged for 500 ms, including for the stored values at launch. Two homes can share
    /// their server URLs with different accounts, so the URLs alone don't tell a switch apart.
    func observeConnectionConfigs(settings: AppSettings = .shared) {
        connectionConfigObservationTask = Task { @MainActor [weak self] in
            let homes = AsyncStream.observing { HomeConnections(settings) }
            await homes.debounce(for: .milliseconds(500)) { [weak self] _ in
                await self?.updateNetwork()
            }
        }
    }
}
