//
//  PermissionStepGuideView.swift
//  AppPorts
//
//  macOS 27.3+ 系统设置跟随分步引导浮窗：左侧极简步骤说明与翻页，右侧按真实
//  macOS 27.3 系统界面绘制的 1:1 对照示意图。
//

import AppKit
import SwiftUI

struct PermissionStepGuideRootView: View {
    @ObservedObject var state: PermissionStepGuideState
    @ObservedObject private var languageManager = LanguageManager.shared
    let onClose: () -> Void

    var body: some View {
        PermissionStepGuideView(
            steps: state.steps,
            stepIndex: state.stepIndex,
            applicationURL: state.applicationURL,
            onSelectIndex: { next in
                withAnimation(.easeInOut(duration: 0.16)) {
                    state.select(index: next)
                }
            },
            onClose: onClose
        )
        .environment(\.locale, languageManager.locale)
        .environment(\.layoutDirection, languageManager.layoutDirection)
        .id(languageManager.language)
    }
}

struct PermissionStepGuideView: View {
    let steps: [PermissionGuideStep]
    let stepIndex: Int
    let applicationURL: URL
    let onSelectIndex: (Int) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedPath = false

    private var safeIndex: Int {
        guard !steps.isEmpty else { return 0 }
        return min(max(stepIndex, 0), steps.count - 1)
    }

    private var currentStep: PermissionGuideStep {
        steps.indices.contains(safeIndex) ? steps[safeIndex] : .fdaOpenPane
    }

    private var panelSurface: Color {
        colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : .white
    }

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(String(format: "步骤 %lld / %lld".localized, safeIndex + 1, max(steps.count, 1)))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 5) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { idx, _ in
                            Button {
                                onSelectIndex(idx)
                            } label: {
                                Circle()
                                    .fill(idx == safeIndex ? Color.accentColor : Color.primary.opacity(0.18))
                                    .frame(width: 6, height: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer(minLength: 4)

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("关闭引导".localized)
                }

                Spacer(minLength: 6)

                Text(currentStep.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)

                Text(currentStep.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)

                Spacer(minLength: 8)

                HStack(spacing: 10) {
                    if currentStep.showsCopyPathAction {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(applicationURL.path, forType: .string)
                            copiedPath = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                copiedPath = false
                            }
                        } label: {
                            Text(copiedPath ? "已复制应用路径".localized : "复制 AppPorts 路径".localized)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 6) {
                        Button {
                            onSelectIndex(safeIndex - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                                .frame(width: 20, height: 18)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(safeIndex <= 0)
                        .help("上一步".localized)

                        Button {
                            onSelectIndex(safeIndex + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .frame(width: 20, height: 18)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(safeIndex >= steps.count - 1)
                        .help("下一步".localized)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            AuthenticMacOS273Illustration(step: currentStep, applicationURL: applicationURL)
                .frame(width: 244, height: 138)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(panelSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        )
        .onChange(of: safeIndex) { _ in
            copiedPath = false
        }
    }
}

// MARK: - 1:1 macOS 27.3 系统界面对照示意图

private struct AuthenticMacOS273Illustration: View {
    let step: PermissionGuideStep
    let applicationURL: URL
    @Environment(\.colorScheme) private var colorScheme

    private var wellColor: Color {
        colorScheme == .dark
            ? Color(.sRGB, red: 46 / 255, green: 48 / 255, blue: 52 / 255, opacity: 1)
            : Color(.sRGB, red: 245 / 255, green: 245 / 255, blue: 247 / 255, opacity: 1)
    }

    private var cardColor: Color {
        colorScheme == .dark
            ? Color(.sRGB, red: 54 / 255, green: 56 / 255, blue: 60 / 255, opacity: 1)
            : .white
    }

    private var buttonFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.065)
    }

    private var appIcon: NSImage {
        NSWorkspace.shared.icon(forFile: applicationURL.path)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(wellColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                )

            switch step {
            case .fdaOpenPane:
                privacyListSchematic
            case .fdaAddApp:
                permissionListWithPlusSchematic(paneTitle: "完全磁盘访问权限".localized)
            case .fdaChooseBypass:
                chooseFoldersSheetSchematic
            case .fdaConfirmItems:
                bypassReviewSheetSchematic
            case .fdaQuitReopen:
                quitReopenAlertSchematic
            case .appManagementAddApp:
                permissionListWithPlusSchematic(paneTitle: "App 管理".localized)
            case .appManagementConfirm:
                appManagementToggleSchematic
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    // FDA 第 1 步：隐私与安全分组列表
    private var privacyListSchematic: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.6))
                Text("隐私与安全".localized)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 2)

            VStack(spacing: 0) {
                settingsListRow(
                    symbol: "keyboard",
                    badgeColor: Color(.sRGB, red: 142 / 255, green: 142 / 255, blue: 147 / 255, opacity: 1),
                    title: "输入监控".localized,
                    selected: false
                )
                Divider().padding(.leading, 30)
                settingsListRow(
                    symbol: "internaldrive.fill",
                    badgeColor: Color(.sRGB, red: 142 / 255, green: 142 / 255, blue: 147 / 255, opacity: 1),
                    title: "完全磁盘访问权限".localized,
                    selected: true
                )
                Divider().padding(.leading, 30)
                settingsListRow(
                    symbol: "hand.raised.fill",
                    badgeColor: Color(.sRGB, red: 10 / 255, green: 132 / 255, blue: 255 / 255, opacity: 1),
                    title: "App 管理".localized,
                    selected: false
                )
            }
            .background(cardColor)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
        .padding(10)
    }

    private func settingsListRow(symbol: String, badgeColor: Color, title: String, selected: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(selected ? Color.white.opacity(0.24) : badgeColor,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))

            Text(title)
                .font(.system(size: 10, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .white : .primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(selected ? .white.opacity(0.9) : .secondary.opacity(0.55))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(selected ? Color.accentColor : Color.clear)
    }

    // FDA 第 2 步 / App 管理第 1 步：列表 + 左下角 + / - 按钮条
    private func permissionListWithPlusSchematic(paneTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(paneTitle)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 2)

            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 15, height: 15)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.primary.opacity(0.16))
                        .frame(width: 58, height: 6)
                    Spacer()
                    miniToggle(on: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)

                Divider().padding(.leading, 30)

                HStack(spacing: 7) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 15, height: 15)
                        .clipShape(RoundedRectangle(cornerRadius: 3.5))
                    Text(verbatim: "AppPorts")
                        .font(.system(size: 10, weight: .medium))
                    Spacer()
                    miniToggle(on: false)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
            }
            .background(cardColor)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )

            HStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(cardColor)
                        .frame(width: 22, height: 18)
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 1.6)
                )

                Divider().frame(height: 12).padding(.horizontal, 2)

                Image(systemName: "minus")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 18)
                    .background(cardColor, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

                Text("点此处添加 AppPorts".localized)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .padding(.leading, 8)
                Spacer()
            }
        }
        .padding(10)
    }

    // App 管理第 2 步：确认开关已开启
    private var appManagementToggleSchematic: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("App 管理".localized)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 2)

            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    Text(verbatim: "AppPorts")
                        .font(.system(size: 10.5, weight: .semibold))
                    Spacer()
                    miniToggle(on: true)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.2)
                                .padding(-2)
                        )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }
            .background(cardColor)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )

            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
                Text("确认开关已开启".localized)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 2)
        }
        .padding(10)
    }

    private func miniToggle(on: Bool) -> some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule()
                .fill(on ? Color.accentColor : Color.primary.opacity(0.16))
                .frame(width: 22, height: 12)
            Circle()
                .fill(Color.white)
                .frame(width: 10, height: 10)
                .padding(1)
                .shadow(color: .black.opacity(0.15), radius: 0.8, y: 0.5)
        }
    }

    // FDA 第 3 步：1:1 对照真实 macOS 27.3 横向分流弹窗（左下「绕过系统保护」，右下「取消」+ 蓝色「选取文件夹」）
    private var chooseFoldersSheetSchematic: some View {
        VStack(spacing: 0) {
            VStack(spacing: 5) {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text("为“AppPorts”选取可访问的文件夹以代替“完全磁盘访问权限”".localized)
                    .font(.system(size: 8.2, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.primary)

                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 132, height: 3.5)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 96, height: 3.5)
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 8)

            Divider()

            HStack(spacing: 5) {
                HStack(spacing: 2.5) {
                    Text("绕过系统保护".localized)
                        .font(.system(size: 8.2, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "cursorarrow.click")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(buttonFill, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                )

                Spacer(minLength: 4)

                Text("取消".localized)
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(buttonFill, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))

                Text("选取文件夹".localized)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor.opacity(0.45),
                                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
        }
        .frame(width: 224)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.08), radius: 6, y: 2)
    }

    // FDA 第 4 步：1:1 对照真实 macOS 27.3 风险复核弹窗（红八角感叹号 + 3 张锁卡片 + 左下红字「打开完全磁盘访问」）
    private var bypassReviewSheetSchematic: some View {
        VStack(spacing: 4.5) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 14))
                .foregroundStyle(.red)

            Text("Mac 将无法保护你的数据不被“AppPorts”访问。".localized)
                .font(.system(size: 7.8, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(.primary)

            VStack(spacing: 3) {
                bypassReviewRow(text: "读取、更改、删除和导出所有数据".localized, unlocked: true)
                bypassReviewRow(text: "查看隐藏和最近删除的照片".localized, unlocked: false)
                bypassReviewRow(text: "查看历史记录并浏览网站".localized, unlocked: false)
            }

            HStack {
                Text("打开完全磁盘访问".localized)
                    .font(.system(size: 8.2, weight: .semibold))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.8)
                    .background(buttonFill, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.75), lineWidth: 1.2)
                    )

                Spacer()

                Text("取消".localized)
                    .font(.system(size: 8.2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.8)
                    .background(buttonFill, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            }
            .padding(.top, 1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(width: 224)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.08), radius: 6, y: 2)
    }

    private func bypassReviewRow(text: String, unlocked: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: unlocked ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 8))
                .foregroundStyle(unlocked ? .red : .secondary)
                .frame(width: 11)
            Text(text)
                .font(.system(size: 7.8, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(unlocked ? "撤销".localized : "好".localized)
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(unlocked ? .secondary : .primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(buttonFill, in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .strokeBorder(unlocked ? Color.clear : Color.accentColor, lineWidth: 1)
                )
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
        .background(wellColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    // FDA 第 5 步：退出并重新打开确认弹窗
    private var quitReopenAlertSchematic: some View {
        VStack(spacing: 6) {
            Image(nsImage: appIcon)
                .resizable()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            Text("退出并重新打开“AppPorts”以允许完全访问磁盘".localized)
                .font(.system(size: 8.8, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            Text("若要完成打开完全磁盘访问，请退出并重新打开 App。".localized)
                .font(.system(size: 7.6))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            HStack(spacing: 6) {
                Text("稍后退出".localized)
                    .font(.system(size: 8.8, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(buttonFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                Text("现在退出".localized)
                    .font(.system(size: 8.8, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 210)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.08), radius: 6, y: 2)
    }
}
