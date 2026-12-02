# ZK Clock iOS roadmap and verification matrix

Updated: 2026-12-02. Worktree branch: `feature/zkclock-ios-native`. Latest verified source commit: `2de6f1b93c8fc7329e652ab4348b9311306c4d7c`.

## Protected source baselines

| Baseline | Ref | Commit | Meaning / preservation |
|---|---|---|---|
| Golden Version | `GOLDEN-BASELINE-01` (annotated tag object `1e14a87cb9a5e75e14c418bab3cbbb253be0ac1c`) | `088fc516a08177d4d7cabeee8f6335184d70c7e8` | Stable M5 clock baseline. Tag and commit remain unchanged. |
| Current tagged release | `zkclock-v1.0.5-auth-fixed` | `4940e391958d7d13b873272af88d10e1d067925a` | SDK authentication fix. |
| Latest attendance archive implementation | `feature/missing-punch-review` | `42cd97c26835f8dc1947e8dec4cd61494f52ea3d` | Latest branch tip; SQLite archive and v0.3 employee views originate at `7e20d2304508ae7bcfd9156424a6f3af624bdc4f`. |
| New iOS feature branch base | `feature/zkclock-ios-native` | `42cd97c26835f8dc1947e8dec4cd61494f52ea3d` before iOS commits | Based on latest archive branch to preserve the complete latest implementation. |
| `main` at inspection | `origin/main` | `102e9ae4f9d60f468959b11cb56e4cc3e4c4eaa8` | Not modified or merged. |

Remote branches and tags were fetched before work. Branch tips at inspection:

| Ref | Tip |
|---|---|
| `design/clock-safety-v1` | `6b5a81503d318d0d648e93b26138b65aae160068` |
| `feature/m1-read-only` | `e4d9137eb81afd8ce57f82ab9096b2b5526001fa` |
| `feature/m2-mobile-preview` | `dd14a022c05f885a50f7d2ceafb00e3a2508783b` |
| `feature/m3-network-presets` | `883058de3766dc22c03ae79e3910a77f27c7ed35` |
| `feature/m4-boot-ui-presets` | `d7ae6ae883c7d727014d53c9534f2bef9e994204` |
| `feature/m5-home-rtc` | `1e0252c81967ef975f896a8a88124e68aaafacec` |
| `feature/m6-display-qr` | `cf46a34ec088212891aeeb8cae22c265dfa536b2` |
| `feature/m7-web-navigation-display-sleep` | `f782c24611e7a2d246dd6c48f97184e5c8bf9575` |
| `feature/m8-fast-home-local-edit` | `54cf66b5a27608b58339e1d872039ff64a3eb67d` |
| `feature/m9-https-persistent-session` | `30b8ee0ccf3ced2367f1f3e687cfed480ee00747` |
| `feature/m13-battery-status` | `bade0b9d7311a4c6b35c6dc611f9c6e6da7e3d47` |
| `feature/mac-live-control` | `4d77994f8e71be2cebea03ff1e63bd7b998eeb7d` |
| `feature/zkclock-dual-wifi-read-display` | `088fc516a08177d4d7cabeee8f6335184d70c7e8` |
| `feature/missing-punch-review` | `42cd97c26835f8dc1947e8dec4cd61494f52ea3d` |
| `release/v1.0.0-rc1` | `f90d7cb94f37db634313850467013689c2888e6d` |
| `release/v1.0.0-full-control` | `b59f6f8248933e62ca58b26622cc42807d56dda6` |
| `release/v1.0.1-one-tap` | `ca28ce145160ca2caab318aaab4dbe519dba305a` |
| `release/v1.0.2-setup-ux` | `9d56314006bcafab7e11d5f613081672afd2df6b` |
| `release/v1.0.3-battery-status` | `862211cd9172c3acfa69db9e5312267088b579d4` |
| `release/v1.0.4-sunday-2026-11-01` | `de9a7595417e0c2355b4d7b51a11f13318a70249` |
| `release/zkclock-v1.0.5` | `4940e391958d7d13b873272af88d10e1d067925a` |

## Compatibility matrix

| Existing component | Existing behavior / reference | iOS compatibility decision | Verification / state |
|---|---|---|---|
| Golden M5 firmware and web routes | M5StickC Plus firmware in `src/main.cpp`; SETUP/CONNECT, HTTPS/session, battery, RTC, shortcuts and clock routes | iOS app is isolated under `ios/`; no firmware files, endpoints, config, or release refs changed | Source base is descendant of Golden; legacy JS, C++, Python and all four firmware compile targets pass |
| ZKTeco wire protocol | C++ reference `include/zk_wire.h`, golden fixtures in `tests/zk_wire_host.cpp` and `tests/zk_write_host.cpp` | Swift port of TCP framing, command 1000/201/202, local wall-time encoding, optional SDK auth | Swift golden-frame and calendar tests pass; simulator-backed NWConnection test passes |
| Existing Python communication | `pyzk==0.9`; TCP port 4370; communication key 0 observed; fresh connections needed to verify clock writes | Direct iPhone TCP via Apple Network framework; no M5/Mac required in normal path | Synthetic TCP only; lab device route and physical write remain PENDING |
| Golden and release branches | Golden tag plus release refs v1.0.0 through v1.0.5 | Kept in fetched history, no edits or merges to release/main | Git refs inspected; feature branch based on latest archive branch, draft PR targets that branch |
| Existing saved M5 clock shortcuts | Python `tools/clock_presets.py`; M5 authenticated APIs and browser shortcuts | Native SwiftUI shortcuts stay local, editable, reorderable and persistent; validation matches the Golden 12-item, 32-character and 2000–2099 bounds. Forward/backward shifts are an explicitly confirmed iOS maintenance extension | Synthetic validation and clock transport tests; M5 import/interchange PENDING |
| Local profiles and M5 addressing | M5 reports its live station IP and advertises `zkclock.local` via Bonjour in CONNECT mode; prior address is not a static assignment | Optional M5 hostname and secondary Wi-Fi metadata stay separate from the terminal. Historical IP is never used for routing. The helper seeds an ignored local JSON profile; M5 account is stored separately in Keychain. Read-only HTTPS uses the firmware's canonical origin and default iOS TLS validation | Synthetic login/read/error fixtures cover the existing API contract. Live M5 certificate trust and credentials are pending; no firmware changes |
| Apple Shortcuts | iOS App Intents execute in the mode declared by each intent; `OpenURLIntent` is for universal links | Read intent performs a single read-only clock read and returns the value. Prepare intent only requests foreground UI and routes through the app's fresh pre-read, Face ID/passcode, confirmation, and verified-write path; intent code contains no set-clock command | Simulator build/UI tests pending in this batch; Shortcuts app invocation and Local Network prompt on physical iPhone remain pending |
| Native app identity | Existing bundle ID `com.aliadil.zkclock`; display name `ZK Clock` | 1024×1024 default and dark navy/cyan variants plus grayscale tinted variant in `Assets.xcassets`; current bundle ID retained | Xcode asset catalog compiled successfully with UI tests; physical home-screen visual confirmation remains pending |
| Attendance archive | `tools/zkclock_manager.py`, reports, CSV import, review dashboard and pyzk `get_attendance` / buffered `read_with_buffer` | Native import validates SQLite integrity/schema and opens sources read-only; local copy is protected, idempotent and duplicate-safe. Native sync reads `CMD_GET_FREE_SIZES`, buffered `CMD_ATTLOG_RRQ`, decodes 8/16/40-byte log records, skips employee/template downloads and never issues attendance write/clear commands. Directory, daily/month views, review-only missing-event labels, separate admin notes, and authenticated AES-GCM backup/restore are implemented | Synthetic TCP buffer/read fixture, event decode, import de-duplication, archive views and encrypted backup tests pass. Dedicated terminal compatibility and production-sized review remain PENDING |
| Production data and secrets | Repository excludes local DB/credentials; archive keys are read-only source identities | No employee payloads used in fixtures; comm key saved in iOS Keychain; no local database bundled | Only synthetic test inputs; generated local TLS test key/cert remain ignored |
| Existing tests | C++ host protocol, Python gateway/archive, M3–M13 and release suites | New Swift Package tests under `ios/Tests`; GitHub Actions workflow in `.github/workflows/ios.yml` | 9 Swift tests; 60 Python, JS, C++ and firmware build checks pass; hosted CI run pending |

## Apple platform findings and architecture

- The repository's demonstrated terminal route is **TCP/4370** via pyzk. The M5's matching TCP protocol is in `include/zk_wire.h`; it provides golden read/set fixtures and the 31-day-month clock encoding. Swift duplicates only the small clock-control subset.
- Apple Network Framework `NWConnection` supports direct TCP. iOS Local Network privacy applies to outgoing TCP connections to LAN addresses; `NSLocalNetworkUsageDescription` is in the app target. Device discovery is intentionally omitted: operators save an IP/host, so Bonjour, broadcast and multicast entitlements are unnecessary.
- Network Framework connections are attempt-driven. The app reports a timeout/connection error and does not scan or connect automatically on launch.
- iOS does not give an app unrestricted Wi-Fi switching or a general current-SSID API. `NEHotspotConfigurationManager` prompts and can configure/join a supplied SSID; it cannot invisibly choose any network. The app stores a Wi-Fi name as a user reminder and currently relies on Settings for network changes.
- Communication keys use iOS Keychain (`WhenUnlockedThisDeviceOnly`); device and shortcut metadata are stored locally. A clock write requires iPhone owner authentication (Face ID, Touch ID or passcode), followed by explicit confirmation and two fresh-connection verification reads.
- A previous app version was signed, installed, and launched on the paired iPhone after its developer profile was trusted on-device. In this batch, an actual device rebuild found one Apple Development identity but `xcodebuild` reported no Xcode account for its Team and no matching provisioning profile for the existing bundle ID. No new device install was attempted after that failure. The phone remains connected; Local Network permission and all terminal reads/writes remain PENDING.
- In-app shortcuts are locally persisted and always pass through owner authorization, a fresh-clock preflight and explicit confirmation. Apple Shortcuts automation remains deferred because system automation must not bypass that review.
- Optional M5 access is a separate read-only transport adapter. Firmware source requires the canonical `https://zkclock.local` login Origin, issues a `__Host-zkclock` session cookie, and exposes `/api/m9/read`; mutation routes require CSRF. The native client only reads, uses normal iOS TLS validation without bypass, and stores M5 credentials in `WhenUnlockedThisDeviceOnly` Keychain entries. Its host must be `zkclock.local`; historical DHCP IP is not used. Live access still needs a certificate trusted by iOS and working M5 credentials. Direct TCP remains normal; Firmware was not modified.
- iOS cannot silently join saved Wi-Fi networks or read their passwords. This batch stores primary/secondary network names as reminders only; no Wi-Fi passwords are stored. A future explicit `NEHotspotConfiguration` flow still requires the network password and iOS confirmation.
- Apple Shortcuts now exposes a read-only device-clock intent and a prepare-sync intent. The sync intent stores a one-shot local request and asks the SwiftUI app to read the device and show its existing confirmation; no intent sends a clock write. The physical Shortcuts handoff still needs an iPhone invocation test.

## Roadmap

| Stage | Work | Status |
|---|---|---|
| A. Native clock core | SwiftUI shell; ZK clock codec; TCP diagnostics, read, phone sync/manual/forward/backward actions; fresh reconnect verification; local audit; profiles, Keychain, editable shortcuts; Arabic/English and appearance | Implemented. Write remains gated by fresh read, owner authentication, explicit confirmation and two verification reads. Direct lab verification pending. |
| B. Clock assurance | Simulator UI test; connection timeout/error behavior; Keychain review; macOS CI; validate iPhone local-network prompt, signing and lab-device protocol; verify forward/backward maintenance on approved laboratory terminal only | Synthetic protocol, TCP and RTL/light/dark UI tests pass. Device build, install, and Local Network prompt are being rechecked in this batch; lab-device clock actions remain pending. |
| C. Archive foundation | Import existing SQLite archive read-only with schema/version checks; add protected native SQLite store, duplicate-safe import and backup/restore | Implemented: schema/integrity checks, read-only import, protected local SQLite store, duplicate-safe merging, passphrase-encrypted export and merge-based restore. Production archive validation remains pending. |
| D. Archive views | Employee directory, daily/monthly reporting, missing-punch review, offline mode, separate annotations, Face ID gate | Implemented using synthetic archive fixtures. Direct read-only terminal attendance sync and persistent ID-only employees are implemented; missing-event days remain review signals and annotations stay separate. Dedicated lab protocol validation and report review on production-sized data pending. |
| E. Compatibility and release | M5 profile/API interoperability, language/accessibility UI review, full inherited test suite, signed private iPhone installation and release notes | App icon variants, private local profile bootstrap, profile metadata, install helper, guarded App Intents, and read-only M5 HTTPS adapter added. Synthetic API tests pass. Physical refresh awaits Xcode account/profile repair; live M5 read awaits trusted certificate and credentials. |

## Current verification

| Check | Result |
|---|---|
| `swift test --package-path ios` | PASS — 18 tests including M5 authenticated read fixtures, canonical-host guard, terminal-offline result, TLS rejection, local profile decoding, and legacy-profile compatibility |
| Xcode iOS Simulator build and UI test | PASS — app launch/settings/profile/archive import/encrypted backup controls, M5 settings, Arabic RTL dark/light UI, and local profile seed/relaunch persistence. 3 UI tests, 0 failures. |
| Generic iOS device build with signing disabled | PASS — arm64 device-target app compiles; artifact is unsigned and cannot be installed. |
| `python3.12 -m unittest discover -s tests -v` | PASS — 60 inherited tests; `.secrets` fixture certificate generated locally and ignored |
| Existing JS and C++ host protocol tests | PASS |
| Existing missing-punch and native archive offline suites | PASS — synthetic inputs only |
| Existing M5 compile matrix | PASS — four PlatformIO environments built in a disposable source archive; no device flashed |
| Simulator Arabic/RTL and dark/light visual review | PASS — Arabic RTL verified in UI automation and dark/light screenshots; both appearances inspected |
| Physical iPhone signing, install, and launch | Previous app version remains installed and had launched. After the owner selected a Team locally in Xcode, a signed build still returned `No Account for Team` and no matching development profile. Latest source compiles for generic arm64 iOS device with signing disabled. `devicectl` confirms iPhone 13 Pro Max is connected and unlocked. Signed install, Local Network prompt, M5 HTTPS trust/read, and Shortcuts invocation remain PENDING. Manual requirement: sign in or re-authenticate the same Apple ID under Xcode > Settings > Accounts and verify its Personal Team is available; no subscription purchase or account switch is needed. Team selection stays local and is excluded from Git. |
| Native icon variants | Added 1024px default, dark navy/cyan, and grayscale tinted asset catalog images. Asset catalog built successfully in Xcode; visual confirmation on the physical Home Screen is pending until signing is restored. |
| Local install helper and private profile | `ios/scripts/install-on-iphone.sh` discovers the Apple Development identity at runtime; local profile is `ios/LocalProfile.json` and Git-ignored. Helper passes local profile to a Debug launch, then app persists it in UserDefaults and Keychain. Script syntax/profile checks pass; physical install is pending Xcode account/profile repair. |
| Secondary Wi-Fi / M5 metadata | Added separate optional fields; previous M5 IP is historical only. M5 login credentials use Keychain; no Wi-Fi switching or Firmware changes. |
| Apple Shortcuts intent behavior | Read intent is read-only; prepare intent has no write call and routes through app authorization and confirmation. Physical Siri/Shortcuts invocation pending because the current build cannot be signed with the Xcode account state. |
| Local Network permission behavior on iPhone | PENDING — usage description is in the built Info.plist; no terminal address is configured yet to trigger a real LAN request |
| Direct read against lab terminal | PENDING — waiting for the approved lab terminal IP/hostname; no write has been attempted |
| Forward/backward clock write on lab terminal | PENDING — requires explicit maintenance test setup and independent read verification |
| Native archive import, employee/month reports, separate annotations, Face ID access and encrypted backup/restore | PASS — synthetic fixture; no employee data |
| Synthetic live read-only attendance transport, decode, and repeated import | PASS — no employee names or attendance write/clear commands used |
| Direct live read-only device attendance sync and production-sized archive review | PENDING |
| GitHub Actions and draft PR | Commit `5693a2d15a619d340c05725f12b07ca1a4008696`: iOS push and PR workflows passed, including protocol fixtures and iOS Simulator UI tests; the M5 static workflow passed. Commit `9c1a9a0` initially exposed a `Form` scroll assertion on iPhone 17; the test was corrected to scroll to the final restore control and is green locally and in both workflows. Commit `9605735c`'s push was cancelled before test steps while its PR iOS/M5 checks passed. PR #17 remains OPEN and Draft. |

The host provides Python 3.15, where one inherited `strptime("...T24:00:00")` test differs from CI. The identical full suite passes on the installed Python 3.12 runtime. This is recorded to make the environment distinction auditable.
