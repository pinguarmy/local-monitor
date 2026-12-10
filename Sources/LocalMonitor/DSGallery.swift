import AppKit
import SwiftUI

/// `--render-gallery <directory>`: renders the design-system components with fixed sample data
/// into PNG files, so a change to a component can be checked by eye without live readings.
/// Nothing is sampled and nothing outside the given directory is written.
extension HarnessOptions {
    var galleryDirectory: String? { value(after: "--render-gallery") }
}

extension AppDelegate {
    /// Prints one `UI_GALLERY_WRITTEN path=` line per file and `UI_GALLERY_RESULT success=`.
    func renderGallery(to directory: String, options: HarnessOptions) {
        print("UI_GALLERY_RESULT success=false reason=empty")
        fflush(stdout)
        exit(1)
    }
}
