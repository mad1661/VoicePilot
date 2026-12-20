import Foundation

public enum FusedTargetSource: String, Codable, Equatable, Sendable {
    case ax
    case ocr
    case axAndOCR = "ax+ocr"
}

public struct FusedRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2.0 }
    public var midY: Double { y + height / 2.0 }
    public var area: Double { max(0, width) * max(0, height) }

    public func contains(x px: Double, y py: Double) -> Bool {
        px >= minX && px <= maxX && py >= minY && py <= maxY
    }

    public func intersectionArea(with other: FusedRect) -> Double {
        let ix = max(0, min(maxX, other.maxX) - max(minX, other.minX))
        let iy = max(0, min(maxY, other.maxY) - max(minY, other.minY))
        return ix * iy
    }

    public func iou(with other: FusedRect) -> Double {
        let inter = intersectionArea(with: other)
        guard inter > 0 else { return 0 }
        let union = area + other.area - inter
        guard union > 0 else { return 0 }
        return inter / union
    }
}

public struct RawAXTarget: Equatable, Sendable {
    public let label: String
    public let role: String
    public let screenRect: FusedRect
    public let isPopup: Bool
    public let isCloseButton: Bool
    public let axIndex: Int

    public init(
        label: String,
        role: String,
        screenRect: FusedRect,
        isPopup: Bool = false,
        isCloseButton: Bool = false,
        axIndex: Int
    ) {
        self.label = label
        self.role = role
        self.screenRect = screenRect
        self.isPopup = isPopup
        self.isCloseButton = isCloseButton
        self.axIndex = axIndex
    }
}

public struct RawOCRTarget: Equatable, Sendable {
    public let text: String
    public let screenRect: FusedRect
    public let confidence: Float

    public init(text: String, screenRect: FusedRect, confidence: Float) {
        self.text = text
        self.screenRect = screenRect
        self.confidence = confidence
    }
}

public struct FusedTarget: Codable, Equatable, Sendable {
    public let id: Int
    public let label: String
    public let role: String
    public let source: FusedTargetSource
    public let screenRect: FusedRect
    public let imageRect: FusedRect
    public let isPopup: Bool
    public let isCloseButton: Bool
    public let axIndex: Int?

    public init(
        id: Int,
        label: String,
        role: String,
        source: FusedTargetSource,
        screenRect: FusedRect,
        imageRect: FusedRect,
        isPopup: Bool,
        isCloseButton: Bool,
        axIndex: Int?
    ) {
        self.id = id
        self.label = label
        self.role = role
        self.source = source
        self.screenRect = screenRect
        self.imageRect = imageRect
        self.isPopup = isPopup
        self.isCloseButton = isCloseButton
        self.axIndex = axIndex
    }
}

/// Deduplicates and fuses Accessibility controls + Apple Vision OCR boxes into one numbered Set-of-Marks target list.
public enum UnifiedScreenFusion {
    private struct MutableEntry {
        var label: String
        var role: String
        var source: FusedTargetSource
        var screenRect: FusedRect
        var isPopup: Bool
        var isCloseButton: Bool
        var axIndex: Int?
        var priority: Int
    }

    public static func toImageRect(
        _ rect: FusedRect,
        windowOriginX: Double,
        windowOriginY: Double,
        windowWidth: Double,
        windowHeight: Double,
        imageWidth: Int,
        imageHeight: Int
    ) -> FusedRect {
        guard windowWidth > 0, windowHeight > 0, imageWidth > 0, imageHeight > 0 else {
            return FusedRect(x: 0, y: 0, width: 0, height: 0)
        }
        let sx = Double(imageWidth) / windowWidth
        let sy = Double(imageHeight) / windowHeight
        return FusedRect(
            x: (rect.x - windowOriginX) * sx,
            y: (rect.y - windowOriginY) * sy,
            width: rect.width * sx,
            height: rect.height * sy
        )
    }

    private static func interactivePriority(role: String, isPopup: Bool, isCloseButton: Bool, source: FusedTargetSource, labelLength: Int) -> Int {
        let popupBonus = isPopup ? 0 : 100
        if isCloseButton { return popupBonus + 0 }
        let low = role.lowercased()
        if ["axbutton", "button", "closebutton", "axlink", "link", "axradiobutton", "radiobutton",
            "axmenubutton", "menubutton", "axpopupbutton", "popupbutton", "axcheckbox", "checkbox",
            "axtextfield", "textfield", "axtab", "tab"].contains(low) {
            return popupBonus + (source == .axAndOCR ? 10 : 20)
        }
        if source == .ocr {
            // Short button-like OCR labels rank ahead of long body paragraphs.
            return popupBonus + (labelLength <= 28 ? 30 : 60)
        }
        return popupBonus + 50
    }

    private static func overlaps(_ axRect: FusedRect, _ ocrRect: FusedRect) -> Bool {
        if axRect.iou(with: ocrRect) >= 0.25 { return true }
        if axRect.contains(x: ocrRect.midX, y: ocrRect.midY) && axRect.area <= max(ocrRect.area * 12.0, 25000) {
            return true
        }
        if ocrRect.contains(x: axRect.midX, y: axRect.midY) && ocrRect.area <= max(axRect.area * 4.0, 12000) {
            return true
        }
        return false
    }

    public static func fuse(
        axTargets: [RawAXTarget],
        ocrTargets: [RawOCRTarget],
        windowOriginX: Double,
        windowOriginY: Double,
        windowWidth: Double,
        windowHeight: Double,
        imageWidth: Int,
        imageHeight: Int,
        maxTargets: Int = 90
    ) -> [FusedTarget] {
        let winBounds = FusedRect(x: windowOriginX, y: windowOriginY, width: windowWidth, height: windowHeight)
        var entries = [MutableEntry]()

        // 1. Seed with AX targets that fall inside the captured window
        for ax in axTargets {
            guard ax.screenRect.width > 1, ax.screenRect.height > 1,
                  winBounds.contains(x: ax.screenRect.midX, y: ax.screenRect.midY) else { continue }
            let cleanLabel = ax.label.trimmingCharacters(in: .whitespacesAndNewlines)
            // Skip duplicate AX entries at nearly identical bounds
            if entries.contains(where: { $0.screenRect.iou(with: ax.screenRect) >= 0.85 && $0.label.caseInsensitiveCompare(cleanLabel) == .orderedSame }) {
                continue
            }
            let normRole = ax.isCloseButton ? "closeButton" : normalizeRole(ax.role)
            let prio = interactivePriority(role: normRole, isPopup: ax.isPopup, isCloseButton: ax.isCloseButton, source: .ax, labelLength: cleanLabel.count)
            entries.append(MutableEntry(
                label: cleanLabel,
                role: normRole,
                source: .ax,
                screenRect: ax.screenRect,
                isPopup: ax.isPopup,
                isCloseButton: ax.isCloseButton,
                axIndex: ax.axIndex,
                priority: prio
            ))
        }

        // 2. Merge OCR targets into overlapping AX entries, or add as standalone OCR targets
        for ocr in ocrTargets {
            let cleanText = ocr.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanText.isEmpty, ocr.confidence >= 0.45,
                  ocr.screenRect.width > 2, ocr.screenRect.height > 2,
                  winBounds.contains(x: ocr.screenRect.midX, y: ocr.screenRect.midY) else { continue }

            // Find best overlapping AX entry (prefer tightest area / highest IoU)
            var bestIdx: Int? = nil
            var bestScore: Double = -1
            for i in entries.indices where entries[i].axIndex != nil {
                if overlaps(entries[i].screenRect, ocr.screenRect) {
                    let iou = entries[i].screenRect.iou(with: ocr.screenRect)
                    let score = iou + (1.0 / max(1.0, entries[i].screenRect.area / 1000.0))
                    if score > bestScore {
                        bestScore = score
                        bestIdx = i
                    }
                }
            }
            if let idx = bestIdx {
                entries[idx].source = .axAndOCR
                if entries[idx].label.isEmpty {
                    entries[idx].label = cleanText
                } else if entries[idx].label.caseInsensitiveCompare(cleanText) != .orderedSame &&
                          !entries[idx].label.lowercased().contains(cleanText.lowercased()) &&
                          cleanText.count <= 40 {
                    // Keep AX label as primary and preserve OCR text if distinct and concise
                    entries[idx].label = entries[idx].label + " / " + cleanText
                }
                entries[idx].priority = interactivePriority(
                    role: entries[idx].role,
                    isPopup: entries[idx].isPopup,
                    isCloseButton: entries[idx].isCloseButton,
                    source: .axAndOCR,
                    labelLength: entries[idx].label.count
                )
            } else {
                // Skip near-duplicate OCR boxes
                if entries.contains(where: { $0.source == .ocr && $0.screenRect.iou(with: ocr.screenRect) >= 0.7 }) {
                    continue
                }
                let prio = interactivePriority(role: "text", isPopup: false, isCloseButton: false, source: .ocr, labelLength: cleanText.count)
                entries.append(MutableEntry(
                    label: String(cleanText.prefix(64)),
                    role: "text",
                    source: .ocr,
                    screenRect: ocr.screenRect,
                    isPopup: false,
                    isCloseButton: false,
                    axIndex: nil,
                    priority: prio
                ))
            }
        }

        // 3. Prioritize, cap at maxTargets, then sort visually top-to-bottom, left-to-right for natural #1..#N tags
        let prioritized = entries.sorted { a, b in
            if a.priority != b.priority { return a.priority < b.priority }
            if abs(a.screenRect.midY - b.screenRect.midY) > 12 { return a.screenRect.midY < b.screenRect.midY }
            return a.screenRect.midX < b.screenRect.midX
        }.prefix(max(1, maxTargets))

        let readingOrder = prioritized.sorted { a, b in
            if abs(a.screenRect.midY - b.screenRect.midY) > 14 { return a.screenRect.midY < b.screenRect.midY }
            return a.screenRect.midX < b.screenRect.midX
        }

        return readingOrder.enumerated().map { idx, e in
            let imgRect = toImageRect(
                e.screenRect,
                windowOriginX: windowOriginX,
                windowOriginY: windowOriginY,
                windowWidth: windowWidth,
                windowHeight: windowHeight,
                imageWidth: imageWidth,
                imageHeight: imageHeight
            )
            return FusedTarget(
                id: idx + 1,
                label: e.label,
                role: e.role,
                source: e.source,
                screenRect: e.screenRect,
                imageRect: imgRect,
                isPopup: e.isPopup,
                isCloseButton: e.isCloseButton,
                axIndex: e.axIndex
            )
        }
    }

    public static func renderTable(_ targets: [FusedTarget], imageScale: Double = 1) -> String {
        guard !targets.isEmpty else { return "(no fused targets)" }
        return targets.map { t in
            let clean = t.label.replacingOccurrences(of: "\"", with: "'")
            let px = Int((t.imageRect.midX * imageScale).rounded())
            let py = Int((t.imageRect.midY * imageScale).rounded())
            let popupTag = t.isPopup ? " [popup]" : ""
            return "#\(t.id) [\(t.source.rawValue)]\(popupTag) \(t.role) \"\(clean)\" @(\(px),\(py))"
        }.joined(separator: "\n")
    }

    private static func normalizeRole(_ role: String) -> String {
        if role.hasPrefix("AX") && role.count > 2 {
            let trimmed = String(role.dropFirst(2))
            return trimmed.prefix(1).lowercased() + trimmed.dropFirst()
        }
        return role
    }
}
