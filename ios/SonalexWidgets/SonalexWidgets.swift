import SwiftUI
import WidgetKit

@main
struct SonalexWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        MomentWidget()
        OnRepeatWidget()
        ArtistWidget()
    }
}
