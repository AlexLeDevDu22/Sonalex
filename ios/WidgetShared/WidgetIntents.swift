import AppIntents
import Foundation

/// A tap on a widget's button. `AudioPlaybackIntent`: the system runs it in the app's process (started
/// in the background if it wasn't running), so it goes to the real player, without opening the app.
///
/// Commands: playpause, next, previous, favorite, moment (the song of the moment), top:<index>
/// (On Repeat, from that song), artist (the artist of the day).
struct PlayerWidgetIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Control Sonalex"
    static var description = IntentDescription("Plays, pauses or changes the song from a widget.")
    /// Only for the widgets' buttons: not offered in Shortcuts.
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Command")
    var command: String

    init() {}
    init(_ command: String) { self.command = command }

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetCommands.run?(command)
        return .result()
    }
}

/// Set by the app at launch (`WidgetPublisher`); stays nil in the widget extension.
@MainActor
enum WidgetCommands {
    static var run: ((String) async -> Void)?
}
