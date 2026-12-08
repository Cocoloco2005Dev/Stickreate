import SwiftUI

/// Transparency checkerboard drawn in view space. Content layer: opaque, fixed
/// tones per appearance (spec 3.1) so transparent stickers read as stickers.
struct CheckerboardView: View {
    var cell: CGFloat = 8

    @Environment(\.colorScheme) private var colorScheme

    private var base: Color {
        colorScheme == .dark
            ? Color(red: 0x2A / 255, green: 0x2A / 255, blue: 0x2C / 255)
            : Color.white
    }

    private var alternate: Color {
        colorScheme == .dark
            ? Color(red: 0x1F / 255, green: 0x1F / 255, blue: 0x21 / 255)
            : Color(red: 0xE6 / 255, green: 0xE6 / 255, blue: 0xE8 / 255)
    }

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base))
            let columns = Int((size.width / cell).rounded(.up))
            let rows = Int((size.height / cell).rounded(.up))
            guard columns > 0, rows > 0 else { return }
            var path = Path()
            for row in 0..<rows {
                for column in 0..<columns where (row + column) % 2 == 1 {
                    path.addRect(
                        CGRect(
                            x: CGFloat(column) * cell,
                            y: CGFloat(row) * cell,
                            width: cell,
                            height: cell
                        )
                    )
                }
            }
            context.fill(path, with: .color(alternate))
        }
        .accessibilityHidden(true)
    }
}

#Preview("Checkerboard") {
    CheckerboardView()
        .frame(width: 160, height: 160)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
        .padding()
}
