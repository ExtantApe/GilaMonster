import Foundation

public struct BrandWordmark {
    public static let name = "GilaMonster"
    public static let width = 55.0
    public static let rows = 7.0

    public let rects: [CGRect]
    /// A nil ink value means the SVG uses currentColor.
    public let ink: UInt32?

    public static func file(suppliedColor: Bool, dark: Bool) -> String {
        let variant = suppliedColor ? "currentcolor" : (dark ? "cream" : "ink")
        return "gilamonster-pixel-a-\(variant).svg"
    }

    public static func height(for points: Double) -> Double { max(16, points) }

    public static func load(_ candidates: [URL]) -> Self? {
        for url in candidates {
            if let svg = try? String(contentsOf: url, encoding: .utf8), let art = Self(svg: svg) { return art }
        }
        return nil
    }

    /// The shipped pixel SVGs use one path made entirely of horizontal runs of square pixels.
    public init?(svg: String) {
        guard let document = try? XMLDocument(xmlString: svg, options: [.nodeLoadExternalEntitiesNever]),
              let root = document.rootElement(), root.localName == "svg",
              root.attribute(forName: "viewBox")?.stringValue == "0 0 55.000 7",
              let path = root.elements(forLocalName: "path", uri: root.uri).first,
              let fill = path.attribute(forName: "fill")?.stringValue,
              let commands = path.attribute(forName: "d")?.stringValue else { return nil }
        if fill == "currentColor" {
            ink = nil
        } else {
            guard fill.first == "#", fill.count == 7, let hex = UInt32(fill.dropFirst(), radix: 16) else { return nil }
            ink = hex
        }

        let run = #/M([0-9.]+) ([0-9]+)h([0-9.]+)v1h-([0-9.]+)z/#
        var remaining = commands[...]
        var rects: [CGRect] = []
        while !remaining.isEmpty {
            guard let match = remaining.prefixMatch(of: run),
                  let x = Double(match.1), let y = Double(match.2), let width = Double(match.3),
                  width > 0, width == Double(match.4), x + width <= Self.width, y < Self.rows else { return nil }
            rects.append(CGRect(x: x, y: y, width: width, height: 1))
            remaining = remaining[match.range.upperBound...]
        }
        guard !rects.isEmpty else { return nil }
        self.rects = rects
    }
}
