import AppKit
import CoreGraphics

/// Lays a set of images out left-to-right into a single image — the engine
/// behind Crop & Combine's before/after strips.
///
/// Every panel is scaled to the same pixel height (preserving its aspect ratio),
/// separated by a gap with a thin divider, so the panels line up top and bottom
/// however different their original sizes were. The output is a full-resolution
/// CGImage; the editor scales a copy down to fit the screen for display.
enum StitchComposer {

    /// - Parameters:
    ///   - images: the panels, in left-to-right order. Must be non-empty.
    ///   - panelHeightPx: the pixel height every panel is scaled to. Pass the
    ///     first panel's native height so it stays 1:1 and the rest match it.
    ///   - gapPx: the gap between panels, in pixels.
    ///   - background: fills the gaps (and so reads as the seam colour).
    ///   - divider: an optional thin line drawn down the middle of each gap, so
    ///     the seam stays visible even when both panels are the same colour.
    /// - Returns: the composed image, or `nil` if a context couldn't be made.
    static func combine(_ images: [CGImage],
                        panelHeightPx: CGFloat,
                        gapPx: CGFloat,
                        background: NSColor = .white,
                        divider: NSColor? = NSColor(white: 0.72, alpha: 1)) -> CGImage? {
        guard !images.isEmpty, panelHeightPx >= 1 else { return nil }

        // Width each panel occupies once scaled to the shared height.
        let widths = images.map { CGFloat($0.width) * (panelHeightPx / CGFloat($0.height)) }
        let gaps = gapPx * CGFloat(max(0, images.count - 1))
        let totalW = widths.reduce(0, +) + gaps

        let w = Int(totalW.rounded())
        let h = Int(panelHeightPx.rounded())
        guard w >= 1, h >= 1,
              let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        ctx.interpolationQuality = .high
        ctx.setFillColor(background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        var x: CGFloat = 0
        for (index, image) in images.enumerated() {
            ctx.draw(image, in: CGRect(x: x, y: 0, width: widths[index], height: panelHeightPx))
            x += widths[index]
            guard index < images.count - 1 else { continue }
            if let divider {
                let lineW = max(1, (gapPx * 0.12).rounded())
                ctx.setFillColor(divider.cgColor)
                ctx.fill(CGRect(x: x + (gapPx - lineW) / 2, y: 0, width: lineW, height: panelHeightPx))
            }
            x += gapPx
        }

        return ctx.makeImage()
    }
}
