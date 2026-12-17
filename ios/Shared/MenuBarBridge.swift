import Foundation

/// Between the Mac app (Mac Catalyst: UIKit, no access to the menu bar) and its AppKit plug-in
/// SonalexMenuBar.bundle, which owns the menu bar icon and the lock screen player. Compiled into both.
@MainActor
@objc(SonalexMenuBarBridge)
public protocol MenuBarBridge: NSObjectProtocol {
    /// Starts the plug-in. `handler` gets the commands: playpause, next, previous, window (show the
    /// app), transfer?device=<id> (play on that device), or a whole sonalex:// link (taken by the
    /// plug-in so that it doesn't open a window).
    func start(_ handler: @escaping (String) -> Void)
    /// title, artist, album, artworkURL (String), isPlaying (Bool), elapsed, duration (Double, s),
    /// devices ([[id, name, kind (String), isPlaying, isThisDevice (Bool)]]).
    func update(_ info: [String: Any])
    /// The 4 live band levels (bass, low-mid, high-mid, treble; 0…1) of what plays now — on this
    /// Mac or, through Connect, on the iPhone. Empty when there's nothing to show. Polled per frame
    /// by the lock screen visualizer.
    func setBandsProvider(_ provider: @escaping () -> [NSNumber])
}

/// Settings shared by the app and the plug-in (same process, same UserDefaults).
public enum MacPlayerSettings {
    /// The big player on the lock screen (on by default).
    public static let lockScreenKey = "mac.lockScreenPlayer"

    public static var lockScreenEnabled: Bool {
        UserDefaults.standard.object(forKey: lockScreenKey) as? Bool ?? true
    }
}
