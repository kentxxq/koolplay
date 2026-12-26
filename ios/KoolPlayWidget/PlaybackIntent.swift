import AppIntents
import Foundation

let playbackGroup = "group.com.kentxxq.koolplay"

@available(iOS 17.0, *)
struct PlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "控制 KoolPlay"
    static var openAppWhenRun = false
    @MainActor static var send: ((String) async -> Void)?
    @Parameter(title: "操作") var command: String
    init() {}
    init(_ action: String) { command = action }
    @MainActor func perform() async throws -> some IntentResult {
        await Self.send?(command)
        return .result()
    }
}
