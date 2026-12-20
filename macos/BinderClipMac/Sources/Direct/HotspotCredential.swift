import LocalAuthentication
import Foundation
import Security

/// One optional credential per phone, usable only for the selected SSID.
struct HotspotCredential {
    let service: String
    init(service: String = (Bundle.main.bundleIdentifier ?? "BinderClip.tests") + ".hotspot") {
        self.service = service
    }

    private func query(_ peer: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: peer, kSecAttrSynchronizable as String: false]
    }

    func save(_ password: String, peer: String, network: String) -> Bool {
        guard !password.isEmpty, password.utf8.count <= 64,
              !password.contains(where: { $0.isNewline || $0 == "\0" }) else { return false }
        let attributes: [String: Any] = [kSecAttrGeneric as String: Data(network.utf8),
                                        kSecValueData as String: Data(password.utf8)]
        let match = query(peer)
        let status = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        return SecItemAdd(match.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }

    func read(peer: String, network: String) -> Data? {
        var match = query(peer)
        match[kSecReturnAttributes as String] = true
        match[kSecReturnData as String] = true
        let context = LAContext()
        context.interactionNotAllowed = true
        match[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        guard SecItemCopyMatching(match as CFDictionary, &item) == errSecSuccess,
              let values = item as? [String: Any],
              values[kSecAttrGeneric as String] as? Data == Data(network.utf8) else { return nil }
        return values[kSecValueData as String] as? Data
    }

    func remove(peer: String) { SecItemDelete(query(peer) as CFDictionary) }
}

struct HotspotProfile {
    let network: String
    let password: String

    init?(_ value: String) {
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2, let ssid = Data(base64Encoded: String(fields[0])),
              (1...32).contains(ssid.count), let name = String(data: ssid, encoding: .utf8),
              !name.hasPrefix("-"), !name.contains(where: { $0.isNewline || $0 == "\0" }),
              let secret = Data(base64Encoded: String(fields[1])), (8...64).contains(secret.count),
              let key = String(data: secret, encoding: .utf8),
              !key.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
        network = name
        password = key
    }
}
