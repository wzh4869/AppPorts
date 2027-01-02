import SwiftUI

enum AppSettingsStyle {
    static let canvasBackground = AppSurfaceColors.canvas
    static let background = AppSurfaceColors.content
    static let border = Color(nsColor: .separatorColor).opacity(0.7)
    static let success = Color.green
    static let warning = Color.orange
    static let error = Color.red
    static let gap: CGFloat = 16
    static let contentInset: CGFloat = 24
    static let panelInset: CGFloat = 16
    static let sectionGap: CGFloat = 12
    static let rowGap: CGFloat = 8
    static let relatedGap: CGFloat = 4
    static let minimumColumnWidth: CGFloat = 350
    static let maxContentWidth: CGFloat = 760
    static let groupSpacing: CGFloat = 18
    static let rowHorizontalPadding: CGFloat = 16
    static let rowVerticalPadding: CGFloat = 11
    static let minimumRowHeight: CGFloat = 48
    static let applicationIconSize: CGFloat = 48
    static let bodyFont = Font.system(size: 13)
    static let controlSize = ControlSize.regular
    static let sectionFont = Font.system(size: 14, weight: .semibold)
    static let rowFont = Font.system(size: 13, weight: .medium)
    static let secondaryFont = Font.system(size: 12)
}

struct AppSettingsPanelStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(AppSettingsStyle.bodyFont)
            .controlSize(AppSettingsStyle.controlSize)
            .buttonStyle(.bordered)
            .padding(AppSettingsStyle.panelInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppSettingsStyle.background)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

struct AppSettingsCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .font(AppSettingsStyle.bodyFont)
        .controlSize(AppSettingsStyle.controlSize)
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppSettingsStyle.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct AppSettingsGroup<HeaderAccessory: View, Content: View>: View {
    let title: String
    let badge: String?
    let headerAccessory: HeaderAccessory
    let content: Content

    init(
        title: String,
        badge: String? = nil,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.badge = badge
        self.headerAccessory = headerAccessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: AppSettingsStyle.rowGap) {
                HStack(alignment: .center, spacing: 6) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let badge, !badge.isEmpty {
                        AppInlineBadge(text: badge)
                    }
                }
                Spacer(minLength: 8)
                headerAccessory
                    .multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, 4)

            AppSettingsCard {
                content
            }
        }
        .font(AppSettingsStyle.bodyFont)
        .controlSize(AppSettingsStyle.controlSize)
        .buttonStyle(.bordered)
    }
}

extension AppSettingsGroup where HeaderAccessory == EmptyView {
    init(title: String, badge: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, badge: badge, headerAccessory: { EmptyView() }, content: content)
    }
}

struct AppInlineBadge: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Color.primary.opacity(0.065))
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
    }
}

struct AppSettingsRow<Control: View>: View {
    let title: String
    var badge: String? = nil
    let detail: String
    var alignment: VerticalAlignment = .center
    let control: Control

    init(
        title: String,
        badge: String? = nil,
        detail: String = "",
        alignment: VerticalAlignment = .center,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.badge = badge
        self.detail = detail
        self.alignment = alignment
        self.control = control()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: AppSettingsStyle.gap) {
            VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
                HStack(alignment: .center, spacing: 6) {
                    Text(title).font(AppSettingsStyle.rowFont)
                    if let badge, !badge.isEmpty {
                        AppInlineBadge(text: badge)
                    }
                }
                if !detail.isEmpty {
                    Text(detail)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            control
                .fixedSize()
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, AppSettingsStyle.rowVerticalPadding)
        .frame(minHeight: AppSettingsStyle.minimumRowHeight)
    }
}

struct AppSettingsToggle: View {
    let title: String
    var badge: String? = nil
    let detail: String
    @Binding var isOn: Bool

    private var accessibilityTitle: String {
        guard let badge, !badge.isEmpty else { return title }
        return "\(title) (\(badge))"
    }

    var body: some View {
        AppSettingsRow(title: title, badge: badge, detail: detail) {
            Toggle(accessibilityTitle, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityHint(detail)
        }
    }
}
