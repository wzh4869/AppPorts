import AppKit
import Combine
import SwiftUI

/// A separate, reusable window also works when the main window is closed (macOS 12+).
@MainActor
final class AboutWindowController: NSWindowController {
    static let shared = AboutWindowController()
    private var languageObserver: AnyCancellable?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 520, height: 480)
        window.contentView = NSHostingView(rootView: AboutWindowContent().modifier(AppGlassThemeEnvironmentModifier()))
        window.title = Self.windowTitle()
        window.center()
        languageObserver = LanguageManager.shared.$language
            .receive(on: RunLoop.main)
            .sink { [weak window] _ in
                window?.title = Self.windowTitle()
            }
    }

    required init?(coder: NSCoder) { nil }

    nonisolated static func windowTitle() -> String {
        "关于 AppPorts...".localized
            .replacingOccurrences(of: "...", with: "")
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "⠲⠲⠲", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    func present() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct AboutWindowContent: View {
    @ObservedObject private var languageManager = LanguageManager.shared

    var body: some View {
        AboutView()
            .environment(\.locale, languageManager.locale)
            .environment(\.layoutDirection, languageManager.layoutDirection)
    }
}

struct AboutView: View {
    @StateObject private var contributorsViewModel = ContributorsViewModel()
    @StateObject private var sponsorsViewModel = SponsorsViewModel()
    @ObservedObject private var languageManager = LanguageManager.shared
    @State private var linkLabelWidth: CGFloat = 92

    private var version: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return String(format: "Version %@".localized, "\(version) (\(build))")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSettingsStyle.groupSpacing) {
                HStack(spacing: 18) {
                    AppPortsBrandIconView()
                        .frame(width: 72, height: 72)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: "AppPorts")
                            .font(AppTypography.heroTitle)
                        Text("macOS 应用迁移工具".localized)
                            .font(AppTypography.body)
                            .foregroundStyle(.secondary)
                        Text(version)
                            .font(AppTypography.meta)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 0)
                }
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                        .fill(AppSurfaceColors.content)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(AppPalette.hairline, lineWidth: 1)
                )

                AppSettingsGroup(title: "项目".localized) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("将应用和数据迁移到外部存储，保留本地入口，释放磁盘空间。".localized)
                            .font(AppTypography.secondary)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 8) {
                            AboutLinkRow(label: "项目地址".localized, title: "GitHub 上的 AppPorts".localized, url: "https://github.com/wzh4869/AppPorts", labelWidth: linkLabelWidth)
                            AboutLinkRow(label: "官方网站".localized, title: "appports.shimoko.com", url: "https://appports.shimoko.com/", labelWidth: linkLabelWidth)
                            AboutLinkRow(label: "用户文档".localized, title: "docs-appports.shimoko.com", url: DocumentationLink.homeURL().absoluteString, labelWidth: linkLabelWidth)
                            AboutLinkRow(label: "发布".localized, title: "GitHub Releases", url: "https://github.com/wzh4869/AppPorts/releases", labelWidth: linkLabelWidth)
                        }
                        .onPreferenceChange(AboutLinkLabelWidthKey.self) { measured in
                            if measured > 0 {
                                linkLabelWidth = min(max(92, measured), 220)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                AppSettingsGroup(title: "项目贡献者".localized) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 10) {
                        ForEach(contributorsViewModel.contributors) { contributor in
                            if let url = contributor.profileURL {
                                Link(destination: url) {
                                    Text(verbatim: contributor.name)
                                        .font(AppTypography.secondary)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                AppSettingsGroup(title: "赞助者".localized) {
                    VStack(alignment: .leading, spacing: 12) {
                        if sponsorsViewModel.isLoading {
                            ProgressView().controlSize(.small)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 10) {
                            ForEach(Array(sponsorsViewModel.sponsors.enumerated()), id: \.offset) { _, sponsor in
                                if let url = sponsor.profileURL {
                                    Link(destination: url) {
                                        Text(verbatim: sponsor.name)
                                            .font(AppTypography.secondary)
                                    }
                                    .fixedSize(horizontal: false, vertical: true)
                                } else {
                                    Text(verbatim: sponsor.name)
                                        .font(AppTypography.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        Link(destination: DocumentationLink.url(page: "sponsor")) {
                            Text("赞助 AppPorts".localized)
                                .font(AppTypography.secondaryMedium)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                AppSettingsGroup(title: "版权与许可".localized) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: "© 2025–2026 shimoko.com")
                            .font(AppTypography.secondary)
                            .foregroundStyle(.secondary)
                        Link(destination: URL(string: "https://github.com/wzh4869/AppPorts/blob/main/LICENSE")!) {
                            Text(verbatim: "Apache License 2.0")
                                .font(AppTypography.secondary)
                        }
                        Link(destination: DocumentationLink.url(page: "licenses")) {
                            Text("开放源代码许可证".localized)
                                .font(AppTypography.secondary)
                        }
                        Link(destination: DocumentationLink.url(page: "privacy")) {
                            Text("隐私政策".localized)
                                .font(AppTypography.secondary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(AppSettingsStyle.contentInset)
            .frame(maxWidth: AppSettingsStyle.maxContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(AppSurfaceColors.canvas)
        .task { contributorsViewModel.loadIfNeeded() }
        .task { sponsorsViewModel.loadIfNeeded() }
    }
}

private struct AboutLinkLabelWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct AboutLinkRow: View {
    let label: String
    let title: String
    let url: String
    let labelWidth: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label)
                .font(AppTypography.secondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: AboutLinkLabelWidthKey.self, value: proxy.size.width)
                    }
                )
                .frame(minWidth: labelWidth, alignment: .leading)
            Link(destination: URL(string: url)!) {
                Text(verbatim: title)
                    .font(AppTypography.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
