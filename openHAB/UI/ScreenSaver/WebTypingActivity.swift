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

import WebKit

/// Counts typing in a web page as activity. The keyboard's touches do not reach the app, and web
/// text fields do not post UIKit's text notifications.
final class WebTypingActivity: NSObject, WKScriptMessageHandler {
    private static let handlerName = "typingActivity"

    /// Events made by the page's own scripts are not `isTrusted` and do not count.
    private static let script = """
    (function(){
      var last=0;
      function note(e){
        var now=Date.now();
        if(!e.isTrusted||now-last<1000)return;
        last=now;
        window.webkit.messageHandlers.\(handlerName).postMessage(null);
      }
      window.addEventListener('keydown',note,{capture:true,passive:true});
      window.addEventListener('input',note,{capture:true,passive:true});
    })();
    """

    /// Once per web view: the handler stays when its user scripts are removed.
    static func addHandler(to controller: WKUserContentController) {
        controller.add(WebTypingActivity(), contentWorld: .defaultClient, name: handlerName)
    }

    static func addScript(to controller: WKUserContentController) {
        controller.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
        )
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        ScreenSaverManager.shared.noteUserActivity()
    }
}
