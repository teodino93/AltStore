//
//  WireGuardProfileTests.swift
//  AltTests
//

import CryptoKit
import XCTest
@testable import AltStore
import AltStoreCore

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

    func testPairingUsesLocalAdvertisementsBeforeTheLegacyPort()
    {
        XCTAssertEqual(PairingPortDiscovery.candidates(advertised: [0, 62000, 62000, 61999], excluding: nil),
                       [62000, 61999, 49152])
        XCTAssertEqual(PairingPortDiscovery.candidates(advertised: [], excluding: nil), [49152])
    }

    func testPairingSkipsAStalePortOnRediscovery()
    {
        XCTAssertEqual(PairingPortDiscovery.candidates(advertised: [62000, 62001], excluding: 62000),
                       [62001, 49152])
        XCTAssertEqual(PairingPortDiscovery.candidates(advertised: [49152, 62002], excluding: 49152), [62002])
    }

    func testRefreshingAltStoreRestoresOriginalTaskIDsBeforeSigningAgain()
    {
        let original = "com.rileytestut.AltStore"
        let signed = "com.TEAM." + original
        var info: [String: Any] = [
            "CFBundleIdentifier": signed,
            Bundle.Info.backgroundTaskIDs: [signed + ".Refresh", signed + ".*", signed + "Extra.Task", "unrelated"]
        ]
        for _ in 1...2
        {
            Bundle.Info.restoreBundleIdentifier(original, in: &info)
            XCTAssertEqual(info["CFBundleIdentifier"] as? String, original)
            XCTAssertEqual(info[Bundle.Info.backgroundTaskIDs] as? [String],
                           [original + ".Refresh", original + ".*", signed + "Extra.Task", "unrelated"])
        }
    }
}
