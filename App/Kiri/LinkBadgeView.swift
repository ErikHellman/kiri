import KiriKit
import SwiftUI

extension View {
    /// The badge of a symbolic link at the bottom left of a file's icon. A
    /// gap around it is cut out of the icon, so it is clear of it on any
    /// color that the row has. Nil leaves the icon as it is.
    @ViewBuilder func linkBadge(_ badge: LinkBadge?) -> some View {
        if let badge { modifier(LinkBadgeMark(badge: badge)) } else { self }
    }
}

private struct LinkBadgeMark: ViewModifier {
    let badge: LinkBadge

    /// From the corner of the icon's box to that of the badge.
    private static let offset = CGSize(width: -1.5, height: 2.5)

    func body(content: Content) -> some View {
        content
            .mask {
                Rectangle()
                    .padding(-4)
                    .overlay(alignment: .bottomLeading) {
                        Circle()
                            .frame(width: LinkBadge.size + 2 * LinkBadge.gap, height: LinkBadge.size + 2 * LinkBadge.gap)
                            // (From the corner of the icon's box: a negative padding draws
                            // past the box and leaves its size as it is.)
                            .offset(x: Self.offset.width - LinkBadge.gap, y: Self.offset.height + LinkBadge.gap)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
            .overlay(alignment: .bottomLeading) {
                Circle().fill(Color.honey(badge.fill))
                    .frame(width: LinkBadge.size, height: LinkBadge.size)
                    .overlay {
                        Image(systemName: badge.symbol)
                            .font(.system(size: 5.5, weight: .black))
                            .foregroundStyle(Color.honey(badge.ink))
                    }
                    .offset(Self.offset)
                    .accessibilityHidden(true)
            }
    }
}
