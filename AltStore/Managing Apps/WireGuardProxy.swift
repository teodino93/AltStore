//
//  WireGuardProxy.swift
//  AltStore
//
//  Local tunnel lifecycle adapted from GambleGuy's AltStore-Watch-WireGuard.
//

import Foundation
import IDevice

actor WireGuardProxy
{
    static let shared = WireGuardProxy()
    private var startedAt: ContinuousClock.Instant?

    enum State
    {
        case inactive, running, unavailable
    }

    /// The profile's interface and the device connection are checked separately.
    static func hasInterface() -> Bool
    {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return false }
        defer { freeifaddrs(first) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor
        {
            let item = current.pointee
            cursor = item.ifa_next
            guard item.ifa_flags & UInt32(IFF_UP) != 0,
                  let name = item.ifa_name, String(cString: name).hasPrefix("utun"),
                  let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET)
            else { continue }

            let matches = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr == inet_addr("10.7.0.10")
            }
            if matches { return true }
        }
        return false
    }

    func prepare(recovering: Bool = false) -> State
    {
        guard Self.hasInterface() else {
            stop()
            return .inactive
        }

        guard let identity = try? WireGuardIdentity.load() else { return .unavailable }
        if recovering, let startedAt, startedAt.duration(to: .now) > .seconds(20)
        {
            stop()
        }

        let started = identity.serverSecret.withUnsafeBytes { key in
            identity.clientPublicKey.withUnsafeBytes { peer in
                alt_wireguard_start(key.bindMemory(to: UInt8.self).baseAddress,
                                    peer.bindMemory(to: UInt8.self).baseAddress, UInt32(key.count))
            }
        }
        guard started else { return .unavailable }
        if startedAt == nil { startedAt = .now }
        return .running
    }

    func stop()
    {
        if startedAt != nil { alt_wireguard_stop() }
        startedAt = nil
    }

    func reset() throws
    {
        stop()
        try WireGuardIdentity.clear()
    }
}
