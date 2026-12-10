import Foundation

/// Entry point for the design-system checks; each component's rules get their own function
/// in a `DS…Checks.swift` file and are called from here.
@MainActor
func runDesignSystemChecks(_ check: (Bool, String) -> Void) {
    // The components read the app language for labels and type sizes; every block below sets
    // the language it needs and the launch value is restored afterwards.
    let launchLanguage = L10n.language
    defer { L10n.language = launchLanguage }
    runDSFoundationChecks(check)
    runDSChromeChecks(check)
    runDSBarChecks(check)
    runDSTableChecks(check)
    runDSTreemapChecks(check)
    runDSSeriesChecks(check)
    runDSInstrumentChecks(check)
    runDSMenuBarChecks(check)
}
