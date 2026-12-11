import SwiftUI

enum AppDialogTypography {
    static let title = AppTypography.sheetTitle
    static let body = AppTypography.body
}

extension View {
    func appDialogTypography() -> some View {
        font(AppDialogTypography.body)
            .controlSize(.regular)
    }
}
