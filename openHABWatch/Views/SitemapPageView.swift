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

import OpenHABCore
import os.log
import SwiftUI

/// A link to a page of a home's sitemap. The home goes with the link from the moment it is made:
/// a destination built after a home switch must not pair the page with the next home.
struct LinkedPageLink: Hashable {
    let page: OpenHABPage
    let homeId: UUID?
    /// The sitemap of the page the link is on: the linked page id is only valid there.
    let sitemap: String?
}

/// A wrapper view that handles linkedPage navigation for widgets
struct WidgetRowView: View {
    @ObservedObject var widget: OpenHABWidget
    /// The home and sitemap of the page the row is on.
    let homeId: UUID?
    let sitemap: String?
    @Environment(AppSettings.self) var settings

    private var refreshToken: String {
        let displayState = widget.displayState
        return "\(widget.widgetId)|\(displayState.effectiveState)|\(displayState.labelValue ?? "")"
    }

    var body: some View {
        if let linkedPage = widget.linkedPage {
            NavigationLink(value: LinkedPageLink(page: linkedPage, homeId: homeId, sitemap: sitemap)) {
                WidgetRowFactory.make(widget: widget, settings: settings)
                    .id(refreshToken)
            }
            .buttonStyle(.plain)
        } else {
            WidgetRowFactory.make(widget: widget, settings: settings)
                .id(refreshToken)
        }
    }
}

/// Owns the model of a linked page. Created inline in `navigationDestination`, the model was
/// replaced, and its long poll restarted, each time SwiftUI evaluated the destination again.
/// The model is created on first appearance: `State(initialValue:)` would create one, and start
/// its page handling, on every evaluation.
private struct LinkedSitemapPageView: View {
    let linkedPage: OpenHABPage
    /// The home and sitemap of the page the link is on.
    let homeId: UUID?
    let sitemap: String?
    @State private var viewModel: UserData?

    var body: some View {
        if let viewModel {
            SitemapPageView(viewModel: viewModel, isRoot: false)
        } else {
            Color.clear
                .onAppear { viewModel = UserData(linkedPage: linkedPage, homeId: homeId, sitemap: sitemap) }
        }
    }
}

struct SitemapPageView: View {
    @Bindable var viewModel: UserData
    @Environment(AppSettings.self) var settings
    @Environment(\.scenePhase) private var scenePhase
    @State var title = "Sitemap"
    @State private var isVisible = false
    @State private var scrollPosition: String?
    var isRoot = true

    var body: some View {
        if isRoot {
            NavigationStack {
                followedPageContent
                    .navigationDestination(for: LinkedPageLink.self) { link in
                        LinkedSitemapPageView(linkedPage: link.page, homeId: link.homeId, sitemap: link.sitemap)
                            .environment(settings)
                    }
            }
        } else {
            followedPageContent
        }
    }

    /// Follows the server only while this page is on screen and the app is in the foreground.
    private var followedPageContent: some View {
        pageContent
            .onAppear {
                isVisible = true
                viewModel.resumePageHandling()
            }
            .onDisappear {
                isVisible = false
                viewModel.pausePageHandling()
            }
            .onChange(of: scenePhase) { _, phase in
                guard isVisible else { return }
                switch phase {
                case .background:
                    viewModel.pausePageHandling()
                case .active:
                    viewModel.resumePageHandling()
                default:
                    break
                }
            }
    }

    private var pageContent: some View {
        Group {
            if viewModel.isLoadingSitemap, viewModel.widgets.isEmpty {
                VStack {
                    Spacer()
                    ProgressView("Loading sitemap…")
                        .progressViewStyle(CircularProgressViewStyle())
                        .watchTextStyle(.detail)
                    Spacer()
                }
            } else if !viewModel.widgets.isEmpty {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(viewModel.visibleWidgets) { widget in
                            WidgetRowView(widget: widget, homeId: viewModel.shownPageHomeId, sitemap: viewModel.shownPageSitemap)
                                .id(widget.widgetId)
                        }

                        if viewModel.isLoadingSitemap {
                            HStack {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .secondary))
                                    .scaleEffect(0.7)
                                Text("Updating…")
                                    .watchTextStyle(.secondary)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollPosition(id: $scrollPosition, anchor: .top)
                .navigationBarTitle(viewModel.pageTitle?.labelValueTitle ?? "Sitemap")
            } else {
                VStack {
                    Spacer()
                    Text("No widgets available.")
                        .watchTextStyle(.detail)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .alert(isPresented: $viewModel.showCertificateAlert) {
            Alert(
                title: Text(String(localized: "ssl_certificate_warning", comment: "")),
                message: Text(viewModel.certificateErrorDescription),
                primaryButton: .default(Text(String(localized: "Always", comment: ""))) {
                    if let delegate = viewModel.currentClientDelegate {
                        delegate.completeEvaluation(.permitAlways)
                    }
                },
                secondaryButton: .destructive(Text(String(localized: "Deny", comment: ""))) {
                    if let delegate = viewModel.currentClientDelegate {
                        delegate.completeEvaluation(.deny)
                    }
                }
            )
        }
        .refreshable {
            await viewModel.refreshUrl(force: true)
        }
    }

    init(viewModel: UserData, isRoot: Bool = true) {
        self.viewModel = viewModel
        self.isRoot = isRoot
    }
}

#Preview {
    let userData = UserData()
    let appSettings = AppSettings()

    return Group {
        SitemapPageView(viewModel: userData)

        SitemapPageView(viewModel: userData)
    }
    .environment(appSettings)
}
