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

import Foundation
import OpenHABCore
import os.log
import UIKit

@MainActor
final class SimpleMJPEGPlayer {
    private var streamTask: URLSessionDataTask?
    private var httpClient: HTTPClient?
    private var delegate: SimpleMJPEGStreamDelegate?

    var onFrame: (@MainActor (UIImage) -> Void)?
    var onError: ((any Error) -> Void)?

    /// The request for the stream at `url`, with the credentials of the connection if they go
    /// there without being asked.
    static func request(for url: URL, configuration: ConnectionConfiguration) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("multipart/x-mixed-replace", forHTTPHeaderField: "Accept")
        if let authorization = configuration.preemptiveAuthorizationHeader(for: url) {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func play(url: URL) {
        stop()

        guard let config = MainActorNetworkTracker.shared.activeConnection?.configuration else {
            onError?(HTTPClientError.noConfiguration)
            return
        }

        delegate = SimpleMJPEGStreamDelegate(
            connectionConfiguration: config,
            onFrame: { [weak self] image, _ in
                guard let self else { return }
                onFrame?(image)
            },
            onError: { [weak self] error in
                guard let self else { return }
                onError?(error)
            }
        )

        httpClient = HTTPClient(streamingWith: .ephemeral, connectionConfiguration: config, delegate: delegate)

        streamTask = httpClient?.session.dataTask(with: Self.request(for: url, configuration: config))
        streamTask?.resume()
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
        httpClient = nil
        delegate = nil
    }

    func updateCallbacks(onFrame: (@MainActor (UIImage) -> Void)?,
                         onError: ((any Error) -> Void)?) {
        if let onFrame {
            self.onFrame = onFrame
        }
        if let onError {
            self.onError = onError
        }
    }
}
