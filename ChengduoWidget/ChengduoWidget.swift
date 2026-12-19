// 程多音乐桌面 / 锁屏小组件 (WidgetKit, SwiftUI).
//
// Data channels, in priority order:
//  1. App Group shared defaults (group.cn.7myz.music), key
//     DMWidgetSnapshot — written by the main app on play / pause /
//     song change / together-state change. Needs the signing
//     provisioning profile to carry the App Groups capability for
//     both the app and this extension; without it the container is
//     nil and we fall through to (2).
//  2. Public network fallback: music.php?action=new_songs for the
//     每日推荐 / 新歌 list (no auth), so the medium/large widgets
//     still show real songs when the app group is unavailable.
//     Now-playing has no public source, so it shows a placeholder
//     prompting to open the app once (which writes the snapshot).
import WidgetKit
import SwiftUI

private let appGroup = "group.cn.7myz.music"
private let snapshotKey = "DMWidgetSnapshot"
private let accent = Color(red: 0.98, green: 0.18, blue: 0.28) // #FA2D48

struct WSong: Identifiable {
    var id: String { title + "|" + singer }
    let title: String
    let singer: String
    let cover: String
    let source: String
    let upstreamId: String

    var deepLink: URL {
        var c = URLComponents()
        c.scheme = "chengduo"
        c.host = "song"
        c.queryItems = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "singer", value: singer),
            URLQueryItem(name: "cover", value: cover),
            URLQueryItem(name: "source", value: source),
            URLQueryItem(name: "id", value: upstreamId),
        ]
        return c.url ?? URL(string: "chengduo://player")!
    }
}

struct Snapshot {
    var title = ""
    var singer = ""
    var album = ""
    var cover = ""
    var playing = false
    var hasSong = false
    var togetherActive = false
    var togetherPartner = ""
    var daily: [WSong] = []

    static func load() -> Snapshot {
        var s = Snapshot()
        guard let ud = UserDefaults(suiteName: appGroup),
              let d = ud.dictionary(forKey: snapshotKey) else { return s }
        s.title = d["title"] as? String ?? ""
        s.singer = d["singer"] as? String ?? ""
        s.album = d["album"] as? String ?? ""
        s.cover = d["cover"] as? String ?? ""
        s.playing = d["playing"] as? Bool ?? false
        s.hasSong = !s.title.isEmpty
        s.togetherActive = d["togetherActive"] as? Bool ?? false
        s.togetherPartner = d["togetherPartner"] as? String ?? ""
        if let raw = d["daily"] as? [[String: Any]] {
            s.daily = raw.compactMap { r in
                let t = r["title"] as? String ?? ""
                if t.isEmpty { return nil }
                return WSong(title: t,
                             singer: r["singer"] as? String ?? "",
                             cover: r["cover"] as? String ?? "",
                             source: r["source"] as? String ?? "",
                             upstreamId: r["upstreamId"] as? String ?? "")
            }
        }
        return s
    }
}

struct Entry: TimelineEntry {
    let date: Date
    let snap: Snapshot
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        var s = Snapshot()
        s.title = "程多音乐"
        s.singer = "我的耳机分你一半"
        s.hasSong = true
        return Entry(date: Date(), snap: s)
    }

    func getSnapshot(in context: Context,
                     completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), snap: Snapshot.load()))
    }

    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<Entry>) -> Void) {
        var snap = Snapshot.load()
        let finish = {
            let next = Calendar.current.date(
                byAdding: .minute, value: 30, to: Date())!
            completion(Timeline(
                entries: [Entry(date: Date(), snap: snap)],
                policy: .after(next)))
        }
        // Daily list: prefer the app-written snapshot; otherwise
        // fetch the public new-songs feed (no login needed).
        if snap.daily.count >= 3 { finish(); return }
        let url = URL(string:
            "https://chengduo.7myz.cn/music.php?action=new_songs&limit=10")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { data, _, _ in
            if let data = data,
               let obj = try? JSONSerialization.jsonObject(with: data)
                   as? [String: Any],
               let payload = obj["data"] as? [String: Any],
               let songs = payload["songs"] as? [[String: Any]] {
                let fetched: [WSong] = songs.compactMap { r in
                    let t = (r["title"] as? String)
                        ?? (r["name"] as? String) ?? ""
                    if t.isEmpty { return nil }
                    return WSong(
                        title: t,
                        singer: (r["singer"] as? String)
                            ?? (r["artist"] as? String) ?? "",
                        cover: (r["cover"] as? String)
                            ?? (r["picUrl"] as? String) ?? "",
                        source: r["source"] as? String ?? "",
                        upstreamId: (r["id"] as? String)
                            ?? (r["upstreamId"] as? String) ?? "")
                }
                if !fetched.isEmpty { snap.daily = fetched }
            }
            finish()
        }.resume()
    }
}

// MARK: - shared pieces

struct CoverView: View {
    let url: String
    let size: CGFloat
    var body: some View {
        Group {
            if let u = URL(string: url), !url.isEmpty {
                AsyncImage(url: u) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18))
    }
    private var placeholder: some View {
        ZStack {
            Color.white.opacity(0.12)
            Image(systemName: "music.note")
                .foregroundColor(.white.opacity(0.7))
        }
    }
}

extension View {
    // iOS 17 requires containerBackground; older systems take a
    // plain background. Dark brand wash either way.
    @ViewBuilder func widgetBackground() -> some View {
        if #available(iOS 17.0, *) {
            self.containerBackground(for: .widget) {
                LinearGradient(
                    colors: [Color(red: 0.10, green: 0.10, blue: 0.12),
                             Color(red: 0.05, green: 0.05, blue: 0.06)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        } else {
            self.background(
                LinearGradient(
                    colors: [Color(red: 0.10, green: 0.10, blue: 0.12),
                             Color(red: 0.05, green: 0.05, blue: 0.06)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }
}

struct TogetherLine: View {
    let snap: Snapshot
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "heart.fill")
                .font(.system(size: 11))
                .foregroundColor(snap.togetherActive ? accent
                                                     : .white.opacity(0.35))
            Text(snap.togetherActive
                 ? "和\(snap.togetherPartner.isEmpty ? "伙伴" : snap.togetherPartner)一起听中"
                 : "邀请好友一起听")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.75))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - now playing (small + lock screen)

struct NowPlayingView: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry

    var body: some View {
        let s = entry.snap
        Group {
            if #available(iOS 16.0, *),
               family == .accessoryInline {
                Text(s.hasSong ? "\(s.title) · \(s.singer)"
                               : "程多音乐")
            } else if #available(iOS 16.0, *),
                      family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: s.playing
                          ? "pause.fill" : "play.fill")
                        .font(.system(size: 20))
                }
            } else if #available(iOS 16.0, *),
                      family == .accessoryRectangular {
                HStack(spacing: 8) {
                    CoverView(url: s.cover, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.hasSong ? s.title : "程多音乐")
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Text(s.hasSong
                             ? "\(s.singer)\(s.playing ? " · 播放中" : " · 已暂停")"
                             : "点开听歌")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                // systemSmall
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        CoverView(url: s.cover, size: 52)
                        Spacer()
                        Image(systemName: s.playing
                              ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(accent)
                    }
                    Spacer(minLength: 0)
                    Text(s.hasSong ? s.title : "程多音乐")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(s.hasSong
                         ? "\(s.singer)\(s.playing ? " · 正在播放" : " · 最近播放")"
                         : "我的耳机分你一半")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.6))
                        .lineLimit(1)
                    if s.togetherActive {
                        TogetherLine(snap: s)
                    }
                }
                .padding(14)
            }
        }
        .widgetBackground()
        .widgetURL(URL(string: "chengduo://player"))
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ChengduoNowPlaying",
                            provider: Provider()) { entry in
            NowPlayingView(entry: entry)
        }
        .configurationDisplayName("正在播放")
        .description("最近播放的歌曲和一起听状态，点开继续听。")
        .supportedFamilies(families)
    }
    private var families: [WidgetFamily] {
        if #available(iOS 16.0, *) {
            return [.systemSmall, .accessoryRectangular,
                    .accessoryInline, .accessoryCircular]
        }
        return [.systemSmall]
    }
}

// MARK: - daily / chart (medium + large)

struct DailyView: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry

    var body: some View {
        let s = entry.snap
        let rows = Array(s.daily.prefix(family == .systemLarge ? 6 : 3))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "music.note.list")
                    .foregroundColor(accent)
                Text("每日推荐")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                if s.hasSong {
                    Text(s.playing ? "播放中" : "最近播放")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.5))
                    Text(s.title)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                        .frame(maxWidth: 110, alignment: .trailing)
                }
            }
            .padding(.bottom, 10)

            if rows.isEmpty {
                Spacer()
                Text("打开程多音乐，推荐会出现在这里")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.55))
                Spacer()
            } else {
                ForEach(rows) { song in
                    Link(destination: song.deepLink) {
                        HStack(spacing: 10) {
                            CoverView(url: song.cover, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title)
                                    .font(.system(size: 14,
                                                  weight: .medium))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(song.singer)
                                    .font(.system(size: 12))
                                    .foregroundColor(
                                        .white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "play.circle")
                                .foregroundColor(.white.opacity(0.45))
                        }
                        .padding(.vertical, 5)
                    }
                }
            }

            Spacer(minLength: 6)
            Link(destination: URL(string: "chengduo://together")!) {
                TogetherLine(snap: s)
            }
        }
        .padding(16)
        .widgetBackground()
        .widgetURL(URL(string: "chengduo://daily"))
    }
}

struct DailyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ChengduoDaily",
                            provider: Provider()) { entry in
            DailyView(entry: entry)
        }
        .configurationDisplayName("每日推荐")
        .description("今天的推荐歌曲和一起听状态，点歌直接播放。")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

@main
struct ChengduoWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        DailyWidget()
    }
}
