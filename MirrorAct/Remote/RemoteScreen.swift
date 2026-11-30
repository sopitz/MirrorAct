// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures of the screen for the remote API: waiting until the picture shows the last input,
/// scaling and encoding it, and finding a line of text on it.
enum RemoteScreen {
    // MARK: Waiting for the result of an input

    /// The longest wait after an input for the picture to show its result: long enough for the
    /// usual transitions of iOS and Android and for an app that opens, plus the delay of the
    /// video, short enough not to keep a caller waiting on a screen that keeps moving
    static let settleLimit: TimeInterval = 2
    /// No frame before this long after the input counts: the device takes a moment to show an
    /// input at all. On a Samsung A27 typed text appeared only after the first frames that
    /// followed the input, and a screenshot that took them showed the field still empty.
    static let minimumWait: TimeInterval = 0.35
    /// The picture counts as settled once it stayed the same this long. A tenth of a second was
    /// too short: the A27 showed the blank first picture of an app that opens for longer.
    static let stillFor: TimeInterval = 0.25
    static let pollInterval: TimeInterval = 0.05

    /// The device's latest frame once it shows the result of an input that ended at `inputEnd`
    /// (host time): a frame that arrived after the input, seen no earlier than `minimumWait`
    /// after it, and that stayed the same for `stillFor` (Android repeats its last frame while
    /// nothing changes; an iPhone sends none). Returns at the latest `settleLimit` after the
    /// input; at once without an input, and at once when the task is cancelled (its caller is
    /// gone), without waiting for the picture to settle.
    @MainActor
    static func settledFrame(of sink: FrameSink, after inputEnd: CMTime?,
                             now: () -> CMTime = { MirrorRecorder.now }) async -> CVPixelBuffer? {
        guard let inputEnd, inputEnd.isValid else { return sink.latestSource ?? sink.latest }
        let deadline = CMTimeAdd(inputEnd, CMTime(seconds: settleLimit, preferredTimescale: 1000))
        let earliest = CMTimeAdd(inputEnd, CMTime(seconds: minimumWait, preferredTimescale: 1000))
        var still: (thumbnail: LumaImage, since: CMTime)?
        // a cancelled task does not sleep: without the check, the loop would compare
        // thumbnails on the main thread as fast as it can until the deadline
        while now() < deadline, !Task.isCancelled {
            let arrival = sink.latestArrival
            // cells of about 12 pixels of a phone frame: enough to see a page move or a control
            // change, and quick to compare on the main thread every few hundredths of a second
            if now() >= earliest, arrival.isValid, arrival > inputEnd, let frame = sink.latestSource,
               let thumbnail = FramePixels.thumbnail(of: frame)?.image.downsampled(by: 4) {
                let time = now()
                if let still, same(still.thumbnail, thumbnail) {
                    if CMTimeSubtract(time, still.since).seconds >= stillFor { break }
                } else {
                    still = (thumbnail, time)
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        return sink.latestSource ?? sink.latest
    }

    /// Two thumbnails show the same: hardly a pixel differs by more than a little. A blinking
    /// caret or a small spinner does not count as change, a page that moves does.
    static func same(_ a: LumaImage, _ b: LumaImage) -> Bool {
        guard a.width == b.width, a.height == b.height, !a.pixels.isEmpty else { return false }
        var differing = 0
        for index in a.pixels.indices where abs(Int(a.pixels[index]) - Int(b.pixels[index])) > 12 {
            differing += 1
        }
        return Double(differing) / Double(a.pixels.count) < 0.0005
    }

    // MARK: Encoding

    enum Format: String {
        case jpeg, png

        var mimeType: String { self == .jpeg ? "image/jpeg" : "image/png" }
        var type: UTType { self == .jpeg ? .jpeg : .png }
    }

    /// JPEG quality: text stays sharp enough to read, a phone screen stays around 100–200 KB
    static let jpegQuality = 0.85

    /// `image` at `size` (scaled if it differs), encoded. JPEG has no transparency: a picture
    /// with a transparent background (the device frame) gets a white one.
    static func encode(_ image: CGImage, size: CGSize, format: Format) -> Data? {
        let width = max(1, Int(size.width.rounded())), height = max(1, Int(size.height.rounded()))
        var output = image
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        if width != image.width || height != image.height || (format == .jpeg && hasAlpha) {
            let opaque = format == .jpeg
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            if opaque {
                context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { return nil }
            output = scaled
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil)
        else { return nil }
        let options: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: jpegQuality] : [:]
        CGImageDestinationAddImage(destination, output, options as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: Text

    enum TextMatch: Equatable {
        case one(RecognizedLine)
        case several([RecognizedLine])
        case none
    }

    /// The line `tap` with `text` aims at: one that reads exactly the text, or failing that, the
    /// lines that contain it, ignoring case. Runs of white space count as one space, and the
    /// lines are taken in reading order, so that several matches are listed as they read.
    static func match(_ text: String, in lines: [RecognizedLine]) -> TextMatch {
        let wanted = simplified(text)
        guard !wanted.isEmpty else { return .none }
        let ordered = TextLayout.readingOrder(lines).flatMap { $0 }
        let exact = ordered.filter { simplified($0.text) == wanted }
        let found = exact.isEmpty
            ? ordered.filter { simplified($0.text).range(of: wanted, options: .caseInsensitive) != nil }
            : exact
        switch found.count {
        case 0: return .none
        case 1: return .one(found[0])
        default: return .several(found)
        }
    }

    private static func simplified(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
