import SwiftUI

/// The picture of a playlist row: a poster of an episode or the logo of a channel.
struct PlaylistPoster: View {
    #if os(tvOS)
    private static let size: CGFloat = 64
    #else
    private static let size: CGFloat = 40
    #endif
    let link: String

    var body: some View {
        AsyncImage(url: URL(string: link)) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            Color.secondary.opacity(0.15)
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(RoundedRectangle(cornerRadius: Self.size / 10))
    }
}
