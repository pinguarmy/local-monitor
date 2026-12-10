import Foundation

/// Entry point for the design-system checks; each component's rules get their own function
/// in a `DS…Checks.swift` file and are called from here.
@MainActor
func runDesignSystemChecks(_ check: (Bool, String) -> Void) {
}
