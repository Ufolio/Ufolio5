import Foundation

extension String {
    /// Whether `needle` appears in this text, byte for byte: for text already lower-cased, as suggestions compare it.
    /// Foundation's `contains` took about 3 µs a title (30 ms a keystroke over 10,000 pages of history); this takes 0.1.
    func containsBytes(_ needle: String) -> Bool {
        var haystack = self, needle = needle
        return haystack.withUTF8 { h in
            needle.withUTF8 { n in n.isEmpty || (n.count <= h.count && memmem(h.baseAddress, h.count, n.baseAddress, n.count) != nil) }
        }
    }
}
