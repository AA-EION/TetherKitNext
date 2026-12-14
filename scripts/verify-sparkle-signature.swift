// Verifies a Sparkle EdDSA (Ed25519) signature with the public key a built app
// carries, the same check the installed app performs before installing.
//
// Usage: swift scripts/verify-sparkle-signature.swift <app> <file> <base64 signature>
//
// Why: sign_update signs with the private key from the CI secret, while the app
// embeds the public key from a repository variable. If the two ever stop being
// a pair, every user's update would be rejected as "improperly signed", and
// the only way out would be a manual download. The release job runs this
// before publishing so a mismatch fails the release instead.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    fail("usage: verify-sparkle-signature.swift <app> <file> <base64 signature>")
}

let infoURL = URL(fileURLWithPath: arguments[1]).appendingPathComponent("Contents/Info.plist")
guard let info = NSDictionary(contentsOf: infoURL),
      let publicKeyText = info["SUPublicEDKey"] as? String else {
    fail("\(infoURL.path) has no SUPublicEDKey")
}
guard let publicKeyData = Data(base64Encoded: publicKeyText),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData) else {
    fail("SUPublicEDKey is not a base64 Ed25519 public key")
}
guard let signature = Data(base64Encoded: arguments[3]) else {
    fail("the signature is not base64")
}
guard let payload = FileManager.default.contents(atPath: arguments[2]) else {
    fail("cannot read \(arguments[2])")
}
guard publicKey.isValidSignature(signature, for: payload) else {
    fail("the signature does not verify with the app's SUPublicEDKey: "
         + "SPARKLE_ED_PRIVATE_KEY and SPARKLE_ED_PUBLIC_KEY are not a pair")
}
print("✓ update signature verifies with the app's public key")
