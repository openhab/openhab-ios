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
import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private var launchURLContexts: Set<UIOpenURLContext> = []

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // No view controller is on screen yet to handle a certificate import, so wait until the scene is active
        launchURLContexts = connectionOptions.urlContexts
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        let contexts = launchURLContexts
        launchURLContexts = []
        open(contexts)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        open(URLContexts)
    }

    private func open(_ contexts: Set<UIOpenURLContext>) {
        for context in contexts {
            let url = context.url
            os_log("Calling Application Bundle ID: %{PUBLIC}@", log: .notifications, type: .info, context.options.sourceApplication ?? "")
            os_log("URL scheme: %{PUBLIC}@", log: .notifications, type: .info, url.scheme ?? "")
            os_log("URL query: %{PUBLIC}@", log: .notifications, type: .info, url.query ?? "")

            if url.isFileURL {
                _ = NetworkConnection.shared.clientCertificateManager.startImportClientCertificate(url: url)
            }
        }
    }
}
