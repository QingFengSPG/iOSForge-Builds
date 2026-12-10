import SwiftUI
import UIKit

// MARK: - Extensible Private Module Registry

enum HiddenModuleDestination: Hashable {
    case shortVideo
    // 后续追加新隐藏板块时，在此添加枚举分支并在 HiddenModuleRegistry.destinationView 中绑定目标页面即可
}

struct HiddenModuleEntry: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let badge: String
    let iconName: String
    let destination: HiddenModuleDestination
}

enum HiddenModuleRegistry {
    static let unlockCode = "8888"

    static let allModules: [HiddenModuleEntry] = [
        HiddenModuleEntry(
            id: "short_video",
            title: "短视频",
            subtitle: "短剧 · 漫剧 · 原创 · 吃瓜精选",
            badge: "已接入",
            iconName: "play.square.stack.fill",
            destination: .shortVideo
        )
    ]

    @ViewBuilder
    static func destinationView(for destination: HiddenModuleDestination) -> some View {
        switch destination {
        case .shortVideo:
            ShortVideoHomeView()
        }
    }
}

// MARK: - Feedback View (Gateway to Exclusive Hub via Code 8888)

struct FeedbackView: View {
    private let categories = ["问题反馈", "功能建议", "播放异常", "其他"]

    @State private var selectedCategory: String = "问题反馈"
    @State private var feedbackText: String = ""
    @State private var contactText: String = ""
    @State private var statusMessage: String?
    @State private var navigateToHiddenHub: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 反馈分类选择
                VStack(alignment: .leading, spacing: 8) {
                    Text("反馈类型")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.leading, 4)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(categories, id: \.self) { category in
                                let active = selectedCategory == category
                                Button {
                                    selectedCategory = category
                                } label: {
                                    Text(category)
                                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                                        .foregroundColor(active ? AppTheme.emerald : .primary.opacity(0.85))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(active ? AppTheme.emeraldSoftFill : AppTheme.card, in: Capsule())
                                        .overlay(
                                            Capsule().stroke(
                                                active ? AppTheme.emerald : AppTheme.hairline,
                                                lineWidth: active ? 1.0 : 0.8
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // 反馈内容输入
                VStack(alignment: .leading, spacing: 8) {
                    Text("反馈内容")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.leading, 4)

                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $feedbackText)
                            .font(.subheadline)
                            .frame(minHeight: 140)
                            .padding(10)

                        if feedbackText.isEmpty {
                            Text("请详细描述您遇到的问题或改进建议...")
                                .font(.subheadline)
                                .foregroundColor(.secondary.opacity(0.65))
                                .padding(.horizontal, 15)
                                .padding(.vertical, 18)
                                .allowsHitTesting(false)
                        }
                    }
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 0.8)
                    )
                }

                // 联系方式（选填）
                VStack(alignment: .leading, spacing: 8) {
                    Text("联系方式（选填）")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.leading, 4)

                    TextField("邮箱 / Telegram / 微信号", text: $contactText)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(AppTheme.hairline, lineWidth: 0.8)
                        )
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.emerald)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }

                Button(action: submitFeedback) {
                    Text("提交反馈")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(AppTheme.primaryPillText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(AppTheme.primaryPillFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(16)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .background(
            NavigationLink(
                destination: HiddenModulesHubView(),
                isActive: $navigateToHiddenHub,
                label: { EmptyView() }
            )
            .hidden()
        )
        .navigationTitle("意见反馈")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func submitFeedback() {
        let trimmed = feedbackText.trimmingCharacters(in: .whitespacesAndNewlines)
        dismissKeyboard()

        if trimmed == HiddenModuleRegistry.unlockCode {
            feedbackText = ""
            statusMessage = nil
            navigateToHiddenHub = true
            return
        }

        guard !trimmed.isEmpty else {
            statusMessage = "请先输入反馈内容后再提交"
            return
        }

        feedbackText = ""
        contactText = ""
        statusMessage = "感谢您的反馈，我们已收到建议！"
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

// MARK: - Exclusive Private Hub (Extensible Modules Container)

struct HiddenModulesHubView: View {
    private let modules = HiddenModuleRegistry.allModules

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 顶部概览卡
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AppTheme.emeraldSoftFill)
                            .frame(width: 38, height: 38)
                            .overlay(
                                Image(systemName: "square.grid.2x2.fill")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundColor(AppTheme.emerald)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("专属功能空间")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundColor(.primary)
                            Text("已装载 \(modules.count) 个扩展板块")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()
                    }
                }
                .padding(16)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 0.8)
                )

                // 已注册板块网格（支持无缝扩容）
                VStack(alignment: .leading, spacing: 10) {
                    Text("全部板块")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.leading, 4)

                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(modules) { entry in
                            NavigationLink {
                                HiddenModuleRegistry.destinationView(for: entry.destination)
                            } label: {
                                moduleCard(entry)
                            }
                            .buttonStyle(.plain)
                        }

                        // 预留扩展槽位卡
                        extensiblePlaceholderCard
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .navigationTitle("专属中心")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func moduleCard(_ entry: HiddenModuleEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.emeraldSoftFill)
                    .frame(width: 44, height: 44)
                    .overlay(
                        Image(systemName: entry.iconName)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(AppTheme.emerald)
                    )

                Spacer()

                Text(entry.badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(AppTheme.emerald)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppTheme.emeraldSoftFill, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.primary)

                Text(entry.subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            HStack {
                Spacer()
                HStack(spacing: 3) {
                    Text("进入")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundColor(AppTheme.emerald)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }

    private var extensiblePlaceholderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.canvas)
                .frame(width: 44, height: 44)
                .overlay(
                    Image(systemName: "plus.square.dashed")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(.secondary.opacity(0.7))
                )

            VStack(alignment: .leading, spacing: 4) {
                Text("待扩展板块")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.secondary)

                Text("支持后续按模块注册接入新频道")
                    .font(.caption)
                    .foregroundColor(.secondary.opacity(0.75))
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.card.opacity(0.65), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.hairline, style: StrokeStyle(lineWidth: 0.9, dash: [5, 4]))
        )
    }
}
