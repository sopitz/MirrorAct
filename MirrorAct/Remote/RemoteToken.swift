// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

/// The token of the remote API. Whoever sends it controls every mirrored device, so it is made
/// from the system's random numbers, kept in the user's login keychain (`RemoteTokenStore`) and
/// never written to the preferences or the log.
enum RemoteToken {
    /// What every token starts with, so that one found in a file or a shell history can be told
    /// for what it is
    static let prefix = "mirroract_"
    /// Random bytes in a token: 256 bits
    static let byteCount = 32

    /// A new token: `prefix` and 32 random bytes as base64url without padding (43 characters)
    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            // never seen on macOS; the system's generator behind random(in:) is just as unguessable
            var generator = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        return prefix + base64url(Data(bytes))
    }

    /// Base64 with the characters of URLs and file names (- and _ for + and /), without padding:
    /// a token goes into shell commands and headers as it is
    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Where the token of the remote API is kept: one generic password in the login keychain, filed
/// under a service name of its own, apart from the API keys of the language model services
/// (`KeychainStore`). Like those, it is replaced rather than updated, so that the item belongs to
/// the build that wrote it and macOS hands it out without asking.
///
/// The controller asks the store only once the API is turned on, so that macOS has nothing to ask
/// the user about while it is off. The tests and, in debug builds, a token given at launch use a
/// store in memory (`memory`).
struct RemoteTokenStore {
    enum Lookup: Equatable {
        case found(String)
        case missing
        /// the keychain did not hand it out (the user said no to macOS's question, the keychain
        /// is locked …): the item stays, nothing replaces it without the user's doing
        case unreadable
    }

    /// May wait while macOS asks the user for the keychain item; the controller calls it on
    /// another thread than the main one
    var load: () -> Lookup
    /// false = the keychain did not take the token
    var save: (_ token: String) -> Bool

    /// The keychain's name for the items. The tests run inside the app and get a name of their
    /// own, so that nothing they store or leave behind can ever be taken for the user's token.
    static let service = (Bundle.main.bundleIdentifier ?? "io.github.sopitz.MirrorAct")
        + (AppDelegate.isTesting ? ".remote-api.tests" : ".remote-api")
    static let account = "token"

    /// The app's token in the login keychain
    static let keychain = keychain(service: service, account: account)

    static func keychain(service: String, account: String) -> RemoteTokenStore {
        // always the class, the service and the account, so that no item of another app is meant
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        return RemoteTokenStore(load: {
            var query = item
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return .missing }
            guard status == errSecSuccess, let data = result as? Data,
                  let token = String(data: data, encoding: .utf8), !token.isEmpty else {
                Log.error("Keychain: the token of the remote API could not be read (OSStatus \(status))")
                return .unreadable
            }
            return .found(token)
        }, save: { token in
            var status = SecItemDelete(item as CFDictionary)
            if status == errSecItemNotFound { status = errSecSuccess }
            if status == errSecSuccess {
                var attributes = item
                attributes[kSecValueData as String] = Data(token.utf8)
                // what Keychain Access shows as the item's name
                attributes[kSecAttrLabel as String] = "MirrorAct Remote API"
                status = SecItemAdd(attributes as CFDictionary, nil)
            }
            if status != errSecSuccess {
                Log.error("Keychain: the token of the remote API could not be stored (OSStatus \(status))")
            }
            return status == errSecSuccess
        })
    }

    /// Removes an item of `keychain(service:account:)` (for the tests, which clean up after
    /// themselves)
    @discardableResult
    static func removeKeychainItem(service: String, account: String) -> Bool {
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account] as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// A store in memory, starting with `token`: for the tests, and for a token given at launch
    static func memory(_ token: String? = nil) -> RemoteTokenStore {
        final class Box: @unchecked Sendable {
            var token: String?
            init(_ token: String?) { self.token = token }
        }
        let box = Box(token)
        return RemoteTokenStore(load: { box.token.map(Lookup.found) ?? .missing },
                                save: { token in
                                    box.token = token
                                    return true
                                })
    }
}
