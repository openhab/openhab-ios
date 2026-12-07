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

import CarPlay
import CommonUI
import OpenHABCore
import os.log
import SFSafeSymbols

private var carPlayMaxItems: Int {
    Int(CPGridTemplateMaximumItems)
}

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var streamTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var preferencesTask: Task<Void, Never>?
    private let sitemapEventStream = SitemapEventStream()
    private var currentGridTemplate: CPGridTemplate?
    // Retained across SSE restarts so page refreshes don't need a full stream teardown.
    private var currentPage: OpenHABPage?
    private var currentService: OpenAPIService?
    /// The connection `currentService` is of: the home's active one, followed on failover.
    private var currentConfiguration: ConnectionConfiguration?
    // Tracks the buttons currently on screen, keyed by widgetId, so updateTemplate can mutate
    // existing CPGridButton instances in place (iOS 26+) instead of replacing the whole array —
    // CPGridTemplate.updateGridButtons(_:) resets CarPlay's focused button, so avoiding it when
    // only a button's state (not the widget set/order) changed keeps focus on the pressed button.
    private var gridButtonsByWidgetId: [String: CPGridButton] = [:]
    private var gridButtonOrder: [String] = []
    /// Counts the stream's starts. Each start is for one home, its connection and its sitemap:
    /// fetches, pages and buttons of an earlier start are of another, and are dropped.
    private var streamGeneration = 0

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        interfaceController.setRootTemplate(placeholderTemplate(), animated: false, completion: nil)
        startStreaming()
        startObservingPreferences()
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
        Task { await sitemapEventStream.stop() }
        self.interfaceController = nil
        currentGridTemplate = nil
        currentPage = nil
        currentService = nil
        currentConfiguration = nil
        Logger.carPlay.info("CarPlay scene disconnected")
    }

    // MARK: - Streaming

    /// - Parameter showingPlaceholder: Replaces the page on screen at once, e.g. on a home switch,
    ///   where it is the previous home's until the next one's has loaded.
    private func startStreaming(showingPlaceholder: Bool = false) {
        streamTask?.cancel()
        refreshTask?.cancel()
        refreshTask = nil
        // The buttons on screen act on the previous start's home and service: they stop acting
        // now, and the next page builds new ones instead of updating them in place.
        streamGeneration += 1
        currentPage = nil
        currentService = nil
        currentConfiguration = nil
        gridButtonsByWidgetId.removeAll()
        gridButtonOrder = []
        if showingPlaceholder {
            showPlaceholder(message: String(localized: "Loading sitemap…"))
        }
        let generation = streamGeneration
        streamTask = Task { [weak self] in await self?.runStream(generation: generation) }
    }

    /// Whether `generation` is the running stream's, and the task that asks hasn't been cancelled.
    @MainActor
    private func isCurrent(_ generation: Int) -> Bool {
        generation == streamGeneration && !Task.isCancelled
    }

    private func startObservingPreferences() {
        preferencesTask?.cancel()
        preferencesTask = Task { [weak self] in
            // currentHomePreferencesStream is backed by currentHomePreferencesPublisher but
            // delivered via AsyncStream continuation — avoids the dispatch_assert_queue crash
            // that the Combine AsyncPublisher bridge (.values) caused here previously.
            let current = await Preferences.shared.currentHomePreferences
            var lastHome = current.id
            var lastSitemap = current.sitemapForCarPlay
            var lastServers = current.serverConnections
            for await prefs in await Preferences.shared.currentHomePreferencesStream {
                guard !Task.isCancelled else { break }
                let newSitemap = prefs.sitemapForCarPlay
                let newServers = prefs.serverConnections
                // Two homes can name their CarPlay sitemaps alike: a home switch restarts too.
                // The stream only follows the connections it started with: an edited URL or
                // credentials restart it on the new ones.
                guard newSitemap != lastSitemap || prefs.id != lastHome || newServers != lastServers else { continue }
                let homeChanged = prefs.id != lastHome
                lastHome = prefs.id
                lastSitemap = newSitemap
                lastServers = newServers
                // Sitemap selection changed — full restart needed (different page/subscription).
                await MainActor.run { self?.startStreaming(showingPlaceholder: homeChanged) }
            }
        }
    }

    @MainActor
    private func runStream(generation: Int) async {
        let prefs = await Preferences.shared.currentHomePreferences
        await NetworkTracker.shared.startTracking(for: prefs)
        // The sitemap is this home's: right after a home switch the connection can still be to
        // the previous home's server, which doesn't know it.
        // Waits until there is one, showing so meanwhile: a page left on screen would be of
        // another home or connection, and its buttons don't act.
        var connection = await NetworkTracker.shared.waitForActiveConnection(toAnyOf: prefs.serverConnections)
        var isShowingNoConnection = false
        while connection == nil {
            guard isCurrent(generation) else { return }
            Logger.carPlay.warning("CarPlay: no connection to the home, retrying")
            if !isShowingNoConnection {
                isShowingNoConnection = true
                showPlaceholder(message: String(localized: "no_active_connection"))
            }
            try? await Task.sleep(for: .seconds(5))
            guard isCurrent(generation) else { return }
            await NetworkTracker.shared.startTracking(for: prefs)
            connection = await NetworkTracker.shared.waitForActiveConnection(toAnyOf: prefs.serverConnections)
        }
        guard let connection, isCurrent(generation) else { return }
        let sitemapName = prefs.sitemapForCarPlay
        guard !sitemapName.isEmpty else {
            Logger.carPlay.info("CarPlay: no sitemap configured")
            showPlaceholder(message: String(localized: "carplay_not_configured_detail"))
            return
        }
        do {
            let service = try OpenAPIService(connectionConfiguration: connection.configuration)
            currentService = service
            currentConfiguration = connection.configuration

            guard let page = try await service.pollDataForPage(
                sitemapname: sitemapName, pageId: "", longPolling: false
            ), isCurrent(generation) else { return }
            currentPage = page
            updateTemplate(page: page, generation: generation)

            let serverProps = try? await service.getRoot()
            guard isCurrent(generation) else { return }
            if serverProps?.hasSseSupport() == true {
                await runSSE(sitemapName: sitemapName, connection: connection, servers: prefs.serverConnections, generation: generation)
            } else {
                await runLongPoll(sitemapName: sitemapName, pageId: page.pageId, service: service, generation: generation)
            }
        } catch {
            Logger.carPlay.error("CarPlay stream error: \(error)")
        }
    }

    @MainActor
    private func runSSE(sitemapName: String,
                        connection: ConnectionInfo,
                        servers: Set<ConnectionIdentity>,
                        generation: Int) async {
        await sitemapEventStream.startMonitoringNetworkIfNeeded(initialConnection: connection)
        let pageId = currentPage.map { $0.pageId.isEmpty ? sitemapName : $0.pageId } ?? sitemapName
        // Only the home's servers know the sitemap: the stream doesn't follow a switch to another home's.
        let stream = await sitemapEventStream.stream(sitemap: sitemapName, pageId: pageId, servers: servers)
        Logger.carPlay.info("CarPlay SSE starting for \(sitemapName)/\(pageId)")

        // Refresh on reconnect so structural changes missed during a disconnect are caught.
        var needsRefreshOnReconnect = false

        for await msg in stream {
            guard !Task.isCancelled else { break }
            switch msg {
            case .connected:
                Logger.carPlay.info("CarPlay SSE connected")
                // The stream follows the home's active connection, e.g. to the cloud when the
                // phone leaves Wi-Fi: refreshes and buttons go there too.
                if await followActiveConnection(servers: servers, generation: generation) {
                    needsRefreshOnReconnect = true
                }
                if needsRefreshOnReconnect {
                    needsRefreshOnReconnect = false
                    schedulePageRefresh(sitemapName: sitemapName, generation: generation)
                }
            case let .disconnected(error):
                needsRefreshOnReconnect = true
                if let error {
                    Logger.carPlay.warning("CarPlay SSE disconnected: \(error)")
                }
            case let .event(message):
                guard isCurrent(generation) else { break }
                handleSseMessage(message, sitemapName: sitemapName, generation: generation)
            }
        }
    }

    /// Moves `currentService` to the tracker's active connection when it is another of the
    /// home's `servers`. Returns whether it moved.
    @MainActor
    private func followActiveConnection(servers: Set<ConnectionIdentity>, generation: Int) async -> Bool {
        guard let active = await NetworkTracker.shared.activeConnection?.configuration,
              isCurrent(generation),
              active != currentConfiguration,
              servers.contains(active.identity),
              let service = try? OpenAPIService(connectionConfiguration: active) else { return false }
        Logger.carPlay.info("CarPlay: following the home's active connection")
        currentService = service
        currentConfiguration = active
        return true
    }

    @MainActor
    private func handleSseMessage(_ message: SitemapEventMessage, sitemapName: String, generation: Int) {
        switch message {
        case .alive:
            break
        case .sitemapChanged:
            Logger.carPlay.info("CarPlay SSE: sitemap changed, refreshing page")
            // Refresh page content only — do not restart the SSE stream.
            schedulePageRefresh(sitemapName: sitemapName, generation: generation)
        case let .widget(event):
            guard let page = currentPage, currentService != nil else { return }
            switch page.apply(event: event) {
            case .applied:
                updateTemplate(page: page, generation: generation)
            case .requiresPageReload, .notFound:
                Logger.carPlay.info("CarPlay SSE: widget \(event.widgetId ?? "") requires reload")
                schedulePageRefresh(sitemapName: sitemapName, generation: generation)
            case .unchanged:
                break
            }
        case let .unknown(raw):
            Logger.carPlay.debug("CarPlay SSE unknown: \(raw)")
        }
    }

    /// Refreshes `currentPage` from the server and updates the template without restarting the SSE stream.
    /// Cancels any in-flight refresh so rapid events coalesce into a single fetch.
    private func schedulePageRefresh(sitemapName: String, generation: Int) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await refreshPage(sitemapName: sitemapName, generation: generation)
        }
    }

    /// Fetches the page again over the service of the stream start `generation`, and shows it only
    /// if that start is still the running one.
    @MainActor
    private func refreshPage(sitemapName: String, generation: Int) async {
        guard isCurrent(generation), let service = currentService else { return }
        do {
            guard let page = try await service.pollDataForPage(
                sitemapname: sitemapName, pageId: "", longPolling: false
            ), isCurrent(generation) else { return }
            currentPage = page
            updateTemplate(page: page, generation: generation)
        } catch {
            Logger.carPlay.error("CarPlay page refresh error: \(error)")
        }
    }

    @MainActor
    private func runLongPoll(sitemapName: String, pageId: String, service: OpenAPIService, generation: Int) async {
        Logger.carPlay.info("CarPlay using long-poll for \(sitemapName)")
        do {
            for try await event in SitemapPageLoader.stream(sitemapName: sitemapName, pageId: pageId, service: service) {
                guard isCurrent(generation) else { break }
                if case let .longPoll(page, _) = event {
                    currentPage = page
                    updateTemplate(page: page, generation: generation)
                }
            }
        } catch {
            Logger.carPlay.error("CarPlay long-poll error: \(error)")
        }
    }

    // MARK: - Template building

    @MainActor
    private func updateTemplate(page: OpenHABPage, generation: Int) {
        let widgets = Array(
            page.widgets
                .filter { $0.visibility && isCarPlayCompatible($0) }
                .prefix(carPlayMaxItems)
        )

        guard !widgets.isEmpty else {
            showPlaceholder()
            return
        }

        let title = page.title.isEmpty ? "openHAB" : "openHAB – \(page.title)"
        let newOrder = widgets.map(\.widgetId)

        // A restart clears the buttons' order, so buttons of another home or service, whose
        // handlers act on those, are never updated in place.
        if #available(iOS 26.0, *),
           let existing = currentGridTemplate,
           newOrder == gridButtonOrder {
            // Same buttons, same order, same start — update each in place so CarPlay doesn't reset focus.
            existing.updateTitle(title)
            for widget in widgets {
                guard let button = gridButtonsByWidgetId[widget.widgetId] else { continue }
                button.updateTitleVariants([widget.displayState.labelText])
                button.updateImage(sfSymbol(for: widget))
            }
            return
        }

        // Button set/order changed, or pre-iOS 26 — full rebuild (resets CarPlay's focus).
        let buttons = widgets.map { makeGridButton(for: $0, generation: generation) }
        gridButtonOrder = newOrder
        gridButtonsByWidgetId = Dictionary(zip(newOrder, buttons)) { first, _ in
            first
        }

        if let existing = currentGridTemplate {
            existing.updateTitle(title)
            existing.updateGridButtons(buttons)
        } else {
            let template = CPGridTemplate(title: title, gridButtons: buttons)
            currentGridTemplate = template
            interfaceController?.setRootTemplate(template, animated: false, completion: nil)
        }
    }

    private func sfSymbol(for widget: OpenHABWidget) -> UIImage {
        // Determine the CarPlay grid button box and choose a comfortable symbol point size
        let box = carPlayGridButtonImageSize()
        let pointSize = min(box.width, box.height) * 0.8

        // Build the configured SF Symbol image (vector-backed), template rendering
        let symbol = openHABSFSymbol(for: widget.icon, isOn: widget.displayState.isOn)
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular, scale: .medium)
        let baseImage = UIImage(systemSymbol: symbol)
            .applyingSymbolConfiguration(config)?
            .withRenderingMode(.alwaysTemplate)
            ?? UIImage(systemSymbol: symbol).withRenderingMode(.alwaysTemplate)

        // Render into a square canvas using aspect-fit to avoid any stretching
        return renderSymbolImage(baseImage, pointSize: pointSize, boxSize: box)
    }

    /// Renders a symbol-configured UIImage into a square canvas sized for CarPlay grid buttons,
    /// preserving aspect ratio (aspect-fit)
    private func renderSymbolImage(_ image: UIImage, pointSize: CGFloat, boxSize: CGSize) -> UIImage {
        // Ensure a square canvas based on the smaller dimension of CarPlay's suggested size
        let side = min(boxSize.width, boxSize.height)
        let canvasSize = CGSize(width: side, height: side)

        let drawRect = CGRect(x: 0, y: 0, width: side, height: side)

        // Determine the size the image should be drawn at to preserve its aspect ratio inside drawRect
        let imgSize = image.size
        var target = drawRect
        if imgSize.width > 0, imgSize.height > 0 {
            let imgAspect = imgSize.width / imgSize.height
            let boxAspect = drawRect.width / drawRect.height
            if imgAspect > boxAspect {
                // Image is wider: fit width, adjust height
                let height = drawRect.width / imgAspect
                target = CGRect(x: drawRect.minX, y: drawRect.midY - height / 2, width: drawRect.width, height: height)
            } else {
                // Image is taller: fit height, adjust width
                let width = drawRect.height * imgAspect
                target = CGRect(x: drawRect.midX - width / 2, y: drawRect.minY, width: width, height: drawRect.height)
            }
        }

        // Render with correct scale
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        format.scale = UIScreen.main.scale
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let rendered = renderer.image { _ in
            // Fill nothing; keep transparent background so CarPlay can tint the template image
            image.draw(in: target, blendMode: .normal, alpha: 1.0)
        }
        return rendered.withRenderingMode(.alwaysTemplate)
    }

    private func isCarPlayCompatible(_ widget: OpenHABWidget) -> Bool {
        guard widget.type == .switchWidget, widget.item != nil else { return false }
        return widget.mappings.isEmpty ||
            (widget.mappings.count == 1 && widget.mappings[0].hasPressReleaseBehavior)
    }

    private func carPlayGridButtonImageSize() -> CGSize {
        if #available(iOS 26.0, *) {
            return CPGridTemplate.maximumGridButtonImageSize
        }

        // Conservative fallback for older CarPlay systems.
        return CGSize(width: 80, height: 80)
    }

    /// A button for `widget` of the stream start `generation`. It acts only while that start is
    /// the running one: after a restart, e.g. a home switch, it would act on the previous home.
    /// It sends over the start's service as it is when tapped, which follows the home's active
    /// connection.
    private func makeGridButton(for widget: OpenHABWidget, generation: Int) -> CPGridButton {
        let ds = widget.displayState
        let image = sfSymbol(for: widget)
        return CPGridButton(titleVariants: [ds.labelText], image: image) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.streamGeneration, let service = self.currentService else {
                    Logger.carPlay.info("CarPlay: ignoring a button of a previous page")
                    return
                }
                guard let name = widget.item?.name else { return }
                // Resolve press/release source: single mapping takes precedence over widget-level fields
                let pressCommand: String?
                let releaseCommand: String?
                if let mapping = widget.mappings.first, mapping.hasPressReleaseBehavior {
                    pressCommand = mapping.command.isEmpty ? nil : mapping.command
                    releaseCommand = mapping.releaseCommand
                } else {
                    pressCommand = widget.releaseOnly != true ? widget.command : nil
                    releaseCommand = widget.releaseCommand
                }
                if let pressCommand {
                    try? await service.sendItemCommand(itemname: name, command: pressCommand)
                    try? await Task.sleep(for: .milliseconds(500))
                }
                if let releaseCommand {
                    try? await service.sendItemCommand(itemname: name, command: releaseCommand)
                } else {
                    // Read displayState live (not the `ds` captured at button-creation time):
                    // with in-place button updates (iOS 26+) this closure can outlive many state
                    // changes, so a captured snapshot would freeze the on/off guess at whatever
                    // it was when the button was first built.
                    try? await service.sendItemCommand(itemname: name, command: widget.displayState.isOn ? "OFF" : "ON")
                }
            }
        }
    }

    /// Replaces the grid with a placeholder. The grid is no longer on screen: the next page
    /// installs a new one, rather than updating this one in place behind the placeholder.
    @MainActor
    private func showPlaceholder(message: String? = nil) {
        currentGridTemplate = nil
        gridButtonsByWidgetId.removeAll()
        gridButtonOrder = []
        interfaceController?.setRootTemplate(placeholderTemplate(message: message), animated: false, completion: nil)
    }

    private func placeholderButtonImage() -> UIImage {
        UIImage(named: "openHABIcon")?
            .withRenderingMode(.alwaysTemplate)
            .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
            ?? UIImage()
    }

    private func placeholderTemplate(message: String? = nil) -> CPTemplate {
        guard let message else {
            let button = CPGridButton(
                titleVariants: [String(localized: "carplay_not_configured")],
                image: placeholderButtonImage()
            ) { _ in }
            return CPGridTemplate(title: "openHAB", gridButtons: [button])
        }
        let item = CPInformationItem(title: nil, detail: message)
        return CPInformationTemplate(title: "openHAB", layout: .leading, items: [item], actions: [])
    }
}
