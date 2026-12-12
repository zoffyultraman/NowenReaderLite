import SwiftUI

// MARK: - 统一几何圆角（遵循 Apple 同心圆角规范）

enum AppRadius {
    static let card: CGFloat = 16
    static let continueCard: CGFloat = 18
    static let cover: CGFloat = 10
    static let smallCover: CGFloat = 8
    static let control: CGFloat = 12
    static let badge: CGFloat = 6
}

// MARK: - iOS 26+ Liquid Glass 与 iOS 17–25 材质兼容扩展

extension View {
    /// 悬浮胶囊控件：iOS 26+ 使用原生 Liquid Glass，iOS 17–25 回退为 ultraThinMaterial。
    @ViewBuilder
    func liquidGlassCapsule(interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                self.glassEffect(.regular, in: .capsule)
            }
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(Color(uiColor: .separator).opacity(0.28), lineWidth: 0.5)
                }
        }
    }

    /// 悬浮圆角面板控件：iOS 26+ 使用原生 Liquid Glass，iOS 17–25 回退为 ultraThinMaterial + 柔阴影。
    @ViewBuilder
    func liquidGlassRoundedRect(
        cornerRadius: CGFloat = AppRadius.card,
        interactive: Bool = false,
        darkMode: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            self
                .background(
                    .ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color(uiColor: .separator).opacity(0.28), lineWidth: 0.5)
                }
                .shadow(color: Color.black.opacity(darkMode ? 0.35 : 0.12), radius: 8, y: 3)
        }
    }

    /// 底部 Tab Bar 样式：iOS 26+ 释放原生 Liquid Glass 与滚动自动收起；iOS 17–25 保持 regularMaterial。
    @ViewBuilder
    func adaptiveTabBarStyle() -> some View {
        if #available(iOS 26.0, *) {
            self.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
                .toolbarBackground(.regularMaterial, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
    }

    /// 统一的 3:4 作品封面修饰（超椭圆圆角 + 0.5pt 细描边 + 轻度投影）。
    func bookCoverCardChrome(cornerRadius: CGFloat = AppRadius.cover) -> some View {
        self
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.28), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
    }
}

// MARK: - 克制的封面角标胶囊（支持 Dynamic Type）

struct CoverBadgePill: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .minimumScaleFactor(0.82)
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                (tint ?? Color.black).opacity(tint == nil ? 0.58 : 0.78),
                in: Capsule()
            )
    }
}

// MARK: - 书架 / 收藏初次加载骨架占位

struct CoverShelfSkeletonGrid: View {
    let columns: [GridItem]
    var itemCount: Int = 6

    var body: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(0..<itemCount, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: AppRadius.cover, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemFill))
                        .aspectRatio(3 / 4, contentMode: .fit)

                    Text("占位作品标题名称")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)

                    Text("未读 · 0%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .redacted(reason: .placeholder)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
