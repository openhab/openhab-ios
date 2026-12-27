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
import Kingfisher

public final class OpenHABAccessTokenAdapter {
    let connectionConfiguration: ConnectionConfiguration?

    public init(connectionConfiguration: ConnectionConfiguration) {
        self.connectionConfiguration = connectionConfiguration
    }

    public func adapt(_ urlRequest: URLRequest) -> URLRequest {
        guard let authorization = connectionConfiguration?.preemptiveAuthorizationHeader(for: urlRequest.url) else { return urlRequest }
        var urlRequest = urlRequest
        urlRequest.setValue(authorization, forHTTPHeaderField: "Authorization")
        return urlRequest
    }
}

extension OpenHABAccessTokenAdapter: ImageDownloadRequestModifier {
    public func modified(for request: URLRequest) -> URLRequest? {
        adapt(request)
    }
}
