# ScaleVision – IoT Smart Energy Monitoring and Forecasting System

**ScaleVision** is a Flutter mobile application for an IoT-based smart energy monitoring and forecasting system designed to help households monitor electricity consumption, manage smart switches and monitoring sockets, understand energy usage and estimated costs, control switch lights using voice commands, and view consumption forecasts and alerts.

> **Development Note:** ScaleVision is currently under active development. When Firebase is not configured in a build, the application automatically falls back to an offline **Demo Mode** with simulated local data.

---

## Table of Contents

- [Project Overview](#project-overview)
- [Current Development Progress](#current-development-progress)
  - [A. Flutter Mobile Application](#a-flutter-mobile-application)
  - [B. Device Provisioning and QR Code Registration](#b-device-provisioning-and-qr-code-registration)
- [Voice Command Feature – Smart Switch Control](#voice-command-feature--smart-switch-control)
  - [Current Implementation Status](#current-implementation-status)
  - [Example Voice Commands](#example-voice-commands)
  - [Voice Command Workflow](#voice-command-workflow)
  - [Voice Command Limitations](#voice-command-limitations)
- [Voice Command Usage Guide](#voice-command-usage-guide)
- [System Architecture](#system-architecture)
- [Technology Stack](#technology-stack)
- [Features](#features)
- [Installation and Setup](#installation-and-setup)
- [Screenshots](#screenshots)
- [Project Structure](#project-structure)
- [Development Status](#development-status)

---

## Project Overview

- **Project Name:** ScaleVision
- **Project Title:** IoT Smart Energy Monitoring and Forecasting System
- **Application:** Flutter Mobile Application (Material 3)
- **Project Goal:** Support household electricity monitoring, smart switch light control, appliance/socket monitoring, and data-driven consumption forecasting in an offline-capable mobile client backed by Firebase Realtime Database and local SQLite persistence.

---

## Current Development Progress

### A. Flutter Mobile Application

The following modules and capabilities are implemented in the current codebase:

- **Application Shell & Navigation (`lib/screens/main_nav_screen.dart`):**
  - Five-tab `NavigationBar` layout: **Home** (`DashboardScreen`), **Forecast** (`ForecastScreen`), **Devices** (`DevicesScreen` with a contextual **Add Device** QR scanner button), **Alerts** (`AlertsScreen`), and **Profile** (`ProfileScreen`).
  - Persistent `SyncStatusBanner` across tabs displaying online/offline state, pending sync count, syncing progress, sync errors with retry, or demo mode status.
- **Authentication (`lib/services/auth_service.dart`, `lib/screens/login_screen.dart`):**
  - Firebase Authentication using Email and Password (login, registration with nickname and password confirmation, automatic session restore).
  - Automatic household profile initialization under `/households/{uid}` in Firebase Realtime Database on registration.
  - Automatic fallback to offline **Demo Mode** when Firebase options are unconfigured or contain placeholder values.
- **Energy Monitoring Dashboard (`lib/screens/tabs/dashboard_screen.dart`):**
  - Displays daily energy consumption (`kWh`) and estimated PHP cost using the reference tariff (`12.24 PHP/kWh` in `lib/constants/billing.dart`).
  - Renders a 7-day mini bar chart (`fl_chart`), live supply voltage, and per-slot readings from `households/{uid}/sensor_data` as well as legacy `nodes/` entries when present.
  - Note: A standalone dark-themed `DashboardScreen` prototype (`lib/screens/dashboard_screen.dart`) and `NodeDetailScreen` (`lib/screens/node_detail_screen.dart`) also exist in the repository alongside the primary tabbed UI.
- **Consumption Forecasting (`lib/screens/tabs/forecast_screen.dart`, `lib/services/arima_service.dart`):**
  - Implements an on-device 7-day ARIMA-style time-series forecast (`ArimaService`: 1st-order differencing, Yule-Walker AR(2) coefficient fitting, and a simple MA(1) error term) computed from up to 30 days of `daily_totals` in Firebase RTDB (or demo series offline).
  - Automatically triggers at most once per calendar day per household (tracked via `SharedPreferences`) and supports manual refresh from the Forecast tab.
  - Displays externally generated 30-day forecast totals and descriptions from `households/{uid}/arima_forecast` when populated in RTDB.
- **Dynamic Multi-Gang Device Management (`lib/screens/tabs/devices_screen.dart`, `lib/widgets/device_card.dart`, `lib/widgets/gang_control_tile.dart`, `lib/widgets/edit_device_sheet.dart`):**
  - Organizes registered devices by household rooms with room filter chips (`All`, per-room chips, and `Unassigned`).
  - Renders 1–3 physical gangs dynamically from trusted registry metadata, enforcing hardware capabilities via `DeviceCapabilityResolver` (Smart Switches support relay control and electrical monitoring; Monitoring Sockets are strictly monitoring-only with relay controls disabled).
  - Supports editing device names, room assignments (including creating new rooms), per-gang labels, and the Switch voice command toggle via `EditDeviceSheet`.
  - Distinguishes requested relay state (`relayCmd`), hardware-mirrored confirmation (`relayState`), pending offline queue state, and errors.
  - Preserves backward compatibility for legacy ESP32 switch paths (`switches/switch_gang_1/relayCmd` and `switches/switch_gang_2/relayCmd`) via `LegacySwitchesCard` and `RelayRoutingAdapter`.
- **Offline-First Local Storage & Synchronization (`lib/data/local_database.dart`, `lib/data/local_device_dao.dart`, `lib/data/offline_device_repository.dart`, `lib/services/sync_manager.dart`):**
  - Local SQLite database (`scalevision_local.db`, schema version 5) with 9 tables: `devices`, `rooms`, `household_devices`, `gangs`, `telemetry_cache`, `sync_queue`, `pending_registrations`, `voice_command_logs`, and `control_logs`.
  - SQLite-first stream hydration paired with Firebase RTDB reconciliation that protects unsynchronized local edits from being overwritten.
  - Idempotent, coalescing FIFO `sync_queue` that queues offline room mutations, device/gang edits, and relay commands, then automatically replays them when `ConnectivityService` detects network recovery.
- **Alerts & Profile (`lib/screens/tabs/alerts_screen.dart`, `lib/screens/tabs/profile_screen.dart`):**
  - Real-time alerts stream (`households/{uid}/alerts`) sorted newest-first with severity indicators (`critical`, `warning`, `info`).
  - CSV export of legacy `nodes/` consumption data via `share_plus`.
  - Conditional **Device Provisioning (Admin)** menu entry for verified admin accounts.

### B. Device Provisioning and QR Code Registration

ScaleVision implements a two-stage provisioning and claiming workflow around pre-provisioned IoT hardware, backed by Firebase RTDB security rules (`database.rules.json`):

1. **Administrator Authentication (`lib/screens/admin/admin_login_screen.dart`, `lib/services/admin_auth_service.dart`):**
   - Authorized admins sign in with Firebase Auth and are verified against Firebase Auth custom claims (`admin == true`) or `/admins/{uid} == true` in Firebase RTDB.
   - A `kDebugMode`-only local debug admin mode exists strictly for offline development testing and is disabled in release builds.
2. **Hardware Provisioning (`lib/screens/admin/admin_create_device_screen.dart`, `lib/services/device_provisioning_service.dart`):**
   - Admin enters device title, device type (`Switch` or `Socket`), unique serial number/device UID (enforced unique via `/device_serials`), gang count (`1`–`3`), and unique per-gang PZEM-004T sensor UIDs.
   - The service generates a unique Device ID (`SV-SW{N}-...` or `SV-SKT{N}-...`), derives hardware capabilities (`DeviceCapabilityResolver`), generates a 256-bit random claim token, and stores only its SHA-256 hash (`ClaimTokenHasher`) under `/device_secrets/{deviceId}`.
3. **QR Label Generation & Export (`lib/services/qr_payload_builder.dart`, `lib/screens/admin/admin_qr_label_screen.dart`, `lib/services/qr_label_exporter.dart`):**
   - After verifying persistence in `/device_registry/{deviceId}`, the app builds a versioned claim URI: `scalevision://claim?v=1&id=<deviceId>&t=<claimToken>&hint=<switch|socket>`.
   - The admin can view and export a printable PNG QR label (`qr_flutter` + `share_plus`). Plaintext claim tokens are never stored in Firebase or SQLite, so the scannable QR image is available only during the provisioning session.
   - Admins can also inspect inventory, edit eligible metadata, disable/re-enable unclaimed devices, revoke credentials, or delete unclaimed devices (`AdminInventoryScreen`, `AdminDeviceDetailScreen`, `AdminEditDeviceScreen`).
4. **Household QR Scanning & Validation (`lib/screens/registration/qr_scan_screen.dart`, `lib/models/qr_payload_model.dart`):**
   - Household users tap **Add Device** to scan the device QR code via `mobile_scanner`.
   - `QrPayload.parse` validates the URI format (`scalevision://claim`), parameter allowlist, version, Device ID format, and claim token presence.
   - The app fetches authoritative physical metadata from `/device_registry/{deviceId}` (ignoring untrusted QR hints for capability enforcement) and validates claim eligibility (`unclaimed`, not `disabled` or `revoked`, and not owned by another household).
5. **Device Setup & Atomic Claim (`lib/screens/registration/device_setup_screen.dart`, `lib/screens/registration/registration_result_screen.dart`):**
   - Users review the verified hardware metadata and configure a custom device name, optional room assignment (with inline room creation), custom gang labels, and **Enable Voice Commands** (shown for Switch devices only).
   - Confirming executes an atomic multi-path RTDB update claiming `/device_registry/{deviceId}` (with server-side `claimProofHash` verification against `/device_secrets/{deviceId}/claimTokenHash`) and linking `/households/{uid}/devices/{deviceId}`.
6. **Offline QR Scan Handling:**
   - If scanned while offline, the app stores a non-authoritative `pending_registrations` entry (with hashed claim token only) in SQLite and displays a **Pending Verification** status. Ownership is never granted offline; users can tap **Verify** in `QrScanScreen` once internet connectivity returns.

#### Tracked Device Metadata (`PhysicalDevice` & `GangSpec`)

| Field | Description |
|---|---|
| Device ID | Collision-resistant identifier (e.g., `SV-SW3-...`, `SV-SKT2-...`) |
| Serial Number | Unique hardware serial / UID indexed in `/device_serials` |
| Device Type | `switch` (Smart Switch), `socket` (Monitoring Socket), or `hybrid` (model enum; admin provisioning supports `Switch` and `Socket`) |
| Hardware Model & Version | Resolved model name (e.g., `ScaleVision 3G Switch`) and hardware/firmware versions |
| Gang Count & Gang Specs | 1–3 gangs with per-gang `hasRelay`, `hasMonitoring`, sensor type (`pzem004t` / `ct_clamp`), channel, and sensor UID |
| Device Capabilities | `relayControl`, `electricityMonitoring`, `voltageMonitoring`, `currentMonitoring`, `activePowerMonitoring`, `energyMonitoring`, `powerFactorMonitoring`, `frequencyMonitoring` |
| Claim / Lifecycle Status | `unclaimed`, `claimed`, `disabled`, or `revoked` (plus `ownerHouseId` and timestamps) |

> **Current Provisioning Gaps:** Household device unregistration (`unregisterDevice` in `DeviceRegistryService`, `OfflineDeviceRepository`, and `DeviceProvider`) is implemented in the service/provider layer but is not yet exposed as an action in the household UI. Physical ESP32 firmware provisioning and hardware manufacturing integration are outside the scope of this Flutter repository.

---

## Voice Command Feature – Smart Switch Control

Voice commands in ScaleVision are designed specifically to control **the lights connected to a registered Smart Switch's relay-enabled gangs**—not to identify or directly control individual plugged-in appliances on monitoring sockets. Monitoring Sockets do not support relay control and are rejected at both the UI level and in `DeviceProvider.executeVoiceCommand`.

### Current Implementation Status

| Stage | Status | Details Verified in Code |
|---|---|---|
| **Switch & Gang Configuration** | Implemented | During QR setup (`DeviceSetupScreen`) or via **Edit Device** (`EditDeviceSheet`), Switch devices have an **Enable Voice Commands** toggle (defaulting to `true` for Switches). Users configure custom gang names (e.g., `Bedroom`, `Comfort Room`, `Kitchen`), which `VoiceCommandInterpreter` automatically uses as voice targets. There is no separate screen to program arbitrary custom ON/OFF phrases per gang. |
| **Speech Recognition** | Implemented (Push-to-Talk) | `VoiceCommandSheet` opens from the microphone button on any voice-enabled Smart Switch card and uses `VoiceSpeechService` (`speech_to_text`) with push-to-talk capture (8-second listen window, 2.5-second pause window, partial live transcription, stop/cancel/retry, and permission/unavailable/timeout error states). Always-listening wake-word capture is not implemented, and raw audio is never stored. |
| **Command Interpretation** | Implemented (Local Rule-Based) | `VoiceCommandInterpreter` parses transcripts locally without network calls: detects ON (`turn on`, `switch on`, `power on`, `on`, `open`) vs. OFF (`turn off`, `switch off`, `power off`, `shut off`, `off`, `close`) actions, strips filler words, and matches against each relay-enabled gang's custom label plus built-in English/Taglish room aliases (`bedroom`/`kwarto`/`kuwarto`, `bathroom`/`comfort room`/`cr`/`banyo`, `kitchen`/`kusina`, `living room`/`sala`/`lounge`, `outside`/`outdoor`/`outdoors`/`porch`/`labas`). |
| **Relay Control & Execution** | Implemented (RTDB + Offline Queue) | `DeviceProvider.executeVoiceCommand` re-validates household ownership, Switch type, and `voiceCommandsEnabled`, then dispatches commands via `sendGangRelayCommand` and `RelayRoutingAdapter` to Firebase RTDB (`device_runtime/{deviceId}/gangs/{gangId}/relayCmd` or allowlisted legacy paths), or queues them in SQLite `sync_queue` when offline. Partial failures on multi-gang commands are tracked and reported per gang. |
| **Execution & Audit Logging** | Backend Implemented (UI Viewer Pending) | Sanitized transcripts (with QR/token patterns redacted) and control results are stored locally in SQLite (`voice_command_logs` and `control_logs`) and mirrored to Firebase RTDB on a best-effort basis when online. An in-app UI screen to browse command/control logs has not yet been implemented. |

### Example Voice Commands

Assuming a 3-gang Smart Switch configured with Gang 1 = `Bedroom`, Gang 2 = `Comfort Room`, and Gang 3 = `Kitchen`:

| Voice Command | Intended Action | Verified Interpreter Behavior |
|---|---|---|
| `"Bedroom light on"` | Turn on Gang 1 | Matched to Gang 1 (`Bedroom`) -> `ON` |
| `"Bedroom light off"` | Turn off Gang 1 | Matched to Gang 1 (`Bedroom`) -> `OFF` |
| `"Comfort room light on"` | Turn on Gang 2 | Matched to Gang 2 (`Comfort Room`) -> `ON` |
| `"Comfort room light off"` | Turn off Gang 2 | Matched to Gang 2 (`Comfort Room`) -> `OFF` |
| `"Kitchen light on"` | Turn on Gang 3 | Matched to Gang 3 (`Kitchen`) -> `ON` |
| `"Kitchen light off"` | Turn off Gang 3 | Matched to Gang 3 (`Kitchen`) -> `OFF` |
| `"Turn on all lights"` / `"All lights on"` | Turn on all lights on the switch | `matchedAll` -> turns `ON` all relay-enabled gangs |
| `"Turn off all lights"` / `"All lights off"` | Turn off all lights on the switch | `matchedAll` -> turns `OFF` all relay-enabled gangs |

> **Important Note on `"Lights on"` / `"Lights off"`:** In the current `VoiceCommandInterpreter` (`lib/services/voice_command_interpreter.dart`), generic words such as `light`, `lights`, `lamp`, `lamps`, `bulb`, `turn`, `switch`, `on`, and `off` are stripped as filler words when extracting the target name. Saying `"All lights on"`, `"Turn on all lights"`, `"Everything on"`, or `"Lahat on"` matches all relay-enabled gangs on the selected switch, whereas bare `"Lights on"` or `"Lights off"` (without `all`, `everything`, `lahat`, or a gang name) is rejected with a prompt asking which switch gang to control.

### Voice Command Workflow

1. **QR Onboarding:** User scans a pre-provisioned Smart Switch QR code using `QrScanScreen`.
2. **Registry Validation:** Application fetches trusted metadata from `/device_registry/{deviceId}` and confirms the device is an eligible Switch (`ScaleDeviceType.switchDevice`).
3. **Gang Detection:** Application reads `gangCount` (1–3) and `gangSpecs` to determine which gangs support relay control.
4. **Gang Naming & Voice Activation:** On `DeviceSetupScreen` (or later in `EditDeviceSheet`), the user names each gang (e.g., `Bedroom`, `Comfort Room`, `Kitchen`) and keeps **Enable Voice Commands** toggled ON.
5. **Push-to-Talk Capture:** From the `Devices` tab, the user taps the microphone icon on the Smart Switch card to open `VoiceCommandSheet` and taps **Tap to Speak Command**.
6. **Speech Recognition:** `VoiceSpeechService` captures audio via `speech_to_text` (locale `en_US`) and streams partial/final recognized text.
7. **Local Interpretation:** `VoiceCommandInterpreter` normalizes the recognized text, identifies the ON/OFF action, and matches the target against the switch's relay-enabled gang names and built-in aliases.
8. **Target Resolution & Guardrails:** `DeviceProvider.executeVoiceCommand` verifies user authentication, device ownership, Switch capability, and voice-enabled status. Ambiguous, invalid-action, or unknown-target phrases are rejected before any relay write occurs.
9. **Relay Dispatch / Offline Queue:** Validated commands route through `RelayRoutingAdapter` and `RelayControlService` to Firebase RTDB (or enqueue in SQLite `sync_queue` if offline).
10. **Status Feedback & Logging:** `VoiceCommandSheet` displays the recognized phrase, interpreted action, and execution status (`accepted`, `queuedOffline`, `hardwareConfirmed`, or failure details), while `OfflineDeviceRepository` records entries in `voice_command_logs` and `control_logs`.

### Voice Command Limitations

- **No Custom Phrase Editor:** Users cannot define arbitrary custom trigger phrases per gang; commands match against each gang's custom label plus built-in English/Taglish room aliases.
- **No Bare `"Lights on"` / `"Lights off"` Support:** Multi-gang commands require an explicit all-target keyword (`all`, `everything`, or `lahat`), such as `"Turn on all lights"` or `"All lights off"`.
- **Device-Scoped Push-to-Talk:** Voice control is opened per individual Smart Switch card; there is no global cross-switch voice command bar or hands-free wake-word detection.
- **Speech-to-Text Connectivity Dependency:** While command parsing and relay queueing work offline, `VoiceSpeechService` uses the platform OS recognizer (`speech_to_text`) with `en_US` and does not force `onDevice: true`. Offline speech-to-text availability therefore depends on the device's OS and installed offline speech packs and has not been verified across devices.
- **Platform Permission Coverage:** Android microphone (`RECORD_AUDIO`) and `android.speech.RecognitionService` declarations are configured in `android/app/src/main/AndroidManifest.xml`, whereas iOS `NSMicrophoneUsageDescription` and `NSSpeechRecognitionUsageDescription` keys are not yet configured in `ios/Runner/Info.plist`.
- **Hardware Confirmation Dependency:** Execution status reaches `hardwareConfirmed` only when the ESP32 hardware reports `relayState` back to `/device_runtime/{deviceId}/gangs/{gangId}/relayState`; otherwise it stops at `accepted` (RTDB command write acknowledged).
- **No Log History Screen:** `voice_command_logs` and `control_logs` are persisted in SQLite and mirrored to RTDB, but there is currently no UI screen to view past voice or control logs.

---

## Voice Command Usage Guide

1. **Register a Smart Switch:** Tap **Add Device** in the **Devices** tab and scan your Smart Switch QR code.
2. **Label Your Switch Gangs:** On the **Device Setup** screen (or anytime later via the **Edit** icon on the switch card), name each gang according to the room or light it controls and verify **Enable Voice Commands** is turned **ON**.

#### Sample Three-Gang Configuration

| Gang | Configured Name | Example ON Command | Example OFF Command |
|---|---|---|---|
| Gang 1 | Bedroom | `"Bedroom light on"` / `"Turn on bedroom light"` | `"Bedroom light off"` / `"Turn off bedroom light"` |
| Gang 2 | Comfort Room | `"Comfort room light on"` / `"CR light on"` | `"Comfort room light off"` / `"Turn off banyo"` |
| Gang 3 | Kitchen | `"Kitchen light on"` / `"Turn on kusina"` | `"Kitchen light off"` / `"Turn off kitchen lights"` |
| All Gangs | All relay-enabled gangs | `"Turn on all lights"` / `"All lights on"` | `"Turn off all lights"` / `"Lahat off"` |

3. **Run a Voice Command:**
   - Open the **Devices** tab and tap the **microphone icon** on your Smart Switch card.
   - Tap **Tap to Speak Command** and speak clearly (for example, `"Bedroom light on"` or `"Turn off all lights"`).
   - Review the **Recognized command**, **Interpreted action**, and **Execution** status shown in the bottom sheet.
   - Tip: Name your gangs to match your actual physical switch wiring. Built-in aliases (such as `CR` / `bathroom` / `banyo` for Comfort Room, `kusina` for Kitchen, `sala` for Living Room, and `kwarto` for Bedroom) are supported automatically.

> **Online vs. Offline Behavior:** Local command interpretation (`VoiceCommandInterpreter`) and offline relay queueing (`sync_queue`) work without an internet connection, and queued voice commands replay automatically when reconnected. However, speech-to-text recognition (`speech_to_text`) relies on the device's OS speech recognition service and may require an active internet connection unless offline speech packs are supported and enabled by the OS (offline STT has not been verified across devices).

---

## System Architecture

ScaleVision uses a layered, offline-first Flutter architecture built with `provider` for state management, `sqflite` (`scalevision_local.db`) for local persistence and sync queueing, and **Firebase Authentication + Firebase Realtime Database** for cloud synchronization and ESP32 IoT communication.

- **Presentation Layer (`lib/screens/`, `lib/widgets/`, `lib/theme/`):** Material 3 UI organized into household tabs (`Home`, `Forecast`, `Devices`, `Alerts`, `Profile`), QR registration screens, and admin provisioning screens.
- **State Management (`lib/providers/`):** `HouseholdProvider`, `DeviceProvider`, `AdminProvisioningProvider`, and `SyncStatusProvider` wired via `MultiProvider` in `lib/main.dart`.
- **Domain & Service Layer (`lib/services/`):** Encapsulates authentication (`AuthService`, `AdminAuthService`), QR parsing and provisioning (`QrPayloadBuilder`, `ClaimTokenHasher`, `DeviceProvisioningService`, `DeviceRegistryService`, `DeviceCapabilityResolver`, `QrLabelExporter`), relay routing (`RelayRoutingAdapter`, `RelayControlService`), voice control (`VoiceSpeechService`, `VoiceCommandInterpreter`), forecasting (`ArimaService`), room management (`RoomService`), and connectivity/sync (`ConnectivityService`, `SyncManager`).
- **Offline-First Data Layer (`lib/data/`):** `OfflineDeviceRepository` serves SQLite cache immediately via `LocalDeviceDao` (`LocalDatabase` v5), reconciles updates from Firebase RTDB, and enqueues offline mutations and relay commands in `sync_queue` for FIFO replay.
- **Cloud & IoT Communication:** Firebase Realtime Database (`/admins`, `/device_registry`, `/device_secrets`, `/device_serials`, `/device_runtime`, `/households`, `/switches`) protected by `database.rules.json` acts as both cloud storage and the communication bridge to ESP32 hardware. Note that `lib/services/api_service.dart` is currently an empty placeholder, and Cloud Firestore is not used.

```mermaid
flowchart TD
    UI["Flutter UI (Screens & Widgets)"] --> Providers["State Management (Provider)"]
    Providers --> Auth["Auth & Admin Auth Services"]
    Providers --> Provisioning["Admin Provisioning & QR Label Export"]
    Providers --> Reg["QR Scanner & Device Setup"]
    Providers --> Monitoring["Dashboard, Forecast (ArimaService) & Alerts"]
    Providers --> Voice["Voice Control (VoiceSpeechService & VoiceCommandInterpreter)"]
    Providers --> Repo["OfflineDeviceRepository"]

    Repo --> SQLite["SQLite Local DB (scalevision_local.db v5)"]
    Repo --> Sync["SyncManager & ConnectivityService"]
    Repo --> Relay["RelayRoutingAdapter & RelayControlService"]
    Sync --> RTDB["Firebase Realtime Database & Rules"]
    Relay --> RTDB
    Provisioning --> RTDB
    Auth --> FAuth["Firebase Authentication"]
    Monitoring --> RTDB
    RTDB <--> IoT["ESP32 Hardware & PZEM-004T Sensors"]

    subgraph Planned["Planned / Not Yet Implemented"]
        P1["In-App Threshold Settings UI"]
        P2["In-App Voice & Control Log Viewer"]
        P3["Push Notifications"]
        P4["External Backend / REST API"]
    end
```

---

## Technology Stack

Verified against `pubspec.yaml`, `android/app/build.gradle.kts`, `android/app/src/main/AndroidManifest.xml`, and `ios/Runner/Info.plist`:

| Technology / Package | Version / Detail | Verified Purpose in ScaleVision |
|---|---|---|
| **Flutter** | Material 3 (`uses-material-design: true`) | Cross-platform mobile UI framework |
| **Dart** | SDK `^3.11.1` | Application programming language |
| **provider** | `^6.1.5+1` | Dependency injection and `ChangeNotifier` state management |
| **sqflite** & **path** | `^2.4.2` / `^1.9.1` | Local SQLite database (`scalevision_local.db`, schema v5) for offline caching, sync queue, and audit logs |
| **shared_preferences** | `^2.5.5` | Local key-value persistence for daily forecast execution tracking |
| **firebase_core** | `^4.7.0` | Firebase initialization with automatic Demo Mode fallback |
| **firebase_auth** | `^6.4.0` | Household and Admin Email/Password authentication |
| **firebase_database** | `^12.3.0` | Firebase Realtime Database cloud sync, device registry, and ESP32 relay/telemetry bridge |
| **connectivity_plus** | `^6.1.4` | Network connectivity monitoring for offline-first queueing and auto-sync |
| **mobile_scanner** | `^6.0.10` | Camera QR code scanning for device onboarding |
| **qr_flutter** | `^4.1.0` | QR code rendering and printable PNG label generation |
| **crypto** | `^3.0.7` | SHA-256 hashing of device claim tokens (`ClaimTokenHasher`) |
| **speech_to_text** | `^7.5.0` | Push-to-talk speech recognition for Smart Switch voice commands |
| **fl_chart** | `^1.2.0` | Dashboard 7-day bar chart and Forecast line chart |
| **intl** | `^0.20.2` | Date/time formatting in forecast, alerts, admin details, and node views |
| **path_provider**, **share_plus**, **csv** | `^2.1.5` / `^13.1.0` / `^8.0.0` | File storage and sharing for CSV energy exports and PNG QR labels (`csv` declared in `pubspec.yaml`; Profile formats CSV directly) |
| **sqflite_common_ffi** & **flutter_lints** | `^2.3.5` / `^6.0.0` | Automated unit/widget/SQLite testing and Dart lint rules |
| **Platform Permissions** | Android (`CAMERA`, `RECORD_AUDIO`, `RecognitionService`), iOS (`NSCameraUsageDescription`) | Camera QR scanning and Android microphone voice capture |

---

## Features

### Implemented

- [x] **Household Authentication & Demo Mode:** Firebase Email/Password sign-in and registration, household profile creation, and offline Demo Mode fallback (`LoginScreen`, `AuthService`).
- [x] **Admin Hardware Provisioning & QR Label Export:** Admin-gated provisioning of 1–3 gang Switches and Sockets with unique serial/sensor UID validation, SHA-256 claim token hashing, inventory search/filtering, metadata editing, status management (`disable`, `re-enable`, `revoke`, `delete` unclaimed), and printable PNG QR label export.
- [x] **QR Code Device Onboarding:** Camera QR scanning (`mobile_scanner`), payload validation (`scalevision://claim`), trusted registry lookup, capability verification, household setup (device name, room assignment, per-gang labels, voice toggle), atomic multi-path claiming, and offline pending-scan queueing.
- [x] **Dynamic Multi-Gang Device & Room Management:** Room-grouped device list, room filter chips, capability-gated gang controls (Smart Switches with relays vs. monitoring-only Sockets), inline device/gang editing, and legacy ESP32 switch path compatibility (`switches/switch_gang_1/relayCmd`, `switches/switch_gang_2/relayCmd`).
- [x] **Offline-First Persistence & Sync Engine:** 9-table SQLite schema (`scalevision_local.db` v5), SQLite-first reads with Firebase RTDB reconciliation, idempotent FIFO `sync_queue`, automatic replay on reconnect, and `SyncStatusBanner`.
- [x] **Smart Switch Voice Commands:** Per-switch push-to-talk speech capture, local English/Taglish rule-based command interpretation against gang labels and room aliases, all-gang ON/OFF support, capability/ownership validation, RTDB/offline-queued relay execution, and SQLite/RTDB audit logging (`voice_command_logs`, `control_logs`).
- [x] **Energy Dashboard, ARIMA Forecast, Alerts & CSV Export:** Live `sensor_data` voltage/slot monitoring, daily kWh & PHP cost card, 7-day trend and forecast charts (`fl_chart`), on-device ARIMA forecasting (`ArimaService`), live alerts stream, and legacy node CSV export.
- [x] **Automated Test Suite:** 18 test files under `test/` covering SQLite migrations, offline sync, provisioning, QR validation, relay routing, and voice command integration.

### In Progress

- [ ] **Unified Dashboard & Export Telemetry:** Home Dashboard and CSV export currently read `sensor_data` and legacy `nodes/`, while QR-registered device gang telemetry renders on device cards; full aggregation across dynamic registered devices is still in progress.
- [ ] **Voice Command UX & Cross-Platform Support:** Adding iOS microphone/speech usage descriptions (`NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription`), verifying guaranteed on-device offline speech-to-text, and expanding UI feedback/log visibility.
- [ ] **Household Lifecycle UI Controls:** Exposing existing backend support for unregistering household devices and renaming/deleting rooms in the household UI.
- [ ] **Closed-Loop Hardware Telemetry & Relay Confirmation:** Full end-to-end ESP32 firmware reporting on canonical `/device_runtime/{deviceId}/gangs/{gangId}/relayState` and per-gang telemetry paths.
- [ ] **Monthly Billing Analytics & 30-Day Forecast Pipeline:** Replacing placeholder monthly savings estimates (currently fixed at 8% in `ProfileScreen`) and connecting automated server/device 30-day forecast generation.

### Planned

- [ ] **Notification & Wattage Threshold Configuration UI:** Replacing the placeholder snackbar in Profile and exposing per-gang `alertThresholdWatts` controls in the UI.
- [ ] **In-App Voice & Control History Viewer:** UI screen to inspect recorded `voice_command_logs` and `control_logs`.
- [ ] **Configurable Electricity Tariff Rate:** In-app setting to customize the PHP/kWh electricity rate (`kElectricityRatePhpPerKwh`).
- [ ] **Push Notifications:** Background notifications for critical energy/threshold alerts.
- [ ] **External Backend / REST API Integration:** Implementing `lib/services/api_service.dart` if external backend services beyond Firebase RTDB are introduced.
- [ ] **Global Cross-Switch Voice Control / Custom Phrase Mapping:** Optional global voice launcher or custom per-gang command aliases.

---

## Installation and Setup

### Prerequisites

- **Flutter SDK** (compatible with Dart SDK `^3.11.1`)
- **Android Studio / Android SDK** (with Java 17 configured for Gradle builds)
- **Xcode** (for iOS builds on macOS)
- **Android physical device or emulator** (a physical Android device is recommended for camera QR scanning and microphone voice testing)
- **Firebase project** (optional—without Firebase configuration, the app runs in offline Demo Mode)

### 1. Clone and Install Dependencies

```bash
git clone <repository-url>
cd <project-folder>
flutter pub get
```

### 2. Firebase Configuration (Required for Live Mode)

Do **not** commit private credentials, API keys, or production configuration secrets to public repositories. To connect your own Firebase project:

1. Create a Firebase project and enable **Email/Password** sign-in under **Firebase Authentication**.
2. Enable **Firebase Realtime Database** and deploy the security rules from `database.rules.json`:
   ```bash
   firebase deploy --only database
   ```
3. Generate or supply your platform Firebase configuration files:
   - Run `flutterfire configure` to generate `lib/firebase_options.dart` and platform config files (`android/app/google-services.json`, iOS `GoogleService-Info.plist`).
4. *(Optional)* Grant **Admin Provisioning** access to an account by either:
   - Setting the Firebase Auth custom claim `admin: true` on the admin user, **or**
   - Adding `/admins/<admin_uid>: true` in Firebase Realtime Database.

> **Demo Mode:** If `lib/firebase_options.dart` is unconfigured or contains placeholder values, `main.dart` starts ScaleVision in offline Demo Mode automatically.

### 3. Platform Permissions

- **Android (`android/app/src/main/AndroidManifest.xml`):** `CAMERA`, `RECORD_AUDIO`, and the `android.speech.RecognitionService` query intent are already declared.
- **iOS (`ios/Runner/Info.plist`):** `NSCameraUsageDescription` is declared for QR scanning. Before testing voice commands on iOS, add `NSMicrophoneUsageDescription` and `NSSpeechRecognitionUsageDescription` to `ios/Runner/Info.plist`.

### 4. Run and Verify

```bash
flutter run
```

Run static analysis and automated tests:

```bash
flutter analyze
flutter test
```

---

## Screenshots

Application screenshots have not yet been added to this repository. Once captured, store them under an asset directory (e.g., `docs/screenshots/`) and link them below:

| Screen | Preview |
|---|---|
| Login & Demo Mode | *Pending screenshot* |
| Home Energy Dashboard | *Pending screenshot* |
| 7-Day ARIMA Forecast | *Pending screenshot* |
| Devices & Multi-Gang Control | *Pending screenshot* |
| QR Scanner & Device Setup | *Pending screenshot* |
| Voice Command Bottom Sheet | *Pending screenshot* |
| Admin Provisioning & QR Label | *Pending screenshot* |

---

## Project Structure

```text
.
├── android/                        # Android project config, Gradle, and AndroidManifest.xml
├── ios/                            # iOS Runner config and Info.plist
├── lib/
│   ├── main.dart                   # App entry point, Firebase/Demo init, MultiProvider setup
│   ├── firebase_options.dart         # Generated Firebase platform options
│   ├── constants/
│   │   └── billing.dart            # Reference tariff (PHP/kWh) and idle current threshold
│   ├── data/
│   │   ├── local_database.dart     # SQLite database manager (scalevision_local.db, v5)
│   │   ├── local_device_dao.dart   # SQLite DAO for devices, rooms, queue, and logs
│   │   └── offline_device_repository.dart # Offline-first cache, RTDB reconciliation & queue
│   ├── models/                     # Physical/household devices, gangs, QR payloads, voice/sync models
│   ├── providers/                  # DeviceProvider, HouseholdProvider, AdminProvisioningProvider, SyncStatusProvider
│   ├── screens/
│   │   ├── admin/                  # Admin login, inventory, create/edit/detail & QR label screens
│   │   ├── registration/           # QrScanScreen, DeviceSetupScreen, RegistrationResultScreen
│   │   ├── tabs/                   # DashboardScreen, ForecastScreen, DevicesScreen, AlertsScreen, ProfileScreen
│   │   ├── login_screen.dart       # Household login/registration screen
│   │   ├── main_nav_screen.dart    # 5-tab navigation shell with SyncStatusBanner
│   │   ├── dashboard_screen.dart   # Standalone dark-themed sensor dashboard prototype
│   │   └── node_detail_screen.dart # Legacy node diagnostics screen
│   ├── services/                   # Auth, AdminAuth, Provisioning, Registry, Relay, Voice, ARIMA, Sync, QR export
│   ├── theme/
│   │   └── scale_theme.dart        # Material 3 light theme configuration
│   └── widgets/                    # DeviceCard, GangControlTile, VoiceCommandSheet, charts & status banners
├── test/                           # Unit, widget, SQLite, provisioning, sync, and voice integration tests
├── database.rules.json             # Firebase Realtime Database security rules
├── firebase.json                   # FlutterFire configuration metadata
└── pubspec.yaml                    # Flutter dependencies and project configuration
```

---

## Development Status

ScaleVision is **actively under development**. The core Flutter application foundation is implemented and covered by automated unit, widget, and SQLite integration tests (`test/`), including:

- **Completed Milestones:** Firebase Auth with Demo Mode fallback, offline-first SQLite v5 persistence with FIFO sync queueing, administrative device provisioning with SHA-256 claim tokens and printable PNG QR labels, household QR scanning and atomic RTDB device claiming, capability-gated 1–3 gang Switch and Socket management with legacy ESP32 path compatibility, push-to-talk Smart Switch voice commands (English/Taglish rule-based matching + audit logging), live energy monitoring dashboard, alerts stream, and on-device 7-day ARIMA forecasting.
- **Ongoing Work:** Expanding end-to-end ESP32 hardware feedback integration, unifying dynamic multi-gang telemetry across the dashboard and CSV export, adding UI screens for household unregistration, threshold settings, and voice/control log history, and completing iOS voice permissions.
