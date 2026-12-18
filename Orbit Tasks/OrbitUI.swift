import SwiftUI

enum OrbitUI {
    static let barCornerRadius: CGFloat = 16
    static let cardCornerRadius: CGFloat = 14
    static let heroCornerRadius: CGFloat = 24
}

extension View {
    func orbitBarStyle() -> some View {
        self
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: OrbitUI.barCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OrbitUI.barCornerRadius, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 1)
            )
    }

    func orbitCardStyle() -> some View {
        self
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: OrbitUI.cardCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OrbitUI.cardCornerRadius, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 1)
            )
    }

    func orbitHeroCardStyle() -> some View {
        self
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: OrbitUI.heroCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OrbitUI.heroCornerRadius, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 1)
            )
    }

    func orbitScreenChrome() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(
                LinearGradient(
                    colors: [Color.black.opacity(0.08), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            )
    }
}

struct OrbitStatPill: View {
    let label: String
    let value: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule(style: .continuous))
    }
}

struct OrbitFocusHeader: View {
    let title: String
    let subtitle: String
    let pills: [OrbitStatPill]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.weight(.bold))
                .fontDesign(.rounded)

            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(pills.enumerated()), id: \.offset) { item in
                        item.element
                    }
                }
            }
        }
        .orbitHeroCardStyle()
    }
}
