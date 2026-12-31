# Apple Watch companion signing (Classic)

Classic prepares embedded Apple Watch companions as part of the iPhone IPA. It discovers modern `Watch/*.app` bundles, older Watch apps containing `PlugIns/*.appex`, and first-generation WatchKit apps inside an iPhone extension. Each executable app/extension receives its own App ID, provisioning profile and entitlements. These additional bundles count toward the account's App ID quota; they are not added to the iPhone extension slot count.

All bundle identifiers derive from the actual resigned iPhone identifier, including a previously installed identifier or a randomized identifier. The complete original-to-resigned mapping updates `CFBundleIdentifier`, `WKCompanionAppBundleIdentifier` and legacy `NSExtension.NSExtensionAttributes.WKAppBundleIdentifier` references. For example, `com.calebmech.Race` becoming `com.calebmech.Race.Z9NVYMZ644` also changes its Watch companion's reference to that exact identifier.

AltSign embeds a matching profile in every nested app/extension. Its ldid dependency signs nested Watch executables before sealing their parents. Source permission verification and added-permission review include Watch entitlements and privacy usage descriptions. Ordinary iPhone apps and immediate extensions keep their existing handling.

## Provisioning requirements and limitations

Apple's [iOS App Development profile type covers iOS and watchOS](https://developer.apple.com/help/account/provisioning-profiles/create-a-development-provisioning-profile). A valid companion profile may list `iOS` in its `Platform` array without a literal `watchOS` entry. Profiles from another family, such as tvOS, are rejected for Watch executables.

**Mac installation.** AltServer requests a watchOS profile for the companion. Register the Watch with Xcode or the developer portal on the same team first. The resulting signed iPhone app goes through the normal install path. iOS controls delivery to the paired Watch. A successful phone install does not verify the Watch install. See Apple's [registered-device distribution guidance](https://developer.apple.com/documentation/xcode/distributing-your-app-to-registered-devices).

**Remote AltServer.** With Remote AltServer enabled, sign-in tries to register a single paired Watch through a local WireGuard or LocalDevVPN tunnel. After phone installation the client can also transfer modern `Watch/*.app` bundles through the paired iPhone. Unlock the Watch and confirm any trust prompt. The pairing record is stored in this device's Keychain. No Watch or multiple paired Watches skips automatic selection. Transfer failures are nonfatal and logged separately.

**Certificate safety.** If the Mac cannot reuse an existing signing identity, it may ask to revoke a certificate. Cancel to protect existing Xcode installations. On iPhone, skipping certificate import can also trigger a revocation. Check free app slots and App IDs before trying this on a device you rely on.

As with ordinary AltStore signing, required capabilities are read from the input executable's code-signature entitlements. An unsigned build has no such entitlements; an external `.entitlements` file or source permission declaration does not add them to its executable. Prepare the input IPA with its intended code-signature entitlements before sideloading.

HealthKit is requested through the existing modern capability API. Watch capability entitlements must be authorized by the returned profile; missing authorization produces an error instead of silently stripping a requested capability. Capability availability depends on Apple's account and platform policies. This does not bypass personal-team restrictions or implement approval for managed capabilities. Other existing unsupported capabilities remain unsupported.

Standalone Watch-only app installation is outside this change.

## Local WireGuard setup

1. Install this fork's iPhone IPA using AltServer on a Mac. Hold Option and choose **Sideload .ipa…**. The regular **Install AltStore…** action downloads the stock client. Check the certificate and slot warnings above first.
2. Open **Settings → Set up Remote AltServer…** in AltStore and finish any pairing prompts. Choose **Export WireGuard Profile…** and save the private file in **On My iPhone**. For an existing setup, use the Server settings.
3. Import the file into [WireGuard](https://apps.apple.com/app/id1441195209), delete the exported copy, and enable the AltStore tunnel. Return to AltStore and check that it connects. LocalDevVPN remains an alternative. Use one tunnel at a time.
4. Enable **Prefer Remote AltServer** and **Background Refresh**. With the Mac offline and the Watch unlocked, manually refresh a test app and verify both devices. Check background refresh separately. The iOS scheduler controls when AltStore can run. If AltStore itself expires, a Mac may be needed again.

The profile uses fresh keys stored in this iPhone's Keychain. Exporting again reuses them. **Reset Remote AltServer** removes the keys and pairing information. Delete the old profile in WireGuard and import a new one after resetting. Do not share the configuration file.

Only `10.7.0.1/32` is routed to a local listener on `127.0.0.1:51820`. AltStore starts it when the profile is active and checks the actual device connection. It looks up the iPhone’s own pairing service using local-only Bonjour, retries discovery if a previously working port stops responding, and falls back to 49152 if necessary. It uses the same port for the connection test, installation and Watch transfer. Remote signing still requires Wi-Fi, access to Apple services and an Anisette server. The tunnel does not change provisioning limits or enroll existing Xcode apps.

The local adapter builds on [GambleGuy's WireGuard integration](https://github.com/GambleGuy/AltStore-Watch-WireGuard/commit/d853801f26cb1adf4b2d5d875746d9a9b5d77e20) and [Jackson Coxson's em_proxy](https://github.com/jkcoxson/em_proxy/tree/f7104143278a907305103de848dadbb4189fa7ea) using [BoringTun](https://github.com/cloudflare/boringtun).

## Refresh

An app with embedded Watch content uses the full resign-and-reinstall path on refresh, even with the same signing certificate. Installing profiles on the iPhone alone cannot establish that the Watch's embedded profiles have refreshed. The installed app's expiration date also reflects an earlier-expiring Watch profile. Actual transfer, installation, refresh, launch and HealthKit authorization on a paired Watch still require hardware validation.

## Build on Apple Silicon

This branch integrates [calebmech's Classic changes](https://github.com/altstoreio/AltStore/pull/1859), [AltSign #64](https://github.com/rileytestut/AltSign/pull/64), [ldid #7](https://github.com/rileytestut/ldid/pull/7) and [GambleGuy's Watch support](https://github.com/GambleGuy/AltStore-Watch-WireGuard/tree/a6bbeff094410a76420eccf960c5a042e4513b44/docs/watch-and-wireguard). The transfer code is derived from [Fairway](https://github.com/9andmoai/Fairway).

Use Xcode, Python 3, OpenSSL 3 and stable Rust with Cargo. Prepare dependencies **before** opening the workspace. The script applies the patches to disposable copies under `build/WatchSupport`, repacks the existing arm64 libcurl objects and builds IDevice for arm64 Macs and physical iPhones. It leaves the original submodules unchanged. If a pinned revision or patch changes, move the indicated generated source directory aside before preparing again.

```sh
git submodule update --init --recursive
rustup target add aarch64-apple-ios
python3 WatchSupport/prepare.py
```

For unsigned builds with Xcode 27, use the following overrides for the legacy deployment targets in the checked-in projects.

```sh
xcodebuild -workspace AltStore.xcworkspace -scheme AltServer -configuration Release -destination 'platform=macOS,arch=arm64' ARCHS=arm64 MACOSX_DEPLOYMENT_TARGET=26.0 CODE_SIGNING_ALLOWED=NO build
xcodebuild -workspace AltStore.xcworkspace -scheme AltStore -configuration Debug -destination 'generic/platform=iOS' ARCHS=arm64 IPHONEOS_DEPLOYMENT_TARGET=17.4 CODE_SIGNING_ALLOWED=NO build
```

## Regression validation

```sh
python3 build/WatchSupport/AltSign/Tests/run-watch-signing-tests.py
(cd build/WatchSupport/idevice && cargo test --locked -p idevice-ffi --lib -- wireguard watch_install)
```

The Rust tests exercise a loopback round trip, worker restart, routing restrictions and Watch transfer responses. The Swift tests in `WireGuardProfileTests` check key persistence across serialization and the exported local route.

The signing suite compiles the production AltSign/ldid signing code without GrandSlam authentication dependencies. It creates disposable native executables, a local test certificate and synthetic CMS provisioning profiles. It checks the exact team-suffixed mismatch, randomized identifiers, modern/legacy layouts, capability rejection, per-bundle profile/entitlement assignment, plain iPhone apps, extensions, and `codesign --verify --deep --strict` resource/signature integrity.

For a physical-device build already on disk:

```sh
python3 build/WatchSupport/AltSign/Tests/run-watch-signing-tests.py --app /path/to/Example.app
```

This operates on a temporary copy. It adds synthetic HealthKit entitlements to the copy, remaps and signs it with test assets, and checks its nested signatures. It never installs anything and does not establish Apple trust or real-device provisioning validity.

`AltTests.testWatchOnlyPermissionsAndRefresh` covers Watch-only HealthKit/privacy discovery and the full-refresh decision, alongside an ordinary iPhone extension regression. Run it with the existing `AltTests` Xcode scheme when the full app's dependencies and test environment are available.
