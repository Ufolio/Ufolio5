import Foundation

func registerAddressInputTests() {
    let search: (String) -> URL = { q in
        var c = URLComponents(string: "https://s.test/")!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        return c.url!
    }
    func r(_ s: String) -> String? { AddressInput.resolve(s, search: search)?.absoluteString }
    let cases: [(String, String?)] = [
        ("example.com", "https://example.com"),
        ("nas:5000", "http://nas:5000"),
        ("devbox:8080/admin", "http://devbox:8080/admin"),
        ("nas:abc", "https://s.test/?q=nas:abc"),
        ("example.com.", "https://example.com."),
        ("https://example.com/my file.pdf", "https://example.com/my%20file.pdf"),
        ("what is https", "https://s.test/?q=what%20is%20https"),
        ("https://a.b/c", "https://a.b/c"),
        ("localhost:3000", "http://localhost:3000"),
        ("localhost", "http://localhost"),
        ("192.168.1.1", "http://192.168.1.1"),
        ("printer.local", "http://printer.local"),
        ("example.com/path?x=1", "https://example.com/path?x=1"),
        ("hello world", search("hello world").absoluteString),
        ("e.g. this", search("e.g. this").absoluteString),
        ("what is 2.5", search("what is 2.5").absoluteString),
        ("2.5", search("2.5").absoluteString),
        ("swift", search("swift").absoluteString),
        ("  example.com  ", "https://example.com"),
        ("", nil),
        ("   ", nil),
        ("about:blank", "about:blank"),
    ]
    for (input, want) in cases {
        test("address \"\(input)\"") { expect(r(input) == want, "got \(r(input) ?? "nil"), want \(want ?? "nil")") }
    }
}
