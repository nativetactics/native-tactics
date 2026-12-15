import CryptoKit
import Foundation

// Release-author check only. No Keychain lookup, network access or private material.
struct VerificationInput: Decodable {
    let publicKey: Data
    let signature: Data
    let payload: Data
}

let data = FileHandle.standardInput.readDataToEndOfFile()
guard let input = try? JSONDecoder().decode(VerificationInput.self, from: data),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: input.publicKey),
      key.isValidSignature(input.signature, for: input.payload) else { exit(1) }
