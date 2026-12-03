import SwiftUI

/// A clearly visible label saying where the map's data comes from (fictional, floor plans,
/// surveyed), with the map's disclaimer. Shown on every route screen.
struct DemoDataBanner: View {
    let map: CampusMap
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(map.dataStatus.displayName)
                    .font(.headline)
            } icon: {
                Image(systemName: map.dataStatus.needsOnSiteCheck ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                    .foregroundStyle(map.dataStatus.needsOnSiteCheck ? .orange : .green)
            }

            if !compact {
                Text(map.disclaimer)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        // Read as one VoiceOver element, so the warning is never skipped piecemeal.
        .accessibilityElement(children: .combine)
    }

}
