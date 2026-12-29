import BarosCore
import SwiftUI

struct WhatsNewSheet: View {
    let sheetID: WhatsNewSheetID
    let onDismiss: () -> Void

    var body: some View {
        switch sheetID {
        case .version1_6:
            WhatsNewVersion1_6View(onDismiss: onDismiss)
        }
    }
}
