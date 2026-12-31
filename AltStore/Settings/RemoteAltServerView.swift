//
//  RemoteAltServerView.swift
//  AltStore
//
//  Created by Caroline Moore on 5/26/26.
//  Copyright © 2026 Riley Testut. All rights reserved.
//

import SwiftUI

import AltStoreCore

struct RemoteAltServerView: View
{
    @State
    private var availableServers: [AnisetteServer]? = UserDefaults.shared.anisetteServers
    
    @State
    private var isLoading = true
    
    @State
    private var preferredURL: URL? = UserDefaults.shared.preferredAnisetteServerURL
    
    @State
    private var customURLText: String = ""
    
    @State
    private var isShowingError = false
    
    @State
    private var errorMessage = ""
    
    @State
    private var isConnected = false

    @State
    private var isShowingClearConfirmation = false
    
    @Environment(\.dismiss)
    private var dismiss

    private var localizedTitle: String { String(localized: "Remote AltServer") }

    var body: some View {
        List {
            Section {
                LabeledContent("Status") {
                    HStack {
                        Text(isConnected ? "Connected" : "Not Connected")
                        Image(systemName: "circle.fill")
                            .font(.caption)
                            .foregroundStyle(isConnected ? Color.green : Color.red)
                            .accessibilityHidden(true)
                    }
                }
            } footer: {
                Text(isConnected ? "The remote AltServer is ready to sideload apps." : "Turn on Wi-Fi and connect with WireGuard or LocalDevVPN.")
            }
            .listSectionSpacing(10) // Visually differentiates sections of different types.
            
            Section {
                WireGuardProfileButton()
                Link("Get WireGuard", destination: URL(string: "https://apps.apple.com/app/id1441195209")!)
            } header: {
                Text("Local VPN")
            } footer: {
                Text("Save the private profile on this iPhone. Import it in WireGuard, turn on AltStore and delete the exported file. If you already use LocalDevVPN, you can keep using it.")
            }

            if let availableServers
            {
                Section("Popular") {
                    ForEach(availableServers) { server in
                        SwiftUI.Button {
                            Task { await selectServer(url: server.url) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(server.name)
                                    
                                    Text(server.url.host ?? "")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if server.url == preferredURL
                                {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(.rect) // Expand tap target to the full row.
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            else if isLoading
            {
                Section("Popular") {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
            }

            Section("Custom") {
                HStack {
                    TextField("https://", text: $customURLText)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit {
                            Task { await submitCustom() }
                        }

                    if isCustomSelected
                    {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                    }
                }
            }
            
            Section {
                SwiftUI.Button(role: .destructive) {
                    isShowingClearConfirmation = true
                } label: {
                    Text("Reset Remote AltServer")
                        .frame(maxWidth: .infinity)
                }
                .confirmationDialog("Are you sure you want to reset Remote AltServer?", isPresented: $isShowingClearConfirmation, titleVisibility: .visible) {
                    SwiftUI.Button("Reset", role: .destructive) {
                        Task { await clearRemoteAltServer() }
                    }
                } message: {
                    Text("This removes the local WireGuard keys. Delete the old AltStore tunnel in WireGuard before importing a new profile.")
                }
            }
        }
        .navigationTitle(localizedTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadServers() }
        .refreshable { await loadServers() }
        .task { await monitorConnection() }
        .alert("Remote AltServer", isPresented: $isShowingError) {
            SwiftUI.Button("OK", role: .cancel) { }
        } message: { Text(errorMessage) }
    }

    private var isCustomSelected: Bool
    {
        guard let preferredURL, let availableServers else { return false }
        return !availableServers.contains { $0.url == preferredURL }
    }
}

private extension RemoteAltServerView
{
    func loadServers() async
    {
        isLoading = true
        defer { isLoading = false }

        do
        {
            availableServers = try await AnisetteServerManager.shared.fetchServers()
        }
        catch
        {
            // Keep showing cached servers (if any).
            Logger.sideload.error("Failed to load anisette servers: \(error.localizedDescription, privacy: .public)")
        }

        // If preferred URL isn't in the list, it's the user's custom server.
        if let preferredURL, availableServers?.contains(where: { $0.url == preferredURL }) != true
        {
            customURLText = preferredURL.absoluteString.replacingOccurrences(of: "\(preferredURL.scheme ?? "")://", with: "") // Remove scheme for display
        }
    }

    // Pings the server, then makes it the preferred server. Leaves selection unchanged if it's unreachable.
    func selectServer(url: URL) async
    {
        guard url != preferredURL else { return }

        do
        {
            try await AnisetteServerManager.shared.validate(url)
        }
        catch
        {
            errorMessage = error.localizedDescription
            isShowingError = true
            return
        }
        
        // Reset cached ADI.pb so we re-generate it upon next connection to server.
        Keychain.shared.anisetteADIPB = nil
        Keychain.shared.anisetteIdentityKey = nil
        Keychain.shared.anisetteProvisioningClientInfo = nil
        
        UserDefaults.shared.preferredAnisetteServerURL = url
        preferredURL = url

        // Clear the custom field when selecting a known server.
        if availableServers?.contains(where: { $0.url == url }) == true
        {
            customURLText = ""
        }
    }

    func submitCustom() async
    {
        var input = customURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        
        if !input.hasPrefix("http://") && !input.hasPrefix("https://")
        {
            input = "https://\(input)"
        }
        
        guard let url = URL(string: input) else
        {
            errorMessage = String(localized: "The provided URL is invalid.")
            isShowingError = true
            return
        }

        await selectServer(url: url)
    }
    
    func monitorConnection() async
    {
        while true
        {
            isConnected = await OnDeviceClient.isReachable()
            
            do
            {
                try await Task.sleep(for: .seconds(2)) // Often enough to feel live without spamming the check.
            }
            catch
            {
                break // View disappeared, so we can stop monitoring.
            }
        }
    }
    
    func clearRemoteAltServer() async
    {
        do { try await WireGuardProxy.shared.reset() }
        catch
        {
            errorMessage = String(localized: "Couldn’t remove the local WireGuard keys. Unlock your iPhone and try again.")
            isShowingError = true
            return
        }
        UserDefaults.shared.prefersRemoteAltServer = false
        Keychain.shared.devicePairingFile = nil
        AppManager.shared.deleteEmbeddedPairingFile()
        
        UserDefaults.shared.preferredAnisetteServerURL = nil
        Keychain.shared.anisetteADIPB = nil
        Keychain.shared.anisetteIdentityKey = nil
        Keychain.shared.anisetteProvisioningClientInfo = nil
        
        dismiss() // Return to Settings
    }
}

extension RemoteAltServerView
{
    static func makeViewController() -> UIHostingController<some View>
    {
        let view = RemoteAltServerView()

        let hostingController = UIHostingController(rootView: view)
        hostingController.navigationItem.largeTitleDisplayMode = .never
        hostingController.navigationItem.title = view.localizedTitle
        return hostingController
    }
}

#Preview {
    NavigationStack {
        RemoteAltServerView()
    }
}
