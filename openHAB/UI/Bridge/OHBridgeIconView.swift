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
import CoreText
import Kingfisher
import OpenHABCore
import os.log
import SDWebImageSVGCoder
import SFSafeSymbols
import SwiftUI

/// Framework7 Icons, bundled so `f7:` icons draw offline. The font maps each icon name to one glyph
/// through ligatures, so the name itself is the text to draw.
enum F7IconFont {
    static let fontName: String? = {
        guard let url = Bundle.main.url(forResource: "Framework7Icons-Regular", withExtension: "ttf"),
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let name = descriptors.first.flatMap({ CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }) else {
            Logger.viewController.error("Framework7Icons-Regular.ttf is missing from the app bundle")
            return nil
        }
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            // Already registered is fine; anything else leaves the font unusable.
            let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
            if code != CTFontManagerError.alreadyRegistered.rawValue {
                Logger.viewController.error("Could not register Framework7Icons-Regular.ttf")
                return nil
            }
        }
        return name
    }()

    private static let lock = NSLock()
    private nonisolated(unsafe) static var known: [String: Bool] = [:]

    /// True when the font has a glyph for `name`. An unknown name would draw as its letters.
    static func hasIcon(_ name: String) -> Bool {
        guard let fontName else { return false }
        lock.lock()
        defer { lock.unlock() }
        if let cached = known[name] {
            return cached
        }
        let font = CTFontCreateWithName(fontName as CFString, 17, nil)
        let text = NSAttributedString(string: name, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
        let found = CTLineGetGlyphCount(CTLineCreateWithAttributedString(text)) == 1
        known[name] = found
        return found
    }
}

/// Draws an openHAB icon the way Main UI would, whether it was sent over the bridge or read from
/// the configuration of a page or sitemap.
struct OHBridgeIconView: View {
    let icon: OHBridgeIcon?
    let size: CGFloat
    /// Shown when there is no icon, and until it has loaded.
    let fallback: Image

    var networkTracker = MainActorNetworkTracker.shared

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content
            .frame(width: size, height: size)
    }

    @ViewBuilder
    private var content: some View {
        if let name = icon?.name, name.hasPrefix("f7:"),
           let fontName = F7IconFont.fontName,
           F7IconFont.hasIcon(String(name.dropFirst(3))) {
            Text(verbatim: String(name.dropFirst(3)))
                .font(.custom(fontName, fixedSize: size))
                .lineLimit(1)
                .fixedSize()
        } else if let name = icon?.name, !name.isEmpty,
                  let url = Self.imageURL(for: name, rootURL: networkTracker.activeConnection?.configuration.url, colorScheme: colorScheme) {
            KFImage(url)
                .withOpenHABCredentials(for: networkTracker.activeConnection)
                .setProcessor(OpenHABImageProcessor())
                .placeholder { fallbackImage }
                .resizable()
                .scaledToFit()
                // KFImage keeps the first URL it loads, but the color scheme and the connection change.
                .id(url)
        } else if let svg = icon?.svg, let image = Self.image(fromSVG: svg) {
            Image(uiImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
        } else {
            fallbackImage
        }
    }

    private var fallbackImage: some View {
        fallback
            .resizable()
            .scaledToFit()
    }

    init(icon: OHBridgeIcon?, size: CGFloat = 20, fallback: Image = Image(systemSymbol: .squareGrid2x2)) {
        self.icon = icon
        self.size = size
        self.fallback = fallback
    }

    /// - Parameter name: An icon as openHAB configures it, e.g. `f7:house` or `dryer`. Empty and
    ///   `none` show the fallback.
    init(name: String, size: CGFloat = 20, fallback: Image = Image(systemSymbol: .squareGrid2x2)) {
        let icon = name.isEmpty || name.isNoneIcon ? nil : OHBridgeIcon(name: name, md: nil, svg: nil)
        self.init(icon: icon, size: size, fallback: fallback)
    }

    /// `oh:` and bare names come from the server; `material:`, `iconify:` and any `f7:` name the
    /// bundled font lacks come from Iconify, as they do in Main UI. Iconify applies the color to
    /// single-color icons only, which would otherwise be black on a dark background.
    static func imageURL(for name: String, rootURL: String?, colorScheme: ColorScheme = .light) -> URL? {
        Endpoint.icon(
            rootUrl: rootURL ?? "",
            version: 2,
            icon: name,
            state: nil,
            iconType: .svg,
            // Not "white" and "black": those names swap in dark mode themselves.
            iconColor: colorScheme == .dark ? "#FFFFFF" : "#000000"
        )?.url
    }

    private static func image(fromSVG svg: String) -> UIImage? {
        SDImageSVGCoder.shared.decodedImage(with: Data(svg.utf8), options: [.decodeThumbnailPixelSize: CGSize(width: 64, height: 64)])
    }
}
