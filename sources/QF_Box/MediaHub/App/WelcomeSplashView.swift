import SwiftUI

struct WelcomeSplashView: View {
    let onFinish: () -> Void

    @State private var appeared = false
    @State private var isDismissing = false

    var body: some View {
        ZStack {
            AppTheme.canvas.ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                VStack(spacing: 18) {
                    ZStack(alignment: .topTrailing) {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(AppTheme.card)
                            .frame(width: 86, height: 86)
                            .overlay(
                                Image("AppLogo")
                                    .resizable()
                                    .scaledToFit()
                                    .padding(8)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .stroke(AppTheme.hairline, lineWidth: 1)
                            )

                        Circle()
                            .fill(AppTheme.emerald)
                            .frame(width: 11, height: 11)
                            .offset(x: -7, y: 7)
                    }

                    VStack(spacing: 6) {
                        Text("QF盒子")
                            .tracking(0.6)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(.primary)

                        Text("影视 · 短视频 · 音乐 · 阅读")
                            .tracking(1.4)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                }
                .scaleEffect(appeared ? 1.0 : 0.94)
                .opacity(appeared ? 1.0 : 0.0)

                Spacer()

                VStack(spacing: 12) {
                    Button(action: dismissSplash) {
                        Text("进入 QF盒子")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.primaryPillText)
                            .padding(.horizontal, 28)
                            .padding(.vertical, 11)
                            .background(AppTheme.primaryPillFill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Text("v1.0.0")
                        .font(.caption2)
                        .foregroundColor(.secondary.opacity(0.75))
                }
                .opacity(appeared ? 1.0 : 0.0)
                .padding(.bottom, 44)
            }
        }
        .opacity(isDismissing ? 0.0 : 1.0)
        .onAppear {
            withAnimation(.easeOut(duration: 0.45)) {
                appeared = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.35) {
                dismissSplash()
            }
        }
    }

    private func dismissSplash() {
        guard !isDismissing else { return }
        withAnimation(.easeInOut(duration: 0.28)) {
            isDismissing = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            onFinish()
        }
    }
}

#if DEBUG
struct WelcomeSplashView_Previews: PreviewProvider {
    static var previews: some View {
        WelcomeSplashView {}
    }
}
#endif
