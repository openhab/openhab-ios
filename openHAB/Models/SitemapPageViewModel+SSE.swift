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

import Combine
import OpenHABCore
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.openhab.app", category: "SitemapPageViewModel")

@MainActor
extension SitemapPageViewModel {
    func shouldUseSSE() -> Bool {
        ssePreferred && serverProperties?.hasSseSupport() == true
    }

    func startSSE(sitemap: String, pageId: String) async {
        sseConnected = false
        sseNeedsRefreshOnReconnect = false
        sseStreamTask?.cancel()

        logger.info("Starting sitemap SSE for \(sitemap, privacy: .public)/\(pageId, privacy: .public)")
        await sitemapEventStream.startMonitoringNetworkIfNeeded(initialConnection: networkTracker.activeConnection)
        let stream = await sitemapEventStream.stream(sitemap: sitemap, pageId: pageId, homeId: homeId)

        sseStreamTask = Task { [weak self] in
            guard let self else { return }
            for await msg in stream {
                guard !Task.isCancelled else { break }
                handleSseOutput(msg)
            }
        }
    }

    func handleSseOutput(_ msg: StreamOutput<SitemapEventMessage>) {
        switch msg {
        case .connected:
            logger.info("Sitemap SSE connected")
            sseConnected = true
            ssePreferred = true
            isUpdating = false
            if sseNeedsRefreshOnReconnect {
                sseNeedsRefreshOnReconnect = false
                logger.info("Sitemap SSE reconnected, refreshing page to recover missed events")
                startPageHandling(
                    forceRestart: true,
                    reason: "sse-reconnected",
                    preserveCurrentContent: true,
                    recreateService: false
                )
            }
        case let .disconnected(error):
            logger.warning("Sitemap SSE disconnected: \(error?.localizedDescription ?? "nil", privacy: .public)")
            isUpdating = false
            guard shouldFallbackToLongPolling(after: error) else {
                sseNeedsRefreshOnReconnect = true
                return
            }
            startLongPollingFallback(error)
        case let .event(message):
            handleSseMessage(message)
        }
    }

    func shouldFallbackToLongPolling(after error: (any Error)?) -> Bool {
        SitemapUpdatePolicy.shouldFallBackToLongPolling(after: error, hasConnected: sseConnected)
    }

    func startLongPollingFallback(_ error: (any Error)?) {
        ssePreferred = false
        sseStreamTask?.cancel()
        sseStreamTask = nil
        Task {
            await sitemapEventStream.stop()
        }

        if let error {
            logger.warning("SSE unavailable (\(error.localizedDescription, privacy: .public)), falling back to long polling")
        } else {
            logger.warning("SSE unavailable, falling back to long polling")
        }
        startPageHandling(
            forceRestart: true,
            reason: "sse-fallback",
            preserveCurrentContent: true,
            recreateService: false
        )
    }

    func handleSseMessage(_ message: SitemapEventMessage) {
        switch message {
        case .alive:
            return
        case let .sitemapChanged(sitemap, pageId):
            logger.info("SSE sitemap changed \(sitemap.orEmpty, privacy: .public)/\(pageId.orEmpty, privacy: .public)")
            startPageHandling(
                forceRestart: true,
                reason: "sse-sitemap-changed",
                preserveCurrentContent: true,
                recreateService: false
            )
        case let .widget(event):
            applySseWidgetEvent(event)
        case let .unknown(raw):
            logger.debug("SSE unknown event: \(raw, privacy: .public)")
        }
    }

    /// Fetches the page once and shows it, without restarting the event stream. For a change the
    /// server did not send an event for.
    func refreshPage() async {
        // A long-polling page gets its changes from the poll. The task also identifies the page
        // handling run: a restart meanwhile loads the page itself.
        guard let streamTask = sseStreamTask else { return }
        lastStartedRefresh += 1
        let number = lastStartedRefresh
        let reload = eventsDuringRefresh.beginReload()
        let page: OpenHABPage?
        do {
            page = try await fetchPage()
        } catch {
            eventsDuringRefresh.endReload(reload)
            logger.info("Refreshing the page failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        let missedEvents = eventsDuringRefresh.endReload(reload)
        // Of two overlapping refreshes the later one has the newer states.
        guard let page, !Task.isCancelled, sseStreamTask == streamTask, number > lastShownRefresh else { return }
        lastShownRefresh = number
        // The page may be older than the events that arrived meanwhile.
        for event in missedEvents {
            page.apply(event: event)
        }
        await updateUI(with: page, origin: .commandRefresh)
    }

    private func fetchPage() async throws -> OpenHABPage? {
        if let fetchPageForTesting {
            return try await fetchPageForTesting()
        }
        return try await openAPIService?.pollDataForPage(sitemapname: defaultSitemap, pageId: pageId, longPolling: false)
    }

    func applySseWidgetEvent(_ event: OpenHABSitemapWidgetEvent) {
        guard let currentPage else { return }
        guard let widgetId = event.widgetId else { return }
        eventsDuringRefresh.record(event)
        for itemname in widgetsAwaitingUpdate.keys {
            widgetsAwaitingUpdate[itemname]?.remove(widgetId)
        }

        if widgetId == pageId, let label = event.label {
            objectWillChange.send()
            currentPage.title = label
            return
        }

        switch currentPage.apply(event: event) {
        case .unchanged:
            isUpdating = false
        case .applied:
            objectWillChange.send()
            widgetUpdateVersions[widgetId, default: 0] += 1
            rebuildRowInputs()
            isUpdating = false
        case .requiresPageReload:
            logger.info("SSE widget \(widgetId, privacy: .public) requires full sitemap reload")
            startPageHandling(
                forceRestart: true,
                reason: "sse-widget-reload-required",
                preserveCurrentContent: true,
                recreateService: false
            )
        case .notFound:
            logger.info("SSE widget \(widgetId, privacy: .public) not found, reloading sitemap")
            startPageHandling(
                forceRestart: true,
                reason: "sse-widget-missing",
                preserveCurrentContent: true,
                recreateService: false
            )
        }
    }
}
