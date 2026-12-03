import CoreGraphics
import Foundation

/// One on-screen window as the window server reports it (top-left origin, global coordinates).
public struct ServerWindow: Equatable {
    public let id: CGWindowID
    public let pid: pid_t
    public let layer: Int
    public let alpha: Double
    public let bounds: CGRect

    public init(id: CGWindowID, pid: pid_t, layer: Int, alpha: Double, bounds: CGRect) {
        self.id = id
        self.pid = pid
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
    }

    /// Reads one entry of CGWindowListCopyWindowInfo. Needs no Screen Recording permission:
    /// only ids, owners, layers and bounds are used, never titles or contents.
    public init?(info: [String: Any]) {
        guard let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let layer = info[kCGWindowLayer as String] as? Int,
              let b = info[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
        self.init(id: id, pid: pid, layer: layer, alpha: (info[kCGWindowAlpha as String] as? Double) ?? 1, bounds: rect)
    }
}

public enum WindowGeometry {
    /// Ordinary document windows only: no menus, tooltips, popovers or hidden helper windows.
    public static func isMainWindow(_ w: ServerWindow) -> Bool {
        w.layer == 0 && w.alpha > 0.01 && w.bounds.width >= 240 && w.bounds.height >= 160
    }

    /// Converts window-server coordinates (origin top-left of the primary display, y down) to
    /// AppKit coordinates (origin bottom-left of the primary display, y up).
    public static func appKitRect(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
}
