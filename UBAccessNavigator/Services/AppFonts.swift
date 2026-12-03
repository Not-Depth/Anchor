import CoreText
import Foundation

/// Fonts bundled with the app.
///
/// Chewy (by Font Diner, Apache License 2.0, see Resources/Fonts/LICENSE-Chewy.txt) is
/// used for the name on the launch animation. It is registered in code at launch, so it
/// doesn't need an entry in Info.plist.
enum AppFonts {
    /// PostScript name of Chewy, for `Font.custom`.
    static let chewy = "Chewy-Regular"

    static func registerBundledFonts(in bundle: Bundle = .main) {
        // Xcode normally copies resources to the top of the bundle; also check Fonts/.
        guard let url = bundle.url(forResource: chewy, withExtension: "ttf")
            ?? bundle.url(forResource: chewy, withExtension: "ttf", subdirectory: "Fonts") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
}
