import Foundation

/// Who this build is. This fork has its own bundle identifier (set in build.sh), so macOS keeps its settings and its
/// Accessibility permission apart from the released Emend's, and both can be installed on one Mac.
enum AppIdentity {
    /// For a bare binary (a build-folder run, the self-test), which has no Info.plist. Keep it the same as BUNDLE_ID in build.sh.
    static let fallbackID = "io.github.luigolas.emend"

    static let bundleID = Bundle.main.bundleIdentifier ?? fallbackID
}
