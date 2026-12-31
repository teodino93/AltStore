//
//  WireGuardProfile.swift
//  AltStore
//

import CryptoKit
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers

/// The two halves of the local tunnel belong to this installation.
struct WireGuardIdentity
{
    private typealias PrivateKey = Curve25519.KeyAgreement.PrivateKey
    private let server: PrivateKey
    private let client: PrivateKey

    init()
    {
        server = PrivateKey()
        client = PrivateKey()
    }

    init(data: Data) throws
    {
        guard data.count == 64 else { throw CryptoKitError.incorrectKeySize }
        server = try PrivateKey(rawRepresentation: data.prefix(32))
        client = try PrivateKey(rawRepresentation: data.suffix(32))
    }

    var data: Data { server.rawRepresentation + client.rawRepresentation }
    var serverSecret: Data { server.rawRepresentation }
    var clientPublicKey: Data { client.publicKey.rawRepresentation }

    var configuration: String {
        """
        [Interface]
        PrivateKey = \(client.rawRepresentation.base64EncodedString())
        Address = 10.7.0.10/32

        [Peer]
        PublicKey = \(server.publicKey.rawRepresentation.base64EncodedString())
        AllowedIPs = 10.7.0.1/32
        Endpoint = 127.0.0.1:51820
        PersistentKeepalive = 25

        """
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "AltStore") + ".LocalTunnel",
            kSecAttrAccount as String: "WireGuard-v1",
            kSecAttrSynchronizable as String: false
        ]
    }

    static func load() throws -> Self?
    {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw CocoaError(.fileReadNoPermission) }
        return try Self(data: bytes)
    }

    static func forExport() throws -> Self
    {
        if let existing = try load() { return existing }
        let identity = Self()
        var item = query
        item[kSecValueData as String] = identity.data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem, let existing = try load() { return existing }
        guard status == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
        return identity
    }

    static func clear() throws
    {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CocoaError(.fileWriteNoPermission) }
    }
}

private struct WireGuardDocument: FileDocument
{
    static let type = UTType(filenameExtension: "conf", conformingTo: .plainText) ?? .plainText
    static var readableContentTypes: [UTType] { [type] }
    private let contents: Data

    init(identity: WireGuardIdentity)
    {
        contents = Data(identity.configuration.utf8)
    }

    init(configuration: ReadConfiguration) throws
    {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper
    {
        FileWrapper(regularFileWithContents: contents)
    }
}

struct WireGuardProfileButton: View
{
    @State private var document: WireGuardDocument?
    @State private var exporting = false
    @State private var failed = false

    var body: some View {
        SwiftUI.Button("Export WireGuard Profile…") {
            do
            {
                document = WireGuardDocument(identity: try WireGuardIdentity.forExport())
                exporting = true
            }
            catch { failed = true }
        }
        .fileExporter(isPresented: $exporting, document: document, contentTypes: [WireGuardDocument.type], defaultFilename: "AltStore.conf") { result in
            document = nil
            if case .failure = result { failed = true }
        } onCancellation: {
            document = nil
        }
        .alert("Couldn’t export profile", isPresented: $failed) {
            SwiftUI.Button("OK", role: .cancel) { }
        } message: {
            Text("Unlock your iPhone and save the profile in On My iPhone.")
        }
    }
}
