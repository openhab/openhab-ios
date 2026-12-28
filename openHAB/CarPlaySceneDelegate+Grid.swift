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
import OpenHABCore

/// The button grid on screen.
struct RenderedGrid {
    let template: CPGridTemplate
    var ids: [String]
    var buttons: [String: CPGridButton]
    /// Label and icon of each button, to skip updates that change nothing.
    var keys: [String: String]
}

// MARK: - Button grid

extension CarPlaySceneDelegate {
    var gridIconPointSize: CGFloat {
        // Conservative fallback for older CarPlay systems.
        guard #available(iOS 26.0, *) else { return 80 }
        let size = CPGridTemplate.maximumGridButtonImageSize
        return min(size.width, size.height)
    }

    /// Only simple switches fit the grid, where a tap sends straight away.
    static func fitsGrid(_ widgets: [OpenHABWidget]) -> Bool {
        widgets.count <= Int(CPGridTemplateMaximumItems) && widgets.allSatisfy { tapMapping(for: $0) != nil }
    }

    /// What one tap sends: the single press/release button, or the opposite of the current state.
    /// nil when the widget needs a choice.
    static func tapMapping(for widget: OpenHABWidget) -> OpenHABWidgetMapping? {
        guard widget.type == .switchWidget, widget.item != nil else { return nil }
        let ds = widget.displayState
        switch widget.renderingKind {
        case .segmentedSwitch:
            guard ds.mappings.count == 1, ds.mappings[0].hasPressReleaseBehavior else { return nil }
            return ds.mappings[0]
        case .toggleSwitch:
            return widgetLevelMapping(for: widget)
                ?? OpenHABWidgetMapping(command: ds.isOn ? "OFF" : "ON", label: ds.labelText)
        default:
            return nil
        }
    }

    @MainActor
    func renderGrid(_ widgets: [OpenHABWidget], pageTitle: String, service: OpenAPIService) {
        let title = pageTitle.isEmpty ? "openHAB" : "openHAB – \(pageTitle)"
        let ids = widgets.map(\.widgetId)
        let keys = Dictionary(
            widgets.map { ($0.widgetId, "\($0.displayState.labelText)|\(rowImageKey(for: $0))") }
        ) { first, _ in first }

        if let grid = renderedGrid, grid.template.title != title {
            grid.template.updateTitle(title)
        }
        guard renderedGrid?.ids != ids || renderedGrid?.keys != keys else { return }

        // Replacing the buttons resets the focused one, so update them in place where possible.
        if #available(iOS 26.0, *), let grid = renderedGrid, grid.ids == ids {
            for widget in widgets where grid.keys[widget.widgetId] != keys[widget.widgetId] {
                let button = grid.buttons[widget.widgetId]
                button?.updateTitleVariants([widget.displayState.labelText])
                button?.updateImage(iconImage(for: widget, size: gridIconPointSize))
            }
            renderedGrid?.keys = keys
            return
        }

        let buttons = widgets.map { makeGridButton(for: $0, service: service) }
        let template: CPGridTemplate
        if let existing = renderedGrid?.template {
            existing.updateGridButtons(buttons)
            template = existing
        } else {
            template = CPGridTemplate(title: title, gridButtons: buttons)
            interfaceController?.setRootTemplate(template, animated: false, completion: nil)
        }
        renderedGrid = RenderedGrid(
            template: template,
            ids: ids,
            buttons: Dictionary(zip(ids, buttons)) { first, _ in first },
            keys: keys
        )
    }

    /// Ignores quick repeat taps: a second press could stop or reverse a garage door.
    @MainActor
    func acceptsTap(on widgetId: String, now: Date = .now) -> Bool {
        if let last = gridTaps[widgetId], now.timeIntervalSince(last) < Self.gridTapInterval {
            return false
        }
        gridTaps[widgetId] = now
        return true
    }

    @MainActor
    func makeGridButton(for widget: OpenHABWidget, service: OpenAPIService) -> CPGridButton {
        // Look up by id on each tap; a captured widget goes stale after a refresh.
        let widgetId = widget.widgetId
        return CPGridButton(
            titleVariants: [widget.displayState.labelText],
            image: iconImage(for: widget, size: gridIconPointSize)
        ) { [weak self] _ in
            guard let self, let live = self.widget(withId: widgetId),
                  let mapping = Self.tapMapping(for: live),
                  acceptsTap(on: widgetId) else { return }
            send(mapping: mapping, for: live, service: service)
        }
    }
}
