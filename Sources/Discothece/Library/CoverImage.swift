import AppKit
import DiscotheceCore
import SwiftUI

/// A square cover from Discogs (cached on disk), with a quiet placeholder while loading or when
/// the release has no image. Square, slightly rounded, soft shadow: covers are the colour.
struct CoverImage: View {
    @Environment(AppModel.self) private var app
    let url: String
    var cornerRadius: CGFloat = 3
    var shadow = true

    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Rectangle()
            .fill(Theme.paperRaised)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                // Non-square scans (CD cases, photos) are cropped to the square, never stretched.
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    Image(systemName: "opticaldisc")
                        .font(.system(size: 28, weight: .ultraLight))
                        .foregroundStyle(Theme.rule)
                }
            }
            .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.ink.opacity(0.06)))
        .shadow(color: .black.opacity(shadow ? 0.18 : 0), radius: 4, y: 2)
        .task(id: url) { await load() }
        .accessibilityHidden(true)
    }

    private func load() async {
        image = nil
        guard let u = URL(string: url), !url.isEmpty else { return }
        if let data = try? await app.library.images.data(for: u) {
            image = NSImage(data: data)
        }
    }
}
