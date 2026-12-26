import CryptoKit
import LocalAuthentication

/// Opens the notes with a finger. The password is sealed with a key that never leaves the Secure Enclave of this Mac,
/// and the Enclave uses that key only after Touch ID. New fingerprints on the Mac make it useless: then the password is asked again.
enum Touch {
    struct Box: Codable, Equatable { var key: Data, side: Data, sealed: Data }

    static var works: Bool { SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    private static func secret(_ s: SharedSecret, _ side: Data) -> SymmetricKey {
        s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: side, sharedInfo: Data("mica touch id".utf8), outputByteCount: 32)
    }

    static func box(_ password: String, finger: Bool = true) -> Box? {
        guard let a = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, finger ? [.privateKeyUsage, .biometryCurrentSet] : .privateKeyUsage, nil),
              let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: a) else { return nil }
        let mine = P256.KeyAgreement.PrivateKey(), side = mine.publicKey.rawRepresentation
        guard let s = try? mine.sharedSecretFromKeyAgreement(with: key.publicKey), let d = try? ChaChaPoly.seal(Data(password.utf8), using: secret(s, side)) else { return nil }
        return Box(key: key.dataRepresentation, side: side, sealed: d.combined)
    }

    /// macOS shows its Touch ID window here, so this waits away from the main thread.
    static func open(_ b: Box, _ c: LAContext = LAContext(), then f: @escaping (String?) -> Void) {
        c.localizedReason = "open your notes"
        c.localizedFallbackTitle = ""
        DispatchQueue.global(qos: .userInitiated).async {
            var out: String?
            if let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: b.key, authenticationContext: c), let side = try? P256.KeyAgreement.PublicKey(rawRepresentation: b.side),
               let s = try? key.sharedSecretFromKeyAgreement(with: side), let x = try? ChaChaPoly.SealedBox(combined: b.sealed), let d = try? ChaChaPoly.open(x, using: secret(s, b.side)) {
                out = String(data: d, encoding: .utf8)
            }
            DispatchQueue.main.async { f(out) }
        }
    }
}
