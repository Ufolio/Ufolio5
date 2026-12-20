import Foundation

/// Anything kept in The Vault besides passwords and cards: bank accounts, addresses and other
/// details for forms, PINs, notes, or whatever you like, each as a list of labelled fields.
struct VaultItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case bank, identity, pin, note, other
        var id: String { rawValue }

        var title: String {
            switch self {
            case .bank: "Bank Account"
            case .identity: "Address & Details"
            case .pin: "PIN"
            case .note: "Secure Note"
            case .other: "Other"
            }
        }
        var plural: String {
            switch self {
            case .bank: "Bank Accounts"
            case .identity: "Addresses & Details"
            case .pin: "PINs"
            case .note: "Secure Notes"
            case .other: "Other"
            }
        }
        var symbol: String {
            switch self {
            case .bank: "building.columns.fill"
            case .identity: "person.text.rectangle.fill"
            case .pin: "circle.grid.3x3.fill"
            case .note: "note.text"
            case .other: "archivebox.fill"
            }
        }

        /// The fields a new one starts with (any can be left empty, renamed or added to).
        var template: [Field] {
            switch self {
            case .bank: [
                Field(label: "Name on Account", key: "bank-name"),
                Field(label: "Bank"),
                Field(label: "Sort Code", key: "sort-code"),
                Field(label: "Account Number", secret: true, key: "account-number"),
                Field(label: "IBAN", secret: true, key: "iban"),
                Field(label: "BIC / SWIFT", key: "bic"),
            ]
            case .identity: [
                Field(label: "Full Name", key: "name"),
                Field(label: "Email", key: "email"),
                Field(label: "Phone", key: "tel"),
                Field(label: "Organisation", key: "organization"),
                Field(label: "Address Line 1", key: "address-line1"),
                Field(label: "Address Line 2", key: "address-line2"),
                Field(label: "Town or City", key: "address-level2"),
                Field(label: "County or State", key: "address-level1"),
                Field(label: "Postcode", key: "postal-code"),
                Field(label: "Country", key: "country-name"),
            ]
            case .pin: [
                Field(label: "For", key: nil),
                Field(label: "PIN", secret: true),
            ]
            case .note, .other: []
            }
        }
    }

    struct Field: Codable, Identifiable, Hashable {
        var id = UUID()
        var label: String
        var value = ""
        /// Hidden until you choose to see it.
        var secret = false
        /// What it fills on web forms (the HTML autocomplete name), if anything.
        var key: String?
    }

    var id = UUID()
    var kind: Kind
    var title: String
    var fields: [Field]
    var notes = ""
    var created = Date()
    var modified = Date()

    init(kind: Kind, title: String = "") {
        self.kind = kind
        self.title = title
        fields = kind.template
    }

    /// The value of the field that fills `key` on forms.
    func value(for key: String) -> String? {
        fields.first { $0.key == key && !$0.value.isEmpty }?.value
    }

    /// An address card's details as form values keyed by HTML autocomplete names (the same shape
    /// as the Contacts card AutoFill used before).
    var formFields: [String: String] {
        var f: [String: String] = [:]
        for field in fields { if let key = field.key, !field.value.isEmpty { f[key] = field.value } }
        if let name = f["name"] {
            let parts = name.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count > 1 {
                f["given-name"] = f["given-name"] ?? String(parts.first!)
                f["family-name"] = f["family-name"] ?? parts.dropFirst().joined(separator: " ")
            }
        }
        if f["tel-national"] == nil { f["tel-national"] = f["tel"] }
        let street = [f["address-line1"], f["address-line2"]].compactMap { $0 }.filter { !$0.isEmpty }
        if !street.isEmpty, f["street-address"] == nil { f["street-address"] = street.joined(separator: ", ") }
        return f
    }

    /// What a list row says under its title.
    var summary: String {
        switch kind {
        case .bank:
            let number = value(for: "account-number").map { "•••• " + String($0.filter(\.isNumber).suffix(4)) }
            return [fields.first { $0.label == "Bank" }?.value, number].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .identity:
            return [value(for: "email"), value(for: "postal-code")].compactMap { $0 }.joined(separator: " · ")
        case .pin:
            return fields.first { $0.label == "For" }?.value ?? ""
        case .note:
            return String(notes.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces)
        case .other where record != nil:
            return recordSummary
        case .other:
            return fields.first { !$0.secret && !$0.value.isEmpty }?.value ?? ""
        }
    }

    /// Whether `query` (already lowercased) is in its title, its labels, or its fields that aren't secret.
    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        if title.lowercased().contains(query) || kindTitle.lowercased().contains(query) { return true }
        if notes.lowercased().contains(query) { return true }
        return fields.contains { $0.label.lowercased().contains(query) || (!$0.secret && $0.value.lowercased().contains(query)) }
    }
}

/// The Vault's other things (Vault.Contents.items): read and changed like passwords, off the
/// main thread, and only while The Vault is unlocked.
enum VaultItems {
    static func all() -> [VaultItem] { Vault.read().items ?? [] }

    @discardableResult
    static func save(_ item: VaultItem) -> Bool {
        Vault.update { contents in
            var items = contents.items ?? []
            var item = item
            item.modified = Date()
            if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item } else { items.append(item) }
            contents.items = items
        }
    }

    @discardableResult
    static func delete(_ id: UUID) -> Bool {
        Vault.update { contents in contents.items?.removeAll { $0.id == id } }
    }

    /// The address cards, for filling forms (most recently changed first).
    static func identities() -> [VaultItem] {
        all().filter { $0.kind == .identity }.sorted { $0.modified > $1.modified }
    }
}
