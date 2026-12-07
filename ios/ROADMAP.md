# ZK Clock iOS roadmap and verification matrix

Updated: 2026-12-03. Worktree branch: `feature/zkclock-ios-native`. Software Qualification source commit: `86f9300ea0cdeaa382068fb9c07bd21ddd4ea5b6`.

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
| Apple Shortcuts | iOS App Intents execute in the mode declared by each intent; `OpenURLIntent` is for universal links | Read intent performs a single read-only clock read and returns the value. Prepare intent only requests foreground UI and routes through the app's fresh pre-read, Face ID/passcode, confirmation, and verified-write path; intent code contains no set-clock command. Handoff is persisted and consumed once | Core/UI build and tests pass; Shortcuts app invocation and Local Network prompt on physical iPhone remain pending |
| Native app identity | Existing bundle ID `com.aliadil.zkclock`; display name `ZK Clock` | 1024×1024 default and dark navy/cyan variants plus grayscale tinted variant in `Assets.xcassets`; current bundle ID retained | Xcode asset catalog compiled successfully with UI tests; physical home-screen visual confirmation remains pending |
| Attendance archive | `tools/zkclock_manager.py`, reports, CSV import, review dashboard and pyzk `get_attendance` / buffered `read_with_buffer` | Native import validates SQLite integrity/schema and opens sources read-only; local copy is protected, idempotent and duplicate-safe. Native sync reads `CMD_GET_FREE_SIZES`, buffered `CMD_ATTLOG_RRQ`, decodes 8/16/40-byte log records, skips employee/template downloads and never issues attendance write/clear commands. Directory, daily/month views, review-only missing-event labels, separate admin notes, and authenticated AES-GCM backup/restore are implemented | Synthetic TCP buffer/read fixture, event decode, import de-duplication, archive views and encrypted backup tests pass. Dedicated terminal compatibility and production-sized review remain PENDING |
| Production data and secrets | Repository excludes local DB/credentials; archive keys are read-only source identities | No employee payloads used in fixtures; comm key saved in iOS Keychain; no local database bundled | Only synthetic test inputs; generated local TLS test key/cert remain ignored |
| Existing tests | C++ host protocol, Python gateway/archive, M3–M13 and release suites | New Swift Package tests under `ios/Tests`; GitHub Actions workflow in `.github/workflows/ios.yml` | 24 Swift tests; 60 Python tests, JS UI checks and C++ host protocol/write fixtures pass. |

## Apple platform findings and architecture

- The repository's demonstrated terminal route is **TCP/4370** via pyzk. The M5's matching TCP protocol is in `include/zk_wire.h`; it provides golden read/set fixtures and the 31-day-month clock encoding. Swift duplicates only the small clock-control subset.
- Apple Network Framework `NWConnection` supports direct TCP. iOS Local Network privacy applies to outgoing TCP connections to LAN addresses; `NSLocalNetworkUsageDescription` is in the app target. Device discovery is intentionally omitted: operators save an IP/host, so Bonjour, broadcast and multicast entitlements are unnecessary.
- Network Framework connections are attempt-driven. The app reports a timeout/connection error and does not scan or connect automatically on launch.
- iOS does not give an app unrestricted Wi-Fi switching or a general current-SSID API. `NEHotspotConfigurationManager` prompts and can configure/join a supplied SSID; it cannot invisibly choose any network. The app stores a Wi-Fi name as a user reminder and currently relies on Settings for network changes.
- Communication keys use iOS Keychain (`WhenUnlockedThisDeviceOnly`); device and shortcut metadata are stored locally. A clock write requires iPhone owner authentication (Face ID, Touch ID or passcode), followed by explicit confirmation and two fresh-connection verification reads.
- The owner confirmed Apple trust and a prior app update on the paired iPhone. This batch's first helper attempt exposed a mismatch: it overrode the Team selected in the local Xcode project with a different Team parsed from a local signing identity. The helper now honors the project Team first. A fresh automatic-signing build, install, and launch then succeeded on the connected iPhone 13 Pro Max; the existing app was detected and no bootstrap profile was injected, preserving its UserDefaults and Keychain. Local Network permission, Apple Shortcuts invocation, and all terminal reads/writes remain PENDING.
- In-app shortcuts are locally persisted and always pass through owner authorization, a fresh-clock preflight and explicit confirmation. Apple Shortcuts automation remains deferred because system automation must not bypass that review.
- Optional M5 access is a separate read-only transport adapter. Firmware source requires the canonical `https://zkclock.local` login Origin, issues a `__Host-zkclock` session cookie, and exposes `/api/m9/read`; mutation routes require CSRF. The native client only reads, uses normal iOS TLS validation without bypass, and stores M5 credentials in `WhenUnlockedThisDeviceOnly` Keychain entries. Its host must be `zkclock.local`; historical DHCP IP is not used. Live access still needs a certificate trusted by iOS and working M5 credentials. Direct TCP remains normal; Firmware was not modified.
- iOS cannot silently join saved Wi-Fi networks or read their passwords. This batch stores primary/secondary network names as reminders only; no Wi-Fi passwords are stored. A future explicit `NEHotspotConfiguration` flow still requires the network password and iOS confirmation.
- Apple Shortcuts now exposes a read-only device-clock intent and a prepare-sync intent. The sync intent stores a one-shot local request and asks the SwiftUI app to read the device and show its existing confirmation; no intent sends a clock write. The physical Shortcuts handoff still needs an iPhone invocation test.

## تفصيل تأهيل التوافق مع Golden Version

| وظيفة Golden | مقابلها في iOS | الفرق المقصود / الدليل | الحالة |
|---|---|---|---|
| اتصال ZKTeco عبر TCP وبروتوكول pyzk وقراءة الساعة بالأمر 201 | `NWConnection` مباشر على TCP، `CMD_CONNECT` 1000 ثم `CMD_GET_TIME` 201 | إطار القراءة وكتابة الوقت يطابقان Fixtures مع pyzk/C++; لا UDP ولا اعتماد إلزامي على M5 | مطابق في الاختبارات الاصطناعية؛ العتاد PENDING |
| Communication Key ومصادقة SDK | التحقق الاختياري بـ`CMD_AUTH`، والمفتاح محفوظ في Keychain | الملف الشخصي والاختصارات لا تحفظ أسرار الشبكة؛ Keychain محلي للجهاز | مراجعة ثابتة وإطارات ناجحة؛ Keychain على iPhone PENDING |
| كتابة الوقت للأمام أو الخلف مع السماح بالتعديل المشروع | Phone Sync ووقت ثابت وإزاحة أمامية/خلفية ضمن 24 ساعة | يطلب iOS مصادقة المالك وتأكيداً صريحاً، ويقرأ الساعة من جديد قبل `CMD_SET_TIME` 202. بعد الكتابة قراءتا تحقق مستقلتان؛ لا retry آلي عند غموض النتيجة | Fixture يثبت إطار كتابة واحداً؛ اختبار المختبر PENDING |
| اختصارات Golden: وقت محفوظ أو مزامنة الهاتف/RTC؛ 12 اختصاراً واسم 32 حرفاً وسنة 2000–2099 | اختصارات محلية قابلة للإضافة والتعديل والحذف والترتيب والحفظ | الأنواع الثابتة ومزامنة الهاتف متوافقة؛ إزاحات الأمام/الخلف امتداد صيانة iOS مصرح. التطبيق لا يستورد/يكتب قائمة Presets الخاصة بـM5 | حدود الاختصار ضمن الاختبارات؛ Shortcuts الفعلية PENDING |
| عمليات M5 المحلية: شاشة وأزرار فعلية وRTC وWi-Fi setup والبطارية وPresets | لا يحاكي iOS الأزرار أو يدير Firmware؛ مسار M5 في التطبيق اختياري للقراءة فقط عبر HTTPS | الاتصال المباشر هو المسار الأساسي. لا تعديل لإعدادات M5 ولا استدعاء mutation routes؛ Wi-Fi يبدّل يدوياً من iOS Settings | عقود ثابتة وCompile Matrix سابقة ناجحة؛ قراءة M5 الحية PENDING |
| جلسة M5 عبر `https://zkclock.local` و`/auth/login` و`/api/m9/read` | تسجيل دخول بجلسة `__Host-zkclock` وOrigin قانوني وTLS النظام | يرفض IP التاريخي كمضيف للمصادقة، ولا يتجاوز TLS أو يستدعي `/api/m9/save`, `/rtc` أو `/run` | Fixtures تغطي الدخول/القراءة/TLS/offline؛ الاتصال الحي PENDING |
| واجهة Golden العربية ووقت بغداد والفرق | SwiftUI عربي/English، RTL، منطقة زمنية للملف الشخصي، ومظهر فاتح/داكن | واجهة وإدارة الشبكة أصليتان لـiOS ولا تغيّران Firmware | اختبار Simulator للـRTL والمظهرين ناجح؛ الهاتف غير متاح في هذه الجولة |
| حضور وأرشيف محلي | SQLite محلي وقراءة attendance فقط | لا أوامر إضافة/حذف/تعديل حضور؛ المصدر Read-only والتعليقات الإدارية منفصلة | 50 ألف سجل اصطناعي ومنع التكرار والنسخ/الاستعادة اجتازت؛ لا بيانات إنتاج |

**الخلاصة:** التطبيق يغطي وظائف الساعة المصرح بها على iOS. إدارة Wi-Fi/RTC/الشاشة/البطارية أو تعديل Presets في M5 من التطبيق خارج النطاق عمداً؛ مسار M5 في iOS للقراءة فقط، وFirmware Golden لم يُمس.

## Roadmap

| Stage | Work | Status |
|---|---|---|
| A. Native clock core | SwiftUI shell; ZK clock codec; TCP diagnostics, read, phone sync/manual/forward/backward actions; fresh reconnect verification; local audit; profiles, Keychain, editable shortcuts; Arabic/English and appearance | Implemented. Write remains gated by fresh read, owner authentication, explicit confirmation and two verification reads. Direct lab verification pending. |
| B. Clock assurance | Simulator UI test; connection timeout/error behavior; Keychain review; macOS CI; validate iPhone local-network prompt, signing and lab-device protocol; verify forward/backward maintenance on approved laboratory terminal only | إصلاح مرجع وقت المعاينة بعد TCP round trip، وإضافة محاكاة timeout/disconnect/reconnect وإلغاء Task. اختبارات iPhone وZKTeco الميدانية موثقة في `HARDWARE_TEST_PLAN.md` وحالتها PENDING. |
| C. Archive foundation | Import existing SQLite archive read-only with schema/version checks; add protected native SQLite store, duplicate-safe import and backup/restore | Implemented: schema/integrity checks, read-only import, protected local SQLite store, duplicate-safe merging, passphrase-encrypted export and merge-based restore. Production archive validation remains pending. |
| D. Archive views | Employee directory, daily/monthly reporting, missing-punch review, offline mode, separate annotations, Face ID gate | Implemented using synthetic archive fixtures. Direct read-only terminal attendance sync and persistent ID-only employees are implemented; missing-event days remain review signals and annotations stay separate. Dedicated lab protocol validation and report review on production-sized data pending. |
| E. Compatibility and release | M5 profile/API interoperability, language/accessibility UI review, full inherited test suite, signed private iPhone installation and release notes | App icon variants, private local profile bootstrap, profile metadata, safe update helper, guarded App Intents, and read-only M5 HTTPS adapter added. Synthetic API tests pass. A signed update has been installed and launched on the iPhone; live M5 read awaits trusted certificate and credentials. |

## Current verification

| Check | Result |
|---|---|
| `swift test --package-path ios` | PASS — 24 اختباراً؛ تشمل إطارات Golden وقراءة/كتابة TCP اصطناعية وtimeout وإعادة اتصال ومنفذاً مغلقاً وإلغاء سريعاً، Fixtures مصادقة/TLS لـM5، handoff اختصار one-shot، واستيراد 50,000 سجل مع duplicate وتقارير وbackup/restore. زمن استيراد fixture 0.20 ثانية. |
| Xcode iOS Simulator build and UI test | PASS — 3 UI tests, 0 failures; تشغيل التطبيق والإعدادات والأرشيف، RTL عربي، مظهر داكن وفاتح، وحفظ الملف الشخصي بعد إعادة التشغيل. لا يغني عن اختبار iPhone. |
| Generic iOS device build with signing disabled | PASS — `generic/platform=iOS` arm64 app builds. Artifact is unsigned and cannot be installed; no device was contacted. Built `Info.plist` has the existing Bundle ID, `ZK Clock`, Local Network and Face ID descriptions. |
| `python3.12 -m unittest discover -s tests -v` | PASS — 60 اختباراً موروثاً؛ شهادة fixture محلية داخل `.secrets` وموضوعة في ignore |
| Existing JS and C++ host protocol tests | PASS |
| Existing missing-punch and native archive offline suites | PASS — synthetic inputs only |
| Inherited archive/report CLI suite | PASS — seven offline tests: missing-punch review/notes/workflow, ATT_LOG dry run, manager v1/v2/v3. No terminal or production database access. |
| Localization key audit | PASS — all 63 `localized(...)` message keys are present in both English and Arabic `.strings` tables. |
| Existing M5 compile matrix | PASS — four PlatformIO environments built in a disposable source archive; no device flashed |
| Simulator Arabic/RTL and dark/light visual review | PASS — Arabic RTL verified in UI automation and dark/light screenshots; both appearances inspected |
| Physical iPhone signing, install, and launch | PASS — `ios/scripts/install-on-iphone.sh` used the locally selected project Team, built with Automatic Signing, updated and launched the installed app on the connected iPhone 13 Pro Max. The update path skipped local profile injection so UserDefaults and Keychain were retained. The earlier signing failure came from helper precedence and is fixed. Actual device UI/Local Network permission and ZKTeco/M5 connections remain PENDING. Team selection stays local and is excluded from Git. |
| Native icon variants | 1024px default, dark navy/cyan, and grayscale tinted asset catalog images; catalog builds successfully. Physical Home Screen visual confirmation remains PENDING because the iPhone is disconnected in this qualification round. |
| Local install helper and private profile | `ios/scripts/install-on-iphone.sh` prioritizes the locally selected project Team and uses an identity only as fallback; local profile is `ios/LocalProfile.json` and Git-ignored. On first install only, helper may bootstrap the local profile. On updates, it never injects bootstrap data; successful device update and launch verified. |
| Secondary Wi-Fi / M5 metadata | Added separate optional fields; previous M5 IP is historical only. M5 login credentials use Keychain; no Wi-Fi switching or Firmware changes. |
| Apple Shortcuts intent behavior | Read intent is read-only; prepare intent has no write call and hands off a persistent one-shot request to app authorization and confirmation. Physical Siri/Shortcuts invocation remains pending because it requires operating the installed Shortcuts app on-device. |
| Local Network permission behavior on iPhone | PENDING — usage description is in Info.plist; the device LAN permission has not been exercised during this offline qualification round |
| Direct read against lab terminal | PENDING — the lab terminal is unavailable; no connection or write attempt was made in this round |
| Forward/backward clock write on lab terminal | PENDING — requires explicit maintenance test setup and independent read verification |
| Native archive import, employee/month reports, separate annotations, Face ID access and encrypted backup/restore | PASS — synthetic fixture; no employee data |
| Synthetic live read-only attendance transport, decode, and repeated import | PASS — no employee names or attendance write/clear commands used |
| Direct live read-only device attendance sync and production-sized archive review | PENDING |
| تحليل الذاكرة والأداء | حد إطار attendance buffered هو 64 MiB وحد السجلات 2,000,000؛ التخزين والتقارير والنسخ تعمل على SQLite. اختبار 50 ألف سجل اجتاز على المضيف، لكنه لا يقيس peak RAM على iPhone؛ القياس على الجهاز PENDING. |
| GitHub Actions and draft PR | PASS على `86f9300ea0cdeaa382068fb9c07bd21ddd4ea5b6`: iOS PR run `46978137868`, M5 PR workflow `46978137960`، ومحاولة push المعادة `46978120388` كلها نجحت. محاولة push الأولى أُلغيت قبل أي خطوة ثم أُعيد تشغيلها ونجحت؛ لا إخفاق اختبار. PR #17 يبقى OPEN وDraft، base `feature/missing-punch-review`; لا تغيير على `main` أو Golden أو Firmware. |

## نتائج Software Qualification الحالية

- تم العثور على فرق غير مقصود في حساب معاينة الساعة: التطبيق كان يحسب الانجراف منذ بداية TCP round trip، وقد يرفض ساعة سليمة على شبكة بطيئة. صار المرجع وقت وصول رد الجهاز، وكذلك بعد القراءة الجديدة.
- `NWConnection` قد يرجع خطأ إلغاء عند انتهاء المهلة. صار مسار المهلة يصنف الانقطاع بوضوح، وإلغاء Swift Task يوقف الاتصال مباشرة. اختبارات المحاكاة تؤكد timeout ثم اتصالاً جديداً ناجحاً، وكذلك خطأ/مهلة المنفذ المغلق.
- بوابات `86f9300` مكتملة: 24 Swift tests، و3 UI tests، و60 Python tests، وسبعة اختبارات archive/report موروثة، وJS/C++ fixtures، وiOS PR/push workflows وM5 workflow. بناء `generic/platform=iOS` نجح بلا توقيع.
- سيتم إنشاء `ios-lab-ready-v1` بعد نجاح CI على Commit التوثيق النهائي.
- سكربت التثبيت يتطلب iPhone متصلاً؛ لم يُشغّل في هذه الجولة كما طلب المالك.
- `ios/HARDWARE_TEST_PLAN.md` يسرد 19 اختباراً ميدانياً؛ كلها PENDING لعدم توفر الهاتف/جهاز البصمة في هذه الجولة.

The host provides Python 3.15, where one inherited `strptime("...T24:00:00")` test differs from CI. The identical full suite passes on the installed Python 3.12 runtime. This is recorded to make the environment distinction auditable.
