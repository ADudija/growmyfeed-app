import AppKit
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

public enum SlideRenderer {
    public static let size = CGSize(width: 1080, height: 1920)
    public static let feedSize = CGSize(width: 1080, height: 1350)
    /// Areas kept clear for platform buttons.
    public static let safeTop: CGFloat = 220
    public static let safeBottom: CGFloat = 420
    public static let safeRight: CGFloat = 140
    public static let safeLeft: CGFloat = 70

    /// Text area in CoreGraphics coordinates (origin bottom-left).
    public static var safeRect: CGRect {
        CGRect(x: safeLeft, y: safeBottom,
               width: size.width - safeLeft - safeRight,
               height: size.height - safeTop - safeBottom)
    }

    /// Renders one 1080x1920 slide. A missing image gives a deep green background.
    /// Brand gradients for slides without a photo, one per slide position so a set looks varied.
    static let plainGrounds: [(CGColor, CGColor)] = [
        (CGColor(red: 0.04, green: 0.24, blue: 0.18, alpha: 1), CGColor(red: 0.01, green: 0.08, blue: 0.06, alpha: 1)),
        (CGColor(red: 0.25, green: 0.18, blue: 0.45, alpha: 1), CGColor(red: 0.07, green: 0.05, blue: 0.15, alpha: 1)),
        (CGColor(red: 0.12, green: 0.26, blue: 0.45, alpha: 1), CGColor(red: 0.03, green: 0.07, blue: 0.14, alpha: 1)),
        (CGColor(red: 0.45, green: 0.18, blue: 0.20, alpha: 1), CGColor(red: 0.13, green: 0.04, blue: 0.06, alpha: 1)),
    ]

    public static func render(imagePath: String, text: String, style: SlideStyle, position: SlidePosition = .middle, index: Int = 0, textScale: CGFloat = 1) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if !imagePath.isEmpty, let img = loadImage(imagePath) {
            drawAspectFill(img, in: ctx)
        } else {
            let (top, bottom) = plainGrounds[abs(index) % plainGrounds.count]
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0), options: [])
            }
        }
        drawText(text, style: style, position: position, scale: textScale, in: ctx)
        return ctx.makeImage()
    }

    /// Crops a rendered 9:16 slide to 4:5, centered on the text safe area.
    public static func feedCrop(_ image: CGImage) -> CGImage? {
        let centerFromTop = size.height - safeRect.midY
        var top = centerFromTop - feedSize.height / 2
        top = max(0, min(size.height - feedSize.height, top))
        return image.cropping(to: CGRect(x: 0, y: top, width: feedSize.width, height: feedSize.height))
    }

    public static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    static func loadImage(_ path: String) -> CGImage? {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2800,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func drawAspectFill(_ img: CGImage, in ctx: CGContext) {
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let scale = max(size.width / iw, size.height / ih)
        let dw = iw * scale, dh = ih * scale
        ctx.draw(img, in: CGRect(x: (size.width - dw) / 2, y: (size.height - dh) / 2, width: dw, height: dh))
    }

    static func attributed(_ text: String, pt: CGFloat, color: CGColor) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: pt, weight: .heavy) as CTFont,
            .paragraphStyle: para,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
    }

    static func fitHeight(_ fs: CTFramesetter, width: CGFloat) -> CGFloat {
        CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(), nil,
                                                    CGSize(width: width, height: .greatestFiniteMagnitude), nil).height
    }

    /// Bottom edge of the text block inside `area` (CoreGraphics coordinates, origin bottom-left).
    public static func textOriginY(_ position: SlidePosition, in area: CGRect, height: CGFloat) -> CGFloat {
        switch position {
        case .top: area.maxY - height
        case .middle: area.midY - height / 2
        case .bottom: area.minY
        }
    }

    /// Font size and text block (CoreGraphics coordinates) for a slide. `scale` 1 is the biggest text that fits;
    /// bigger asks for more, but the text always stays inside the safe area, so it snaps to it.
    public static func textLayout(_ text: String, style: SlideStyle, position: SlidePosition, scale: CGFloat = 1) -> (pt: CGFloat, rect: CGRect)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let l = layout(trimmed, style: style, position: position, scale: scale)
        return (l.pt, l.rect)
    }

    public static let basePt: CGFloat = 104

    private static func layout(_ trimmed: String, style: SlideStyle, position: SlidePosition, scale: CGFloat) -> (pt: CGFloat, rect: CGRect, framesetter: CTFramesetter) {
        let boxPad: CGFloat = style == .box ? 28 : 0
        let inner = safeRect.insetBy(dx: boxPad, dy: boxPad)
        let wanted = max(0.3, min(scale, 2)) * basePt
        let floor = min(40, wanted)
        var pt = wanted
        var framesetter = CTFramesetterCreateWithAttributedString(attributed(trimmed, pt: pt, color: CGColor(gray: 1, alpha: 1)))
        while fitHeight(framesetter, width: inner.width) > inner.height && pt > floor {
            pt -= 4
            framesetter = CTFramesetterCreateWithAttributedString(attributed(trimmed, pt: pt, color: CGColor(gray: 1, alpha: 1)))
        }
        let textHeight = ceil(min(fitHeight(framesetter, width: inner.width), inner.height))
        let rect = CGRect(x: inner.minX, y: textOriginY(position, in: inner, height: textHeight), width: inner.width, height: textHeight)
        return (pt, rect, framesetter)
    }

    static func drawText(_ text: String, style: SlideStyle, position: SlidePosition = .middle, scale: CGFloat = 1, in ctx: CGContext) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let white = CGColor(gray: 1, alpha: 1)
        let (pt, rect, framesetter) = layout(trimmed, style: style, position: position, scale: scale)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(), path, nil)

        ctx.saveGState()
        switch style {
        case .outline:
            ctx.setLineJoin(.round)
            ctx.setLineWidth(pt * 0.16)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.setTextDrawingMode(.stroke)
            CTFrameDraw(frame, ctx)
            ctx.setTextDrawingMode(.fill)
            CTFrameDraw(frame, ctx)
        case .shadow:
            ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: CGColor(gray: 0, alpha: 0.85))
            CTFrameDraw(frame, ctx)
        case .box:
            let lines = CTFrameGetLines(frame) as! [CTLine]
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(frame, CFRange(), &origins)
            ctx.setFillColor(white)
            for (line, origin) in zip(lines, origins) {
                var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
                let full = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
                let width = full - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
                let offset = CTLineGetPenOffsetForFlush(line, 0.5, rect.width)
                let box = CGRect(x: rect.minX + offset - 22, y: rect.minY + origin.y - desc - 8,
                                 width: width + 44, height: asc + desc + 16)
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: 22, cornerHeight: 22, transform: nil))
                ctx.fillPath()
            }
            let darkFS = CTFramesetterCreateWithAttributedString(
                attributed(trimmed, pt: pt, color: CGColor(gray: 0.05, alpha: 1)))
            CTFrameDraw(CTFramesetterCreateFrame(darkFS, CFRange(), path, nil), ctx)
        }
        ctx.restoreGState()
    }
}
