import AppKit
import ApplicationServices

/// Where words are on screen in web-based fields: Chrome, and Electron apps such as Claude, Slack and Codex.
/// Their text area doesn't answer "where is this range" itself (`AX.bounds` gets nothing), so without this the
/// field only gets the count badge and no underlines. Two other ways to ask, tried in this order:
/// 1. the pieces of text inside the field (its static-text descendants) do answer for their own text, so a range
///    of the field's text is mapped onto them;
/// 2. text markers, the web way to point into text.
/// Both check that they are pointing at the right words before a position is used.
@MainActor
enum WebText {
    /// A piece of text inside the field: `range` is where its text sits in the field's text, and `skip` how many
    /// characters of its own text come before that (leading spaces the field's text doesn't have).
    struct Place: Equatable { let range: NSRange; let skip: Int }
    private struct Piece { let el: AXUIElement; let place: Place }

    private static var field: AXUIElement?
    private static var fieldText = ""
    private static var pieces: [Piece] = []
    private static var markers = false
    private static var walked = Date.distantPast

    /// Screen rects (top-left origin, global) of `range` in the field's `text`, one per line. Empty when the app
    /// gives no positions this way either.
    static func rects(_ el: AXUIElement, _ range: NSRange, text: String?) -> [CGRect] {
        guard let text, range.length > 0, NSMaxRange(range) <= (text as NSString).length else { return [] }
        let ns = text as NSString
        if field.map({ CFEqual($0, el) }) != true || fieldText != text { walk(el, text: ns) }
        var out = measure(el, range, text: ns)
        // The app can rebuild its text without changing it, and the pieces we hold are then gone: look again,
        // at most once a second.
        if out.isEmpty, !pieces.isEmpty || markers, Date().timeIntervalSince(walked) > 1 {
            walk(el, text: ns)
            out = measure(el, range, text: ns)
        }
        return out
    }

    private static func measure(_ el: AXUIElement, _ range: NSRange, text: NSString) -> [CGRect] {
        let out = byPieces(range, text: text)
        if !out.isEmpty || !markers { return out }
        return split(range, text: text) { markerBounds(el, $0, text: text) }
    }

    // MARK: The pieces of text inside the field

    private static func walk(_ root: AXUIElement, text: NSString) {
        let start = Date()
        field = root
        fieldText = text as String
        walked = start
        var nodes = 0
        var roles: [String: Int] = [:]
        var leaves: [(el: AXUIElement, text: String)] = []
        func visit(_ el: AXUIElement, depth: Int) {
            guard nodes < 400, depth < 14 else { return }
            nodes += 1
            let role = AX.role(el)
            roles[role, default: 0] += 1
            if role == (kAXStaticTextRole as String) {
                if let t = AX.string(el, kAXValueAttribute), !t.isEmpty { leaves.append((el, t)) }
                return
            }
            for child in (AX.raw(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { visit(child, depth: depth + 1) }
        }
        for child in (AX.raw(root, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { visit(child, depth: 0) }
        let places = place(leaves.map(\.text), in: text)
        pieces = zip(leaves, places).compactMap { leaf, p in p.map { Piece(el: leaf.el, place: $0) } }
        markers = parameterNames(root).contains("AXTextMarkerForIndex")
        let names = roles.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(5).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        Log.write("web text: \(pieces.count) of \(leaves.count) pieces placed, \(nodes) nodes (\(names)), markers \(markers), \(Int(Date().timeIntervalSince(start) * 1000)) ms", key: "webtext")
    }

    /// Where each piece of text sits in the field's text. The pieces come in reading order, so each one is looked
    /// for after the one before it; one that isn't there (a label, a placeholder) gets no place.
    static func place(_ leaves: [String], in text: NSString) -> [Place?] {
        var cursor = 0
        return leaves.map { leaf in
            let rest = NSRange(location: cursor, length: text.length - cursor)
            var found = text.range(of: leaf, options: .literal, range: rest)
            var skip = 0
            if found.location == NSNotFound {
                let trimmed = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                found = text.range(of: trimmed, options: .literal, range: rest)
                skip = (leaf as NSString).range(of: trimmed, options: .literal).location
                guard found.location != NSNotFound else { return nil }
            }
            // A piece of a letter or two is only trusted right where the last one ended.
            let gap = text.substring(with: NSRange(location: cursor, length: found.location - cursor))
            if found.length < 3, !gap.allSatisfy(\.isWhitespace) { return nil }
            cursor = NSMaxRange(found)
            return Place(range: found, skip: skip)
        }
    }

    private static func byPieces(_ range: NSRange, text: NSString) -> [CGRect] {
        var out: [CGRect] = []
        for p in pieces {
            let part = NSIntersectionRange(p.place.range, range)
            guard part.length > 0 else { continue }
            let rects = split(part, text: text) { r in
                AX.bounds(p.el, NSRange(location: r.location - p.place.range.location + p.place.skip, length: r.length))
            }
            for r in rects {
                // Two pieces on one line (a link inside a sentence) make one underline.
                if let last = out.last, abs(last.midY - r.midY) < min(last.height, r.height) / 2, r.minX - last.maxX < 12, r.minX >= last.minX {
                    out[out.count - 1] = last.union(r)
                } else {
                    out.append(r)
                }
            }
        }
        return out
    }

    /// One rect when the range is on one line, else a rect per line, measured word by word.
    private static func split(_ range: NSRange, text: NSString, measure: (NSRange) -> CGRect?) -> [CGRect] {
        guard let full = measure(range) else { return [] }
        let line = measure(NSRange(location: range.location, length: 1))?.height ?? full.height
        if full.height < max(line, 8) * 1.6 { return [full] }
        var words: [NSRange] = []
        text.enumerateSubstrings(in: range, options: .byWords) { _, wr, _, stop in
            words.append(wr)
            if words.count >= 80 { stop.pointee = true }
        }
        var out: [CGRect] = []
        for wr in words {
            guard let b = measure(wr) else { continue }
            if let last = out.last, abs(last.midY - b.midY) < line / 2 {
                out[out.count - 1] = last.union(b)
            } else {
                out.append(b)
            }
        }
        return out
    }

    // MARK: Text markers

    private static func ask(_ el: AXUIElement, _ name: String, _ param: CFTypeRef) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, name as CFString, param, &v) == .success else { return nil }
        return v
    }

    private static func parameterNames(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyParameterizedAttributeNames(el, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    /// The rect of `range`, but only when the app's own text for that marker range is the text we mean: an index can
    /// count from somewhere else than the start of the field.
    private static func markerBounds(_ el: AXUIElement, _ range: NSRange, text: NSString) -> CGRect? {
        guard let a = ask(el, "AXTextMarkerForIndex", NSNumber(value: range.location)),
              let b = ask(el, "AXTextMarkerForIndex", NSNumber(value: NSMaxRange(range))),
              let both = ask(el, "AXTextMarkerRangeForUnorderedTextMarkers", [a, b] as CFArray),
              (ask(el, "AXStringForTextMarkerRange", both) as? String) == text.substring(with: range),
              let v = ask(el, "AXBoundsForTextMarkerRange", both), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(v as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }
}
