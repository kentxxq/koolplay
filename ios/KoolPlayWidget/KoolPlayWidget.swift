import SwiftUI
import WidgetKit
import AppIntents
import UIKit

struct Snapshot: TimelineEntry {
    let date = Date()
    let title: String
    let artist: String
    let cover: UIImage?
    let playing: Bool
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Snapshot {
        Snapshot(title: "KoolPlay", artist: "", cover: nil, playing: false)
    }
    func getSnapshot(in context: Context, completion: @escaping (Snapshot) -> Void) {
        let store = UserDefaults(suiteName: playbackGroup)
        completion(Snapshot(title: store?.string(forKey: "title") ?? "KoolPlay",
                            artist: store?.string(forKey: "artist") ?? "",
                            cover: store?.data(forKey: "cover").flatMap { UIImage(data: $0) },
                            playing: store?.bool(forKey: "playing") ?? false))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Snapshot>) -> Void) {
        getSnapshot(in: context) { completion(Timeline(entries: [$0], policy: .never)) }
    }
}

struct PlayerView: View {
    let state: Snapshot
    var panel: some View {
        HStack(spacing: 16) {
            if let cover = state.cover {
                Image(uiImage: cover).resizable().scaledToFill().frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 16))
            } else {
                Image(systemName: "waveform").font(.largeTitle).foregroundColor(.mint).frame(width: 90)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(state.title).font(.headline).lineLimit(1)
                Text(state.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if #available(iOS 17, *) {
                    HStack(spacing: 4) {
                        Button(intent: PlaybackIntent("previous")) { Image(systemName: "backward.fill").frame(width: 40,height: 40) }
                        Button(intent: PlaybackIntent("toggle")) { Image(systemName: state.playing ? "pause.fill" : "play.fill").frame(width: 40,height: 40) }
                        Button(intent: PlaybackIntent("next")) { Image(systemName: "forward.fill").frame(width: 40,height: 40) }
                    }.buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
    }
    var body: some View {
        if #available(iOS 17, *) {
            panel.containerBackground(for: .widget) {
                ZStack {
                    Color.mint.opacity(0.13)
                    if let art = state.cover {
                        Image(uiImage: art).resizable().scaledToFill().blur(radius: 32).opacity(0.22)
                    }
                }
            }
        } else { panel.padding() }
    }
}

@main struct KoolPlayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "KoolPlayWidget", provider: Provider()) { PlayerView(state: $0) }
            .configurationDisplayName("KoolPlay").description("正在播放").supportedFamilies([.systemMedium])
    }
}
