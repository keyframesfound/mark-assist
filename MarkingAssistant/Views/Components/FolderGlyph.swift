import SwiftUI

/// Shading helper for the folder anatomy: `amount > 0` darkens toward black,
/// `amount < 0` lightens toward white. The class color drives every panel.
extension Color {
    func shaded(_ amount: CGFloat) -> Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        if amount >= 0 {
            return Color(red: r * (1 - amount), green: g * (1 - amount), blue: b * (1 - amount))
        }
        let t = -amount
        return Color(red: r + (1 - r) * t, green: g + (1 - g) * t, blue: b + (1 - b) * t)
    }
}

/// The class folder, redrawn after the classic macOS folder icon: a **darker
/// back panel** whose top lip peeks above a **lighter front panel** with a
/// top-down gradient and a hairline of light on its top edge — in any class
/// color. Both panels are big continuous-radius rounded rects; the seam
/// between them is the design (the old fused-tab single path existed because
/// stacked rects kept breaking when the seam was NOT meant to be seen).
struct FolderGlyphView: View {
    let color: Color
    var hasPapers: Bool = false
    /// Height of the folder silhouette; width follows the 1.35:1 aspect.
    var height: CGFloat = 104

    var body: some View {
        let w = height * 1.35
        let radius = height * 0.155
        let lip = height * 0.135 // back-panel band visible above the front
        ZStack(alignment: .bottom) {
            // Back panel — the full silhouette, one deep shade darker.
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(color.shaded(0.26))
                .frame(width: w, height: height)

            if hasPapers {
                // Two sheets rooted inside the mouth, rising past the back
                // panel's top edge so they stick out of the folder. The
                // front panel covers their lower ends.
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(MAColor.surfaceHighest)
                    .frame(width: w * 0.68, height: height * 0.55)
                    .offset(x: -w * 0.03, y: -height * 0.52)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(MAColor.surfaceHigh)
                    .frame(width: w * 0.64, height: height * 0.51)
                    .offset(x: w * 0.05, y: -height * 0.48)
            }

            // Front panel — the face, light falling from above.
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [color.shaded(-0.06), color, color.shaded(0.10)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .frame(width: w, height: height - lip)
                .overlay(alignment: .top) {
                    // Light catching the front's top edge.
                    Rectangle()
                        .fill(MAColor.surfaceLowest.opacity(0.35))
                        .frame(height: 1.2)
                        .padding(.horizontal, radius * 0.6)
                        .offset(y: 1)
                        .allowsHitTesting(false)
                }
        }
        .frame(width: w, height: height)
        // Room for the peeking sheets above the folder silhouette.
        .padding(.top, height * 0.10)
        .frame(width: w, height: height * 1.10, alignment: .bottom)
        .shadow(color: MAShadow.tint.opacity(0.10), radius: 6, x: 0, y: 3)
        .frame(maxWidth: .infinity)
        .frame(height: height * 1.10)
    }
}

/// Sidebar class-row folder — the same two-panel anatomy as
/// `FolderGlyphView`, miniaturized: no papers, no shadow, no highlight at
/// this size.
struct MiniFolderGlyph: View {
    let color: Color
    var width: CGFloat = 26
    var height: CGFloat = 19

    var body: some View {
        let radius = min(height * 0.24, width * 0.17)
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(color.shaded(0.26))
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(color.shaded(-0.05))
                .frame(height: height * 0.8)
        }
        .frame(width: width, height: height)
    }
}

/// The file icon, scaled the Goodnotes way: a chunky 3:4 portrait sheet whose
/// page content fills the face edge-to-edge, two more sheets peeking out
/// behind the bottom-right corner for depth, soft navy shadow beneath. Sized
/// to stand next to `FolderGlyphView` — same footprint family, paper narrower
/// but no less solid.
struct PaperGlyphView: View {
    let image: UIImage?
    /// Width of the FRONT sheet; height follows the 3:4 paper aspect.
    var width: CGFloat = 144

    var body: some View {
        let w = width
        let h = w * 4 / 3
        let r = w * 0.09
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)
        let peek = w * 0.075

        ZStack(alignment: .topLeading) {
            // Backing sheets — the stack a document is.
            shape
                .fill(MAColor.surfaceContainer)
                .frame(width: w, height: h)
                .offset(x: peek, y: peek)
            shape
                .fill(MAColor.surfaceHighest)
                .frame(width: w, height: h)
                .offset(x: peek * 0.5, y: peek * 0.5)

            // Front sheet with the page content filling it edge-to-edge.
            shape
                .fill(MAColor.surfaceLowest)
                .frame(width: w, height: h)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: w, height: h)
                            .clipShape(shape)
                    } else {
                        emptySheet(width: w, height: h, inset: r)
                    }
                }
                .overlay {
                    shape.strokeBorder(MAColor.outlineVariant.opacity(0.35), lineWidth: 0.5)
                }
        }
        .frame(width: w + peek, height: h + peek, alignment: .topLeading)
        .shadow(color: MAShadow.tint.opacity(0.10), radius: 6, x: 0, y: 3)
    }

    /// A ruled worksheet face for work that has no rendered page yet.
    private func emptySheet(width: CGFloat, height: CGFloat, inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(MAInk.pen.opacity(0.55))
                .frame(width: 1.5, height: height - inset * 2)
                .padding(.leading, width * 0.14)
                .padding(.top, inset)
            ForEach(0..<8, id: \.self) { row in
                Rectangle()
                    .fill(MAColor.surfaceHigh)
                    .frame(height: 1)
                    .padding(.leading, width * 0.2)
                    .padding(.trailing, width * 0.1)
                    .padding(.top, height * 0.085)
            }
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: inset, style: .continuous))
    }
}
