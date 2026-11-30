// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// The screen space of the remote API (see `RemoteToolCatalog`): the pixels of the picture
/// `screenshot` returns by default, (0, 0) top left, oriented like the video. `DeviceControl`
/// works in fractions 0…1 of the same picture, so converting is a matter of scaling.
struct RemoteScreenSpace: Equatable {
    let size: CGSize

    init(video: CGSize) {
        size = RemoteToolCatalog.screenSize(forVideo: video)
    }

    init(size: CGSize) {
        self.size = size
    }

    var width: Int { Int(size.width) }
    var height: Int { Int(size.height) }
    var orientation: String { size.width > size.height ? "landscape" : "portrait" }

    /// A position as the caller gives it, in pixels or (`normalized`) in fractions, as 0…1.
    /// The edges belong to the screen; anything beyond is `.invalidArguments`, naming the
    /// arguments (`names`) and the range that is allowed.
    func unitPoint(x: Double, y: Double, normalized: Bool, names: (x: String, y: String) = ("x", "y")) throws -> CGPoint {
        let limit = normalized ? (x: 1.0, y: 1.0) : (x: Double(size.width), y: Double(size.height))
        for (value, name, top) in [(x, names.x, limit.x), (y, names.y, limit.y)] where !(0...top).contains(value) {
            let range = normalized
                ? "0…1 (normalized)"
                : "0…\(RemoteArguments.format(top)) pixels of the \(width)×\(height) screen space"
            throw RemoteToolError(.invalidArguments, "\(name) \(RemoteArguments.format(value)) lies outside the screen: \(range).")
        }
        return normalized ? CGPoint(x: x, y: y) : CGPoint(x: x / size.width, y: y / size.height)
    }

    /// 0…1 → pixels of the screen space
    func pixels(_ unit: CGPoint) -> CGPoint {
        CGPoint(x: unit.x * size.width, y: unit.y * size.height)
    }

    /// A rectangle in 0…1 as whole pixels; the edges are rounded, so neighbours stay neighbours
    func pixelRect(_ unit: CGRect) -> PixelRect {
        let left = (unit.minX * size.width).rounded(), top = (unit.minY * size.height).rounded()
        let right = (unit.maxX * size.width).rounded(), bottom = (unit.maxY * size.height).rounded()
        return PixelRect(x: Int(left), y: Int(top), width: Int(max(0, right - left)), height: Int(max(0, bottom - top)))
    }

    /// Whole pixels as the API reports them
    struct PixelRect: Equatable {
        var x: Int
        var y: Int
        var width: Int
        var height: Int

        /// for the text a language model reads: "(x, y, width×height)"
        var text: String { "(\(x), \(y), \(width)×\(height))" }
    }
}

/// The gestures the remote API plays, as points in 0…1 (`GesturePoint`)
enum RemoteGestures {
    /// Interval of the points of a moving finger (60 per second, about what a touch screen
    /// reports): Android computes the speed of a fling from them
    static let step: TimeInterval = 1.0 / 60
    /// The shortest touch a tap gets, even with a duration of 0: a finger that lifts at the
    /// moment it touches is not a tap on every device
    static let shortestTap: TimeInterval = 0.02

    static func tap(at point: CGPoint, duration: TimeInterval) -> [GesturePoint] {
        let hold = max(duration, shortestTap)
        return [GesturePoint(x: point.x, y: point.y, time: 0), GesturePoint(x: point.x, y: point.y, time: hold)]
    }

    /// A straight line at an even speed, a point every `step`, the finger lifting at the end
    static func line(from start: CGPoint, to end: CGPoint, duration: TimeInterval, startingAt time: TimeInterval = 0)
        -> [GesturePoint] {
        let count = max(1, Int((duration / step).rounded(.up)))
        return (0...count).map { index in
            let share = Double(index) / Double(count)
            return GesturePoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share,
                                time: time + duration * share)
        }
    }

    enum Direction: String {
        case up, down, left, right
    }

    /// A scroll as `RemoteToolCatalog.scroll` describes it
    struct Scroll: Equatable {
        var from: CGPoint
        var to: CGPoint
        var points: [GesturePoint]
    }

    /// The finger keeps this far (share of the screen) from the edges: a swipe that starts or
    /// ends there pulls down the notifications, goes home or back instead of scrolling
    static let scrollMargin: CGFloat = 0.08
    /// The finger rests this long before it lifts, so the content stops where the finger left it
    /// instead of flinging on
    static let scrollRest: TimeInterval = 0.2

    /// A calm swipe that moves the content by `amount` of the screen in `direction` (down shows
    /// what is further down: the finger moves up). With `start` the finger starts there (each
    /// coordinate may be left out); without a start along the direction, the swipe is centred
    /// on the middle of the screen, so that a large amount still fits on it. The end stays
    /// `scrollMargin` away from the edges, which can make the swipe shorter than asked.
    static func scroll(_ direction: Direction, amount: Double, startX: CGFloat?, startY: CGFloat?) -> Scroll {
        let vertical = direction == .up || direction == .down
        // the finger moves against the direction the content is to go
        let sign: CGFloat = direction == .down || direction == .right ? -1 : 1
        let lower = scrollMargin, upper = 1 - scrollMargin
        let distance = CGFloat(amount)
        let given = vertical ? startY : startX
        let alongStart = given ?? min(upper, max(lower, 0.5 - sign * distance / 2))
        let alongEnd = min(upper, max(lower, alongStart + sign * distance))
        let across = (vertical ? startX : startY) ?? 0.5
        let from = vertical ? CGPoint(x: across, y: alongStart) : CGPoint(x: alongStart, y: across)
        let to = vertical ? CGPoint(x: across, y: alongEnd) : CGPoint(x: alongEnd, y: across)
        // about a screen per second: slow enough not to fling, quick enough not to wait long
        let moving = 0.25 + 0.5 * Double(abs(alongEnd - alongStart))
        var points = line(from: from, to: to, duration: moving)
        points.append(GesturePoint(x: to.x, y: to.y, time: moving + scrollRest))
        return Scroll(from: from, to: to, points: points)
    }
}
