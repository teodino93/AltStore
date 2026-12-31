//
//  WireGuardProfileTests.swift
//  AltTests
//

import CryptoKit
import XCTest
@testable import AltStore

final class WireGuardProfileTests: XCTestCase
{
    func testReexportUsesTheSameIdentityAndDifferentInstallsAreIndependent() throws
    {
        let identity = WireGuardIdentity()
        let restored = try WireGuardIdentity(data: identity.data)
        XCTAssertTrue(restored.configuration == identity.configuration)
        XCTAssertTrue(restored.clientPublicKey == identity.clientPublicKey)
        XCTAssertFalse(identity.configuration == WireGuardIdentity().configuration)
        XCTAssertThrowsError(try WireGuardIdentity(data: identity.data.dropLast()))
    }

    func testLocalProfileMatchesBothPeersAndRoutesOnlyOneAddress() throws
    {
        let identity = WireGuardIdentity()
        let lines = identity.configuration.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 8)
        XCTAssertTrue(lines.filter { $0.hasPrefix("AllowedIPs") } == ["AllowedIPs = 10.7.0.1/32"])
        XCTAssertTrue(lines.filter { $0.hasPrefix("Endpoint") } == ["Endpoint = 127.0.0.1:51820"])
        XCTAssertTrue(lines.contains("Address = 10.7.0.10/32"))
        XCTAssertFalse(identity.configuration.contains(identity.serverSecret.base64EncodedString()))
        let key = try XCTUnwrap(lines.first { $0.hasPrefix("PrivateKey = ") })
        let bytes = try XCTUnwrap(Data(base64Encoded: String(key.dropFirst("PrivateKey = ".count))))
        let client = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes)
        XCTAssertTrue(client.publicKey.rawRepresentation == identity.clientPublicKey)
        let server = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: identity.serverSecret)
        XCTAssertTrue(lines.contains("PublicKey = " + server.publicKey.rawRepresentation.base64EncodedString()))
    }
}
