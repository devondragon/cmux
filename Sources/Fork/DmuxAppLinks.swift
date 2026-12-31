import CmuxFoundation
import Foundation
import SwiftUI

extension CmuxHelpResource {
    /// The page that replaces this one in dmux, or nil if dmux keeps cmux's page.
    /// dmux has no documentation of its own, so the links to cmux's stay.
    var dmuxURL: URL? {
        switch self {
        case .changelog: DmuxLinks.releases
        case .githubIssues: DmuxLinks.issues
        default: nil
        }
    }
}

extension AboutLicenseContent {
    /// Where the source of the app in `bundle` is.
    static func repositoryURL(for bundle: Bundle) -> URL {
        DmuxIdentity.matches(bundle.bundleIdentifier)
            ? DmuxLinks.repository
            : URL(string: "https://github.com/manaflow-ai/cmux")!
    }
}

/// What the About window says about dmux and cmux.
struct DmuxAboutNotice: View {
    var body: some View {
        VStack(spacing: 4) {
            Text(String(
                localized: "about.dmux.independent",
                defaultValue: "An independent, modified version of cmux.\nNot affiliated with Manaflow."
            ))
            // The notice from LICENSE, which stays as it is.
            Text(verbatim: "Copyright (c) 2024-present Manaflow, Inc.")
        }
        .cmuxFont(.caption)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .opacity(0.8)
    }
}
