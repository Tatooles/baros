import SwiftUI

struct AccountSignInButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Sign in", systemImage: "person.crop.circle.badge.plus")
                .font(.system(size: 14, weight: .bold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(AppTheme.brandAccentGradient)
                .foregroundStyle(AppTheme.onBrandAccent)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
