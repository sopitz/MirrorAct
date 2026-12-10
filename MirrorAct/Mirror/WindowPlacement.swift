// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Where a device's mirror window was left: its size and its place on a display. Screen
/// coordinates as AppKit has them (origin at the bottom left of the main display, y up).
struct WindowPlacement: Codable, Equatable {
    /// the device's size in the window; 1 = point for point
    var zoom: CGFloat
    /// the window's top left corner
    var topLeft: CGPoint
    /// the window's size. Another size at the same zoom means the device has another shape than
    /// it had then (it was turned, or its frame is shown or hidden now).
    var size: CGSize
    /// frame of the display the window was on, to tell whether that display is still there
    var display: CGRect

    /// A display the window can go on
    struct Display: Equatable {
        var frame: CGRect
        /// without the menu bar and the Dock
        var visibleFrame: CGRect
    }

    /// Where the window goes now, on `displays` (the main one first).
    ///
    /// On the display it was on, with the shape it had, it goes exactly where it was, also where
    /// part of it lay outside the display. Otherwise the device is brought into view: on the
    /// same display the tool rail beside it, `overhang` wide at the right of the window, may
    /// still lie outside, where the user had put it; on another display the whole window is
    /// shown. The zoom is only made smaller where the device does not fit the display.
    ///
    /// - Parameter size: the window's size at a zoom
    func resolved(on displays: [Display], overhang: CGFloat, minZoom: CGFloat,
                  size: (CGFloat) -> CGSize) -> (zoom: CGFloat, topLeft: CGPoint) {
        let same = displays.first { $0.frame == display }
        var fitted = size(zoom)
        if same != nil, abs(fitted.width - self.size.width) <= 1, abs(fitted.height - self.size.height) <= 1 {
            return (zoom, topLeft)
        }
        guard let target = same ?? Self.display(under: frame, of: displays) ?? displays.first else {
            return (zoom, topLeft)
        }
        let room = target.visibleFrame
        let slack = same != nil ? overhang : 0
        var zoom = zoom
        // the window's size is not quite proportional to the zoom (it is rounded, and never
        // lower than the tool rail), so a second pass may still take off a point
        for _ in 0..<4 {
            let scale = min(room.width / max(1, fitted.width - slack), room.height / max(1, fitted.height))
            if scale >= 1 || zoom <= minZoom { break }
            zoom = max(minZoom, zoom * scale)
            fitted = size(zoom)
        }
        let left = min(max(topLeft.x, room.minX), max(room.minX, room.maxX - (fitted.width - slack)))
        let top = max(min(topLeft.y, room.maxY), min(room.maxY, room.minY + fitted.height))
        return (zoom, CGPoint(x: left, y: top))
    }

    /// the window's frame as it was left
    var frame: CGRect {
        CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
    }

    /// The display most of `frame` lies on; nil if it lies on none
    static func display(under frame: CGRect, of displays: [Display]) -> Display? {
        func area(_ display: Display) -> CGFloat {
            let shared = display.frame.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let best = displays.max(by: { area($0) < area($1) }), area(best) > 0 else { return nil }
        return best
    }
}
