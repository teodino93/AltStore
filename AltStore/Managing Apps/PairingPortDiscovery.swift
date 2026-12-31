//
//  PairingPortDiscovery.swift
//  AltStore
//

import Foundation
import dnssd

/// Ask only the local mDNS responder. Other phones and Watches on the LAN must never
/// supply a port for the iPhone's own pairing service.
@MainActor
final class PairingPortDiscovery
{
    private var references: [DNSServiceRef] = []
    private var ports: [UInt16] = []
    private static let local = UInt32(kDNSServiceInterfaceIndexLocalOnly)
    private static var recentPort: UInt16?

    static func reachablePort(probe: (UInt16) async -> Bool) async -> UInt16?
    {
        let cached = recentPort
        if let cached, await probe(cached) { return cached }
        guard !Task.isCancelled else { return nil }

        let services = await PairingPortDiscovery().discover()
        for port in candidates(advertised: services, excluding: cached)
        {
            guard !Task.isCancelled else { return nil }
            if await probe(port)
            {
                recentPort = port
                return port
            }
        }
        if recentPort == cached { recentPort = nil }
        return nil
    }

    nonisolated static func candidates(advertised: [UInt16], excluding attempted: UInt16?) -> [UInt16]
    {
        var seen = Set<UInt16>()
        return (advertised + [49152]).filter { $0 != 0 && $0 != attempted && seen.insert($0).inserted }
    }

    private func discover() async -> [UInt16]
    {
        // The callbacks and teardown run on the same queue. Keep self alive until all
        // outstanding resolves are cancelled, including when the caller cancels its task.
        defer {
            for reference in references { DNSServiceRefDeallocate(reference) }
            references.removeAll()
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        var browse: DNSServiceRef?
        let status = DNSServiceBrowse(&browse, 0, Self.local, "_remotepairing._tcp", "local.", {
            _, flags, _, error, name, type, domain, context in
            guard error == 0, flags & UInt32(kDNSServiceFlagsAdd) != 0,
                  let name, let type, let domain, let context else { return }
            let lookup = Unmanaged<PairingPortDiscovery>.fromOpaque(context).takeUnretainedValue()
            lookup.resolve(name: name, type: type, domain: domain)
        }, context)
        guard status == 0, let browse, schedule(browse) else { return [] }

        for _ in 0..<12
        {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return [] }
            if !ports.isEmpty { break }
        }
        return ports
    }

    private func resolve(name: UnsafePointer<CChar>, type: UnsafePointer<CChar>, domain: UnsafePointer<CChar>)
    {
        var resolve: DNSServiceRef?
        let status = DNSServiceResolve(&resolve, 0, Self.local, name, type, domain, {
            _, _, _, error, _, _, port, _, _, context in
            guard error == 0, let context, port != 0 else { return }
            let lookup = Unmanaged<PairingPortDiscovery>.fromOpaque(context).takeUnretainedValue()
            lookup.ports.append(UInt16(bigEndian: port))
        }, Unmanaged.passUnretained(self).toOpaque())
        if status == 0, let resolve { _ = schedule(resolve) }
    }

    private func schedule(_ reference: DNSServiceRef) -> Bool
    {
        guard DNSServiceSetDispatchQueue(reference, .main) == 0 else {
            DNSServiceRefDeallocate(reference)
            return false
        }
        references.append(reference)
        return true
    }
}
