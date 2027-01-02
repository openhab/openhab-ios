// Copyright (c) 2010-2027 Contributors to the openHAB project
//
// See the NOTICE file(s) distributed with this work for additional
// information.
//
// This program and the accompanying materials are made available under the
// terms of the Eclipse Public License 2.0 which is available at
// http://www.eclipse.org/legal/epl-2.0
//
// SPDX-License-Identifier: EPL-2.0

import CarPlay
import CommonUI
import Kingfisher
import OpenHABCore
import os.log
import SFSafeSymbols

enum StreamOutcome {
    /// Reconnect now.
    case ended
    /// Back off.
    case failed
    /// Wait for a preferences change.
    case idle
}

enum CarPlayLayout {
    case grid
    case list
    case groupedList
    case tabBar
}

struct BuiltSections {
    let sections: [CPListSection]
    /// Includes headers, so a renamed frame counts as a change.
    let signature: [String]
    let keys: [String]
}

/// The last value a stepper sent. Slow devices confirm small steps late, so presses step
/// from this rather than from the stale server state.
struct PendingStep {
    static let lifetime: TimeInterval = 15

    let widgetId: String
    let value: Double
    let sentAt: Date

    func isActive(for widgetId: String, confirmed: Double, now: Date = .now) -> Bool {
        self.widgetId == widgetId && value != confirmed && now.timeIntervalSince(sentAt) < Self.lifetime
    }
}

/// Holds a widget id, not a widget, which would go stale after a page refresh.
enum CarPlayDetail {
    case stepper(CPInformationTemplate, String)
    case choice(CPListTemplate, String, [OpenHABWidgetMapping])

    var template: CPTemplate {
        switch self {
        case let .stepper(template, _): template
        case let .choice(template, _, _): template
        }
    }
}

struct WidgetSection {
    let header: String?
    let widgets: [OpenHABWidget]
}

/// A `Text` widget and its linked page.
struct SitemapGroup {
    let id: String
    /// Label and value.
    let title: String
    /// Label only.
    let name: String
    /// nil for the Default group.
    let source: OpenHABWidget?
    let sections: [WidgetSection]

    var widgets: [OpenHABWidget] {
        sections.flatMap(\.widgets)
    }
}

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    static let defaultGroupId = "__default__"

    /// openHAB's names for "no icon".
    static let placeholderIconNames: Set<String> = ["", "none", "text", "frame"]

    static let iconCacheLimit = 120
    static let iconRetryInterval: TimeInterval = 60
    static let gridTapInterval: TimeInterval = 1

    static let onOffMappings = [
        OpenHABWidgetMapping(command: "ON", label: String(localized: "carplay_on")),
        OpenHABWidgetMapping(command: "OFF", label: String(localized: "carplay_off"))
    ]

    static let rollershutterMappings = [
        OpenHABWidgetMapping(command: "UP", label: String(localized: "carplay_open")),
        OpenHABWidgetMapping(command: "STOP", label: String(localized: "carplay_stop")),
        OpenHABWidgetMapping(command: "DOWN", label: String(localized: "carplay_close"))
    ]

    var interfaceController: CPInterfaceController?
    var streamTask: Task<Void, Never>?
    var refreshTask: Task<Void, Never>?
    var preferencesTask: Task<Void, Never>?
    var connectionTask: Task<Void, Never>?
    let sitemapEventStream = SitemapEventStream()
    /// Keeps the group widgets live; the main stream follows the selected group's page.
    let rootEventStream = SitemapEventStream()
    var rootStreamTask: Task<Void, Never>?
    var rootStreamTarget: String?
    /// Reads the main stream; cancelling it points the stream at `subscribedPageId`.
    var sseReader: Task<Void, Never>?
    /// Long-polling follows the home page only, so a group switch just refreshes.
    var isLongPolling = false
    var sessionConfiguration: CPSessionConfiguration?
    var currentListTemplate: CPListTemplate?
    var renderedGrid: RenderedGrid?
    /// When each grid button last sent a command.
    var gridTaps: [String: Date] = [:]
    var activeGroupId: String?
    var currentLayout: CarPlayLayout?
    /// Updated in place; reassigning redraws the list.
    var headerButtons: [String: CPGridButton] = [:]
    var headerButtonTitles: [String: String] = [:]
    var headerButtonImages: [String: String] = [:]
    var headerButtonIds: [String] = []
    /// Updated in place; CarPlay cross-fades a replaced row.
    var renderedItems: [String: CPListItem] = [:]
    var renderedItemKeys: [String] = []
    var renderedImageKeys: [String: String] = [:]
    var lastRenderFingerprint: String?
    var detailTemplate: CarPlayDetail?
    var pendingStep: PendingStep?
    var choiceHeaderImageKey: String?
    /// Each choice screen sends one command.
    var choiceSent = false
    var currentTabBarTemplate: CPTabBarTemplate?
    var groupTemplates: [String: CPListTemplate] = [:]
    var currentGroupIds: [String] = []
    var renderedKeysByGroup: [String: [String]] = [:]
    /// nil is the home page.
    var subscribedPageId: String?
    let setpointService = SetPointService()
    // Retained across SSE restarts so page refreshes don't need a full stream teardown.
    var currentPage: OpenHABPage?
    var currentService: OpenAPIService?
    var currentConnection: ConnectionInfo?
    /// Cached because Preferences is actor-isolated.
    var currentSitemapName = ""
    var currentHomeId: UUID?
    var pendingIconURLs: Set<String> = []
    /// When each icon last failed to load.
    var failedIcons: [String: Date] = [:]
    var iconCache: [String: UIImage] = [:]
    /// Never evicted.
    var activeIconKeys: Set<String> = []
    var iconCacheOrder: [String] = []
    var drawnIcons: [String: UIImage] = [:]

    static func widgetLevelMapping(for widget: OpenHABWidget) -> OpenHABWidgetMapping? {
        let press = widget.releaseOnly == true ? nil : widget.command
        let release = widget.releaseCommand
        guard press?.isEmpty == false || release?.isEmpty == false else { return nil }
        return OpenHABWidgetMapping(
            command: press,
            label: widget.displayState.labelText,
            releaseCommand: release
        )
    }

    /// The option matching the item's state, ignoring case. On/Off also matches dimmer levels.
    static func selectedIndex(of mappings: [OpenHABWidgetMapping], for widget: OpenHABWidget) -> Int? {
        guard let state = widget.item?.state, !["", "NULL", "UNDEF"].contains(state) else { return nil }
        if let index = mappings.firstIndex(where: { $0.command.caseInsensitiveCompare(state) == .orderedSame }) {
            return index
        }
        let onOff = state.parseAsBool() ? "ON" : "OFF"
        return mappings.firstIndex { $0.command == onOff }
    }

    static func retryDelay(failures: Int) -> Int {
        guard failures > 0 else { return 2 }
        return min(30, 1 << min(failures, 5))
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        interfaceController.delegate = self
        sessionConfiguration = CPSessionConfiguration(delegate: self)
        interfaceController.setRootTemplate(placeholderTemplate(), animated: false, completion: nil)
        startStreaming()
        startObservingPreferences()
        startObservingConnection()
        Logger.carPlay.info("CarPlay scene connected")
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        streamTask?.cancel()
        streamTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        preferencesTask?.cancel()
        preferencesTask = nil
        connectionTask?.cancel()
        connectionTask = nil
        pendingIconURLs.removeAll()
        failedIcons.removeAll()
        rootStreamTask?.cancel()
        rootStreamTask = nil
        rootStreamTarget = nil
        Task { await sitemapEventStream.stop() }
        Task { [rootEventStream] in await rootEventStream.stop() }
        self.interfaceController = nil
        resetRenderState()
        activeGroupId = nil
        subscribedPageId = nil
        currentPage = nil
        currentService = nil
        currentConnection = nil
        currentSitemapName = ""
        currentHomeId = nil
        iconCache.removeAll()
        iconCacheOrder.removeAll()
        drawnIcons.removeAll()
        activeIconKeys.removeAll()
        sessionConfiguration = nil
        Logger.carPlay.info("CarPlay scene disconnected")
    }

    /// Forgets every on-screen template, so the next render builds a fresh root.
    func resetRenderState() {
        currentLayout = nil
        currentListTemplate = nil
        renderedGrid = nil
        currentTabBarTemplate = nil
        groupTemplates.removeAll()
        currentGroupIds.removeAll()
        renderedKeysByGroup.removeAll()
        headerButtons.removeAll()
        headerButtonTitles.removeAll()
        headerButtonImages.removeAll()
        headerButtonIds.removeAll()
        renderedItems.removeAll()
        renderedItemKeys.removeAll()
        renderedImageKeys.removeAll()
        lastRenderFingerprint = nil
        detailTemplate = nil
        pendingStep = nil
    }

    /// - Parameter showingPlaceholder: On a home switch, so the old home's page and buttons don't linger.
    @MainActor
    func switchSitemap(showingPlaceholder: Bool = false) {
        refreshTask?.cancel()
        refreshTask = nil
        rootStreamTask?.cancel()
        rootStreamTask = nil
        rootStreamTarget = nil
        resetRenderState()
        activeGroupId = nil
        subscribedPageId = nil
        currentPage = nil
        currentSitemapName = ""
        if showingPlaceholder {
            currentService = nil
            interfaceController?.setRootTemplate(
                placeholderTemplate(message: String(localized: "Loading sitemap…")),
                animated: false, completion: nil
            )
        }
        startStreaming()
    }
}

// MARK: - Streaming

extension CarPlaySceneDelegate {
    func startStreaming() {
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let self else { return }
                let outcome = await runStream()
                guard !Task.isCancelled else { return }
                switch outcome {
                case .idle:
                    return
                case .ended:
                    failures = 0
                case .failed:
                    failures += 1
                }
                let delay = Self.retryDelay(failures: failures)
                Logger.carPlay.info("CarPlay stream ended (\(String(describing: outcome))), retrying in \(delay)s")
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    func startObservingPreferences() {
        preferencesTask?.cancel()
        preferencesTask = Task { [weak self] in
            // currentHomePreferencesStream is backed by currentHomePreferencesPublisher but
            // delivered via AsyncStream continuation — avoids the dispatch_assert_queue crash
            // that the Combine AsyncPublisher bridge (.values) caused here previously.
            let current = await Preferences.shared.currentHomePreferences
            var lastHome = current.id
            var lastSitemap = current.sitemapForCarPlay
            for await prefs in await Preferences.shared.currentHomePreferencesStream {
                guard !Task.isCancelled else { break }
                // Two homes can name their CarPlay sitemaps alike: a home switch restarts too.
                guard prefs.sitemapForCarPlay != lastSitemap || prefs.id != lastHome else { continue }
                let homeChanged = prefs.id != lastHome
                lastHome = prefs.id
                lastSitemap = prefs.sitemapForCarPlay
                await MainActor.run { self?.switchSitemap(showingPlaceholder: homeChanged) }
            }
        }
    }

    @MainActor
    func runStream() async -> StreamOutcome {
        let prefs = await Preferences.shared.currentHomePreferences
        await NetworkTracker.shared.startTracking(for: prefs)
        // Right after a home switch the active connection can still be the previous home's.
        let connection = await NetworkTracker.shared.waitForActiveConnection(for: prefs.id)
        // A newer stream owns the state now, e.g. after a home switch.
        guard !Task.isCancelled else { return .ended }
        guard let connection else {
            Logger.carPlay.warning("CarPlay: no active connection")
            showUnreachableIfEmpty()
            return .failed
        }
        let sitemapName = prefs.sitemapForCarPlay
        currentSitemapName = sitemapName
        currentHomeId = prefs.id
        guard !sitemapName.isEmpty else {
            Logger.carPlay.info("CarPlay: no sitemap configured")
            interfaceController?.setRootTemplate(
                placeholderTemplate(message: String(localized: "carplay_not_configured_detail")),
                animated: false, completion: nil
            )
            return .idle
        }
        do {
            let service = try OpenAPIService(connectionConfiguration: connection.configuration)
            currentService = service
            currentConnection = connection
            failedIcons.removeAll()

            let page = try await fetchPage(sitemapName: sitemapName, service: service)
            guard !Task.isCancelled else { return .ended }
            guard let page else {
                showUnreachableIfEmpty()
                return .failed
            }
            currentPage = page
            updateTemplate(page: page, service: service)

            // A failed probe means retry, not fall back to long-polling for good.
            let serverProps: OpenHABServerProperties
            do {
                serverProps = try await service.getRoot()
            } catch {
                guard !Task.isCancelled else { return .ended }
                Logger.carPlay.warning("CarPlay server probe failed, will retry: \(error)")
                return .failed
            }
            guard !Task.isCancelled else { return .ended }

            if serverProps.hasSseSupport() {
                await runSSE(sitemapName: sitemapName, connection: connection)
            } else {
                await runLongPoll(sitemapName: sitemapName, pageId: page.pageId, service: service)
            }
            return .ended
        } catch {
            guard !Task.isCancelled else { return .ended }
            Logger.carPlay.error("CarPlay stream error: \(error)")
            showUnreachableIfEmpty()
            return .failed
        }
    }

    @MainActor
    func widget(withId id: String) -> OpenHABWidget? {
        guard let page = currentPage else { return nil }
        if let match = page.widgets.first(where: { $0.widgetId == id }) {
            return match
        }
        for widget in page.widgets {
            if let match = widget.linkedPage?.widgets.first(where: { $0.widgetId == id }) {
                return match
            }
        }
        return nil
    }

    /// Keeps the last known state if the connection drops.
    @MainActor
    func showUnreachableIfEmpty() {
        guard currentListTemplate == nil, currentTabBarTemplate == nil, renderedGrid == nil else { return }
        interfaceController?.setRootTemplate(
            placeholderTemplate(message: String(localized: "carplay_unreachable")),
            animated: false, completion: nil
        )
    }

    /// - Parameter openStream: Subscribes to a page; tests replace it.
    @MainActor
    func runSSE(sitemapName: String,
                connection: ConnectionInfo,
                openStream: (@MainActor (String) async -> AsyncStream<StreamOutput<SitemapEventMessage>>)? = nil) async {
        await sitemapEventStream.startMonitoringNetworkIfNeeded(initialConnection: connection)
        let homePageId = currentPage.map { $0.pageId.isEmpty ? sitemapName : $0.pageId } ?? sitemapName

        while !Task.isCancelled {
            let pageId = subscribedPageId ?? homePageId
            let stream = if let openStream {
                await openStream(pageId)
            } else {
                await sitemapEventStream.stream(sitemap: sitemapName, pageId: pageId, homeId: currentHomeId)
            }
            // The group may have changed while subscribing, when there was no reader to cancel.
            guard subscribedPageId ?? homePageId == pageId else { continue }
            Logger.carPlay.info("CarPlay SSE starting for \(sitemapName)/\(pageId)")

            // A separate task, so a group switch can end this read and point the stream elsewhere.
            let reader = Task { @MainActor [weak self] in
                // Refresh on reconnect so structural changes missed during a disconnect are caught.
                var needsRefreshOnReconnect = false
                for await msg in stream {
                    guard let self, !Task.isCancelled else { return }
                    switch msg {
                    case .connected:
                        Logger.carPlay.info("CarPlay SSE connected")
                        if needsRefreshOnReconnect {
                            needsRefreshOnReconnect = false
                            schedulePageRefresh(sitemapName: sitemapName)
                        }
                    case let .disconnected(error):
                        needsRefreshOnReconnect = true
                        if let error {
                            Logger.carPlay.warning("CarPlay SSE disconnected: \(error)")
                        }
                    case let .event(message):
                        handleSseMessage(message, sitemapName: sitemapName)
                    }
                }
            }
            sseReader = reader
            await withTaskCancellationHandler {
                await reader.value
            } onCancel: {
                reader.cancel()
            }
            // A newer stream may have its own reader by now.
            if sseReader == reader {
                sseReader = nil
            }

            // Only a group switch reads again; anything else ended the stream.
            guard !Task.isCancelled, subscribedPageId ?? homePageId != pageId else { return }
        }
    }

    @MainActor
    func handleSseMessage(_ message: SitemapEventMessage, sitemapName: String) {
        switch message {
        case .alive:
            break
        case .sitemapChanged:
            Logger.carPlay.info("CarPlay SSE: sitemap changed, refreshing page")
            // Refresh page content only — do not restart the SSE stream.
            schedulePageRefresh(sitemapName: sitemapName)
        case let .widget(event):
            guard let page = currentPage, let service = currentService else { return }
            var result = page.apply(event: event)
            // apply(event:) skips linked pages.
            if result == .notFound {
                result = applyToLinkedPages(event: event, in: page)
            }
            switch result {
            case .applied:
                updateTemplate(page: page, service: service)
            case .requiresPageReload, .notFound:
                Logger.carPlay.info("CarPlay SSE: widget \(event.widgetId ?? "") requires reload")
                schedulePageRefresh(sitemapName: sitemapName)
            case .unchanged:
                break
            }
        case .unknown:
            break
        }
    }

    /// Only the selected group's page gets live updates.
    @MainActor
    func repointSubscription(to groupId: String) {
        let pageId: String? = groupId == Self.defaultGroupId ? nil : groupId
        guard pageId != subscribedPageId else { return }
        subscribedPageId = pageId

        // Not listening yet: the stream picks up the new page when it starts.
        guard sseReader != nil || isLongPolling else { return }
        sseReader?.cancel()
        // Its rows got no updates while another group was selected.
        schedulePageRefresh(sitemapName: currentSitemapName)
    }

    /// Whole sitemap, since `pollDataForPage` returns linked pages without widgets.
    func fetchPage(sitemapName: String, service: OpenAPIService) async throws -> OpenHABPage? {
        try await service.pollDataForSitemap(sitemapname: sitemapName)?.page
    }

    /// Only runs when a group has an item.
    @MainActor
    func syncRootStream(groups: [SitemapGroup]) {
        let sitemapName = currentSitemapName
        let needed = subscribedPageId != nil
            && !sitemapName.isEmpty
            && groups.contains { $0.source?.item != nil }

        guard needed else {
            guard rootStreamTask != nil else { return }
            Logger.carPlay.info("CarPlay root SSE no longer needed, closing")
            rootStreamTask?.cancel()
            rootStreamTask = nil
            rootStreamTarget = nil
            Task { [rootEventStream] in await rootEventStream.stop() }
            return
        }

        let pageId = currentPage.map { $0.pageId.isEmpty ? sitemapName : $0.pageId } ?? sitemapName
        let target = "\(sitemapName)/\(pageId)"
        guard rootStreamTask == nil || rootStreamTarget != target,
              let connection = currentConnection else { return }
        // No stop(): the new stream(sitemap:pageId:) call retargets the old one.
        rootStreamTask?.cancel()
        rootStreamTarget = target
        rootStreamTask = Task { @MainActor [weak self] in
            await self?.runRootSSE(sitemapName: sitemapName, pageId: pageId, connection: connection)
        }
    }

    @MainActor
    func runRootSSE(sitemapName: String, pageId: String, connection: ConnectionInfo) async {
        await rootEventStream.startMonitoringNetworkIfNeeded(initialConnection: connection)
        var failures = 0

        while !Task.isCancelled {
            let stream = await rootEventStream.stream(sitemap: sitemapName, pageId: pageId, homeId: currentHomeId)
            Logger.carPlay.info("CarPlay root SSE starting for \(sitemapName)/\(pageId)")

            for await msg in stream {
                guard !Task.isCancelled else { return }
                switch msg {
                case .connected:
                    failures = 0
                    Logger.carPlay.info("CarPlay root SSE connected")
                case let .disconnected(error):
                    if let error {
                        Logger.carPlay.warning("CarPlay root SSE disconnected: \(error)")
                    }
                case let .event(message):
                    handleRootSseMessage(message, sitemapName: sitemapName)
                }
            }

            guard !Task.isCancelled else { return }
            failures += 1
            let delay = Self.retryDelay(failures: failures)
            Logger.carPlay.info("CarPlay root SSE ended, retrying in \(delay)s")
            try? await Task.sleep(for: .seconds(delay))
        }
    }

    @MainActor
    func handleRootSseMessage(_ message: SitemapEventMessage, sitemapName: String) {
        switch message {
        case .alive:
            break
        case .sitemapChanged:
            schedulePageRefresh(sitemapName: sitemapName)
        case let .widget(event):
            guard let page = currentPage, let service = currentService else { return }
            switch page.apply(event: event) {
            case .applied:
                updateTemplate(page: page, service: service)
            case .requiresPageReload:
                schedulePageRefresh(sitemapName: sitemapName)
            case .notFound, .unchanged:
                break
            }
        case .unknown:
            break
        }
    }

    @MainActor
    func applyToLinkedPages(event: OpenHABSitemapWidgetEvent,
                            in page: OpenHABPage) -> SitemapWidgetEventApplicationResult {
        for widget in page.widgets {
            guard let linked = widget.linkedPage else { continue }
            let result = linked.apply(event: event)
            if result != .notFound {
                return result
            }
        }
        return .notFound
    }

    /// The delay coalesces events; cancelling alone would abort every fetch under steady load.
    func schedulePageRefresh(sitemapName: String) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            await refreshPage(sitemapName: sitemapName)
        }
    }

    @MainActor
    func refreshPage(sitemapName: String) async {
        guard let service = currentService else { return }
        do {
            guard let page = try await fetchPage(sitemapName: sitemapName, service: service),
                  !Task.isCancelled, sitemapName == currentSitemapName else { return }
            currentPage = page
            updateTemplate(page: page, service: service)
        } catch {
            Logger.carPlay.error("CarPlay page refresh error: \(error)")
        }
    }

    @MainActor
    func runLongPoll(sitemapName: String, pageId: String, service: OpenAPIService) async {
        Logger.carPlay.info("CarPlay using long-poll for \(sitemapName)")
        isLongPolling = true
        defer { isLongPolling = false }
        do {
            for try await event in SitemapPageLoader.stream(sitemapName: sitemapName, pageId: pageId, service: service) {
                guard !Task.isCancelled else { break }
                // The polled page lacks linked-page widgets, so refetch the whole tree.
                if case .longPoll = event {
                    schedulePageRefresh(sitemapName: sitemapName)
                }
            }
        } catch {
            Logger.carPlay.error("CarPlay long-poll error: \(error)")
        }
    }
}

// MARK: - Connection changes

extension CarPlaySceneDelegate {
    func startObservingConnection() {
        connectionTask?.cancel()
        connectionTask = Task { @MainActor [weak self] in
            for await state in await NetworkTracker.shared.stateStream() {
                guard let self, !Task.isCancelled else { return }
                followConnection(state.activeConnection)
            }
        }
    }

    /// Moves to the home's new connection, e.g. from local to remote when driving away.
    /// The screen stays as it is until the page has loaded again.
    @MainActor
    func followConnection(_ connection: ConnectionInfo?) {
        // Without a current connection the stream is still starting and picks its own.
        guard let connection, let current = currentConnection,
              connection.isFor(home: currentHomeId),
              connection.configuration != current.configuration else { return }
        do {
            currentService = try OpenAPIService(connectionConfiguration: connection.configuration)
        } catch {
            Logger.carPlay.error("CarPlay could not use the new connection: \(error)")
            return
        }
        currentConnection = connection
        Logger.carPlay.info("CarPlay connection changed, restarting stream")
        refreshTask?.cancel()
        refreshTask = nil
        startStreaming()
    }
}

// MARK: - CPTabBarTemplateDelegate

extension CarPlaySceneDelegate: CPTabBarTemplateDelegate {
    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        guard let id = groupTemplates.first(where: { $0.value === selectedTemplate })?.key else { return }
        Logger.carPlay.info("CarPlay tab selected: \(id)")
        repointSubscription(to: id)
    }
}

// MARK: - CPSessionConfigurationDelegate

extension CarPlaySceneDelegate: CPSessionConfigurationDelegate {
    func sessionConfiguration(_ sessionConfiguration: CPSessionConfiguration,
                              limitedUserInterfacesChanged limitedUserInterfaces: CPLimitableUserInterface) {
        Logger.carPlay.info("CarPlay limited UI changed: lists=\(limitedUserInterfaces.contains(.lists))")
        guard let page = currentPage, let service = currentService else { return }
        updateTemplate(page: page, service: service)
    }
}

// MARK: - CPInterfaceControllerDelegate

extension CarPlaySceneDelegate: CPInterfaceControllerDelegate {
    func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        guard detailTemplate?.template === aTemplate else { return }
        detailTemplate = nil
        pendingStep = nil
    }
}
