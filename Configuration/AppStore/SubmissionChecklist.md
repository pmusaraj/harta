# Harta App Store Submission Checklist

Prepared from the codebase, `Info.plist`, `Harta.entitlements`, `PrivacyInfo.xcprivacy`, and Build `0.1.0 (10)`.

---

## 1. Build Status & Version Decision

- **Current uploaded TestFlight build:** `0.1.0 (10)` (CarPlay Navigation + CarPlay Dashboard verified).
- **Important privacy manifest update added locally:** `Harta/Resources/PrivacyInfo.xcprivacy` now declares `NSPrivacyAccessedAPICategoryDiskSpace` (`E174.1`) in addition to `NSPrivacyAccessedAPICategoryUserDefaults` (`CA92.1`). Inspection of Build 10 showed statically linked `FluidAudio` referencing `_NSURLVolumeAvailableCapacityKey` (`LFM3AudioConfig.swift`) without its own privacy manifest; declaring `DiskSpace` prevents `ITMS-91053` rejections.
- **Before submitting to App Review:** Upload a fresh build (`0.1.0 (11)` or bump `MARKETING_VERSION` to `1.0` and upload build `1`) so the submitted binary includes the updated `PrivacyInfo.xcprivacy`.

---

## 2. Listing Metadata (`Configuration/AppStore/en-US.md` / `en-US.json`)

| Field | Limit | Current Length | Value Summary |
| --- | --- | --- | --- |
| Name | 30 | 5 | `Harta` |
| Subtitle | 30 | 22 | `Your places. Your way.` |
| Promotional Text | 170 | 141 | `Maps, saved places, and turn-by-turn directions for iPhone, iPad, and CarPlay—with voice search, nearby EV chargers, and shared iCloud lists.` |
| Keywords | 100 | 96 | `maps,navigation,directions,carplay,ev chargers,saved places,voice search,walking,cycling,driving` |
| Primary Category | — | — | `Navigation` |
| Description | 4000 | 1010 | See `Configuration/AppStore/en-US.md` |
| What's New | 4000 | 162 | Initial release summary |

---

## 3. Portal Fields You Must Supply in App Store Connect

Do not invent placeholders—enter your real values directly in App Store Connect:

1. **Support URL** (required)
2. **Privacy Policy URL** (required — must cover location, search queries, EV lookups, optional iCloud sharing, and on-device voice search)
3. **Copyright** (required — e.g. `© 2026 Penar Musaraj`)
4. **App Review Contact Info** (first name, last name, phone number, email address; no demo login needed — note this in `Configuration/AppStore/ReviewNotes.txt`)
5. **Screenshots:** Upload fresh PNGs from `output/app-store/screenshots/`:
   - `iphone-medium/` (1206 × 2622) or `iphone-large/` (1320 × 2868)
   - `ipad-13-inch/` (2064 × 2752, required because `UIDeviceFamily` includes iPad)
   - *(Note: App Store Connect has no separate CarPlay screenshot slot; CarPlay review details are covered in `ReviewNotes.txt`.)*

---

## 4. App Privacy (Nutrition Label) Questionnaire

Harta has **no analytics SDKs, no ad SDKs, and no third-party tracking** (`NSPrivacyTracking = false`). Declare data collection based on what leaves the device to operate third-party map/search/routing/EV services:

- **Tracking:** **No** — Harta does not track users across apps or websites and does not use IDFA.
- **Data Linked to You:** **None** (if treating iCloud CloudKit private/shared data as Apple-hosted personal iCloud storage outside developer collection, verify Apple's current CloudKit guidance in the portal). Saved places, recent searches, and preferences live locally on device and optionally in the user's private/shared iCloud container (`iCloud.com.musaraj.harta`); Harta has no developer backend or user accounts.
- **Data Used for App Functionality (Not Linked to You):**
  - **Location → Precise Location:** Used for App Functionality (map centering, route origin/rerouting via Stadia Maps Valhalla, search location bias to Stadia Maps unless searching a named locality, and nearby/selected EV charger availability via TomTom). Not linked to user identity; not used for tracking.
  - **Search History:** Used for App Functionality (search text, autocomplete prefixes, and selected place IDs sent to Stadia Maps geocoding API; recent searches are stored locally on device only). Not linked to user identity; not used for tracking.
- **Audio / Speech:** Voice audio and transcripts stay on device (`SpeechAnalyzer` / `DictationTranscriber`, or optional user-downloaded Parakeet / Cohere Transcribe 2 Nano models from Hugging Face). Audio and transcripts are never uploaded or saved. Only extracted unmatched destination queries are sent as text to Stadia Maps search.
- **Diagnostic / Crash / Analytics:** None collected by Harta.

---

## 5. Export Compliance, Age Rating, and Content Rights

- **Export Compliance:** `ITSAppUsesNonExemptEncryption = false` is set in `Info.plist`. App uses standard HTTPS/OS networking and iCloud only, with no custom or proprietary cryptography. Answer **No** to custom/non-exempt encryption questions in App Store Connect (confirm no change in dependencies).
- **Age Rating:** **4+** (no objectionable content, no unfiltered web browser, no gambling, no user-generated public feeds).
- **Content Rights & Attributions:** Confirm third-party content rights are properly attributed inside **Settings → Map credits** and bundled license files:
  - OpenStreetMap contributors (ODbL), OpenMapTiles, OpenFreeMap, Positron / Dark Matter styles (CC BY 4.0)
  - MapLibre Native (BSD 2-Clause), Ferrostar (BSD 3-Clause)
  - Stadia Maps (search & Valhalla routing), TomTom (live EV charger availability)
  - FluidAudio (Apache 2.0), Parakeet Redux (FluidInference / NVIDIA), Cohere Transcribe 2.0 Nano (Apache 2.0)

---

## 6. Entitlements & Capabilities Check

Verified in Build `0.1.0 (10)` archive:
- `com.apple.developer.carplay-maps = true` (sole CarPlay entitlement — required by Apple App Review)
- `UIApplicationSceneManifest` declares both `CPTemplateApplicationSceneSessionRoleApplication` and `CPTemplateApplicationDashboardSceneSessionRoleApplication`, with `CPSupportsDashboardNavigationScene = true` inside `UIApplicationSceneManifest`.
- `com.apple.developer.icloud-container-identifiers = ["iCloud.com.musaraj.harta"]`, `com.apple.developer.icloud-services = ["CloudKit"]`, exported with `iCloudContainerEnvironment = Production`.
- **CloudKit reminder:** Ensure the Production schema for `iCloud.com.musaraj.harta` (`FamilyMap` record type with `places` Asset field in `FamilyMap` zone) is deployed in CloudKit Console before App Review tests shared-map invitations.
