import SwiftUI
import UIKit

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var uiStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppearanceManager {
    private static let defaultsKey = "qf_appearance_mode"

    static var currentMode: AppAppearanceMode {
        get {
            let raw = UserDefaults.standard.string(forKey: defaultsKey) ?? AppAppearanceMode.system.rawValue
            return AppAppearanceMode(rawValue: raw) ?? .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            applyToAllWindows(newValue)
        }
    }

    static func applyToAllWindows(_ mode: AppAppearanceMode = currentMode) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = mode.uiStyle
            }
        }
    }
}

enum AppTheme {
    static let emeraldUI = UIColor(red: 20.0 / 255.0, green: 184.0 / 255.0, blue: 122.0 / 255.0, alpha: 1.0)
    static let emerald = Color(emeraldUI)

    static let canvasUI = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 13.0 / 255.0, green: 16.0 / 255.0, blue: 20.0 / 255.0, alpha: 1.0)
            : UIColor(red: 245.0 / 255.0, green: 246.0 / 255.0, blue: 248.0 / 255.0, alpha: 1.0)
    }
    static let canvas = Color(canvasUI)

    static let cardUI = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 24.0 / 255.0, green: 27.0 / 255.0, blue: 32.0 / 255.0, alpha: 1.0)
            : UIColor.white
    }
    static let card = Color(cardUI)

    static let hairlineUI = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 42.0 / 255.0, green: 47.0 / 255.0, blue: 55.0 / 255.0, alpha: 1.0)
            : UIColor(red: 230.0 / 255.0, green: 233.0 / 255.0, blue: 238.0 / 255.0, alpha: 1.0)
    }
    static let hairline = Color(hairlineUI)

    static let emeraldSoftFillUI = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 20.0 / 255.0, green: 184.0 / 255.0, blue: 122.0 / 255.0, alpha: 0.18)
            : UIColor(red: 20.0 / 255.0, green: 184.0 / 255.0, blue: 122.0 / 255.0, alpha: 0.10)
    }
    static let emeraldSoftFill = Color(emeraldSoftFillUI)

    static let primaryPillFillUI = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 240.0 / 255.0, green: 242.0 / 255.0, blue: 245.0 / 255.0, alpha: 1.0)
            : UIColor(red: 21.0 / 255.0, green: 24.0 / 255.0, blue: 28.0 / 255.0, alpha: 1.0)
    }
    static let primaryPillFill = Color(primaryPillFillUI)

    static let primaryPillTextUI = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 17.0 / 255.0, green: 20.0 / 255.0, blue: 24.0 / 255.0, alpha: 1.0)
            : UIColor.white
    }
    static let primaryPillText = Color(primaryPillTextUI)
}

// MARK: - Editorial Top Page Header

struct QFPageHeader<Trailing: View>: View {
    let iconName: String
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: () -> Trailing

    init(
        iconName: String,
        title: String,
        subtitle: String = "",
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.iconName = iconName
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.card)
                .frame(width: 36, height: 36)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 0.8)
                )
                .overlay(
                    Image(systemName: iconName)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.primary)
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.primary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            HStack(spacing: 16) {
                trailing()
            }
            .font(.system(size: 18, weight: .regular))
            .foregroundColor(.primary.opacity(0.82))
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}
