/**
 * [INPUT]: Bundle 元信息（版本/构建号）、NSApp.applicationIconImage、SystemOptionsStore 更新状态与官方 GitHub 链接
 * [OUTPUT]: FocusKey 原生 macOS Grouped Form「关于」页面，展示居中应用标识、版本/构建号、产品说明、复用状态的软件更新入口与真实项目链接
 * [POS]: 嵌入 SettingsController 的「关于」分区，直接复用 SystemOptionsStore，不复制更新状态或虚构联系信息
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import SwiftUI

struct AboutSettingsView: View {
    @ObservedObject var system: SystemOptionsStore

    private static let repoURL = URL(string: "https://github.com/GeekMai90/FocusKey")!
    private static let issuesURL = URL(string: "https://github.com/GeekMai90/FocusKey/issues")!
    private static let licenseURL = URL(string: "https://github.com/GeekMai90/FocusKey/blob/main/LICENSE")!

    private var buildNumber: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var versionLabel: String {
        if buildNumber.isEmpty {
            return "版本 \(AppVersion.current)"
        }
        return "版本 \(AppVersion.current) (\(buildNumber))"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 68, height: 68)
                        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                        .accessibilityHidden(true)

                    VStack(spacing: 3) {
                        Text(verbatim: "FocusKey")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)

                        Text(verbatim: versionLabel)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Text("轻量的 macOS 菜单栏应用快捷启动器与键盘辅助工具。\n支持全局热键呼出、聊天输入框聚焦、按键映射与按需屏幕按键显示。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
                .padding(.bottom, 6)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section {
                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: "软件更新",
                        subtitle: system.updateStatusText,
                        icon: "arrow.triangle.2.circlepath",
                        iconTint: system.isUpdateAvailable ? .accentColor : .secondary
                    )
                    Spacer(minLength: 12)
                    if system.isUpdateAvailable {
                        Button(system.updateButtonTitle) {
                            system.performUpdateAction()
                        }
                        .controlSize(.small)
                        .disabled(!system.updateButtonEnabled)
                        .adaptiveGlassButton(prominent: true)
                    } else {
                        Button(system.updateButtonTitle) {
                            system.performUpdateAction()
                        }
                        .controlSize(.small)
                        .disabled(!system.updateButtonEnabled)
                    }
                }
            } header: {
                Text("更新")
            }

            Section {
                AboutLinkRow(
                    title: "GitHub 仓库",
                    detail: "GeekMai90/FocusKey",
                    icon: "chevron.left.forwardslash.chevron.right",
                    url: Self.repoURL
                )
                AboutLinkRow(
                    title: "发行版本与更新日志",
                    detail: "GitHub Releases",
                    icon: "tag",
                    url: Updater.releasesPage
                )
                AboutLinkRow(
                    title: "问题反馈",
                    detail: "GitHub Issues",
                    icon: "exclamationmark.bubble",
                    url: Self.issuesURL
                )
                AboutLinkRow(
                    title: "开源协议",
                    detail: "MIT License",
                    icon: "doc.text",
                    url: Self.licenseURL
                )
            } header: {
                Text("项目与开源")
            } footer: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("• 运行环境：macOS 26 及以上（Apple Silicon / Intel），纯本地运行、按需授权。")
                    Text("• 版权信息：Copyright © 2026 GeekMai90 · MIT License")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

private struct AboutLinkRow: View {
    let title: String
    let detail: String
    let icon: String
    let url: URL

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 12) {
                SettingsRowLabel(title: title, subtitle: nil, icon: icon)
                Spacer(minLength: 12)
                Text(verbatim: detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("在浏览器中打开 \(url.absoluteString)")
    }
}
