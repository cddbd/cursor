import SwiftUI

struct PosterView: View {
    let drama: Drama
    var ratio: CGFloat = 0.7
    /// Shown on the placeholder instead of repeating the title below the poster.
    var placeholderText: String? = nil
    @EnvironmentObject private var model: AppModel
    var body: some View {
        GeometryReader { geometry in
            AsyncImage(url: URL(string: drama.coverURL)) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else { placeholder }
            }
            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }
        .aspectRatio(ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .accessibilityHidden(true)
    }
}

extension PosterView {
    /// No-cover placeholder: a title-seeded gradient with a glass play mark and
    /// the release label, so a grid of unreleased works still reads as posters.
    private var placeholder: some View {
        let seed = drama.title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }
        let hue = Double(seed) / 360
        return ZStack {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.42, brightness: 0.30),
                                    Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1),
                                          saturation: 0.55, brightness: 0.16)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(.white.opacity(0.10)).frame(width: 86, height: 86)
                .offset(x: 34, y: -44)
            Circle().fill(.white.opacity(0.07)).frame(width: 56, height: 56)
                .offset(x: -38, y: 52)
            VStack(spacing: 9) {
                Image(systemName: "play.fill").font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(.white.opacity(0.16), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.28), lineWidth: 1))
                Text(placeholderText ?? "即将上线").font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.88)).lineLimit(2)
                    .multilineTextAlignment(.center)
            }.padding(.horizontal, 10)
        }
    }
}

/// Press feedback: quick squash, springy rebound. Never delays the action.
struct PressSpringButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

struct DramaPoster: View {
    let drama: Drama
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            PosterView(drama: drama)
                .overlay(alignment: .bottomTrailing) {
                    if drama.episodeCount > 0 { Text("全 \(drama.episodeCount) 集").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 4).background(.black.opacity(0.62), in: Capsule()).padding(7) }
                }
            Text(drama.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(model.appearance.ink).lineLimit(2, reservesSpace: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Library and account lists use the 剧场 grid: three posters across on a phone, more on wider screens such as
/// the unfolded iPhone Duo, so posters keep a phone-like size instead of stretching.
let threePosterColumns = [GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 12, alignment: .top)]

struct LibraryPosterCell: View {
    let drama: Drama
    var subtitle: String?
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DramaPoster(drama: drama)
            if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(model.appearance.accent).lineLimit(1) }
        }
    }
}

struct SearchEntry: View {
    var title = "搜索剧名，发现好故事"
    @EnvironmentObject private var model: AppModel
    var body: some View {
        NavigationLink { SearchView() } label: {
            HStack(spacing: 10) { Image(systemName: "magnifyingglass").font(.body.weight(.medium)); Text(title).font(.subheadline); Spacer(); Text("搜索").font(.caption.weight(.semibold)) }
                .foregroundStyle(model.appearance.muted).padding(.horizontal, 16).frame(minHeight: 48).background(model.appearance.soft, in: Capsule())
        }.buttonStyle(.plain).accessibilityLabel("搜索短剧")
    }
}

struct FailureView: View {
    let message: String
    let retry: () -> Void
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 27)).foregroundStyle(model.appearance.muted)
            Text(message).font(.subheadline).foregroundStyle(model.appearance.muted).multilineTextAlignment(.center).textSelection(.enabled)
            Button("重新加载", action: retry).buttonStyle(.borderedProminent).tint(model.appearance.accent)
        }.frame(maxWidth: .infinity).padding(24).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 38, weight: .light)).foregroundStyle(model.appearance.accent.opacity(0.7))
            Text(title).font(.headline).foregroundStyle(model.appearance.ink)
            Text(message).font(.subheadline).foregroundStyle(model.appearance.muted).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 46).padding(.horizontal, 20)
    }
}

struct LoadMoreView: View {
    @ObservedObject var loader: CatalogLoader
    /// Retries a failed page; the list requests the others itself while scrolling (`CatalogLoader.itemAppeared`).
    let action: () -> Void
    var body: some View {
        Group {
            if loader.isLoading { ProgressView(loader.error ?? "正在寻找好故事…").frame(maxWidth: .infinity).padding(20) }
            else if let error = loader.error { FailureView(message: error, retry: action) }
            else if loader.hasMore { ProgressView().frame(maxWidth: .infinity).padding(20) }
            else if !loader.dramas.isEmpty { Text("已经看到最后一部了").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(20) }
        }
    }
}

struct ChoiceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(selected ? .semibold : .regular)).lineLimit(1)
                .foregroundStyle(selected ? model.appearance.accent : model.appearance.muted)
                .padding(.horizontal, 15).frame(minHeight: 42)
                .background(selected ? model.appearance.accent.opacity(0.1) : model.appearance.surface, in: Capsule())
                .overlay(Capsule().stroke(selected ? model.appearance.accent.opacity(0.35) : .clear, lineWidth: 1))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 长按临时加速的屏幕提示，沉浸信息流与全屏播放器共用；按住期间显示，松手淡出。
struct HoldSpeedBadge: View {
    var speed: Float = 2
    var locked = false
    var body: some View {
        let label = PlaybackSpeed.label(speed)
        Label(locked ? "已锁定 \(label)，上滑取消" : "\(label) 加速中，下滑锁定",
              systemImage: locked ? "lock.fill" : "forward.fill")
            .font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 13).padding(.vertical, 8).background(.black.opacity(0.5), in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(locked ? "已锁定 \(label) 倍速，上滑取消" : "\(label) 加速播放中，下滑锁定倍速")
    }
}

struct SectionHeading: View {
    let title: String
    var subtitle: String? = nil
    @EnvironmentObject private var model: AppModel
    var body: some View {
        HStack(alignment: .firstTextBaseline) { Text(title).font(.title3.bold()).foregroundStyle(model.appearance.ink); if let subtitle { Text(subtitle).font(.caption).foregroundStyle(model.appearance.muted) }; Spacer() }
    }
}

/// Compact in-content title row for tab roots, which hide the system navigation bar (its large title left a tall empty band).
struct TabHeader<Trailing: View>: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 12) { Text(title).font(.largeTitle.bold()).foregroundStyle(model.appearance.ink).accessibilityAddTraits(.isHeader); Spacer(minLength: 0); trailing }
    }
}
extension TabHeader where Trailing == EmptyView { init(title: String) { self.init(title: title) { EmptyView() } } }

struct HeaderIcon: View {
    @EnvironmentObject private var model: AppModel
    let symbol: String
    var body: some View { Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(model.appearance.accent).frame(width: 40, height: 40).background(model.appearance.surface, in: Circle()) }
}

extension View {
    @ViewBuilder
    func navigationDestination<Item: Hashable, Destination: View>(
        forItem item: Binding<Item?>,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        if #available(iOS 17.0, *) {
            navigationDestination(item: item, destination: destination)
        } else {
            navigationDestination(isPresented: Binding(
                get: { item.wrappedValue != nil },
                set: { if !$0 { item.wrappedValue = nil } }
            )) {
                if let value = item.wrappedValue { destination(value) }
            }
        }
    }

    func appBackground(_ theme: ThemeColors) -> some View { self.background(theme.background.ignoresSafeArea()).toolbarBackground(theme.background, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar) }
    /// Pages pushed from 我的 (settings, account) cover the tab bar, like Android's full-screen settings.
    func secondaryPage() -> some View { self.toolbar(.hidden, for: .tabBar) }
    /// Tab roots draw their own header; a zero-height inset keeps scrolled content from showing under the status bar.
    func tabRoot(_ theme: ThemeColors) -> some View {
        self.toolbar(.hidden, for: .navigationBar).safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0).background(theme.background) }
    }
}

/// Wrapping horizontal chip layout used by danmaku blocklist and search history.
struct WrapFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxLineWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                maxLineWidth = max(maxLineWidth, x - spacing)
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        maxLineWidth = max(maxLineWidth, max(0, x - spacing))
        return CGSize(width: proposal.width ?? maxLineWidth, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
