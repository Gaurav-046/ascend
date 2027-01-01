# Ascend — Flutter Client (Stage 4 scaffold)

Flutter (Dart 3, sound null safety) client for the Stage 3 Go API.
Code lives in `app/`. This document covers the project structure, routing,
the shell, auth/token handling, certificate pinning, offline logging and
release builds.

> **Not verified here:** Flutter/Dart is not installed on this machine, so
> `flutter pub get`, `flutter analyze` and a build were NOT run. Treat the
> code as a reviewed scaffold: run `flutter analyze` after the platform
> folders are generated (section 1).

---

## 1. Project structure

```
app/
  pubspec.yaml                    deps: flutter_riverpod, go_router, dio,
                                  flutter_secure_storage, connectivity_plus,
                                  path_provider, uuid, crypto, supabase_flutter,
                                  url_launcher
  analysis_options.yaml           flutter_lints + strict-casts / strict-inference /
                                  strict-raw-types
  env/
    prod.example.json             --dart-define-from-file template (release)
    dev.example.json              local API template (no pins)
  tool/
    build_release.sh              obfuscate + split-debug-info + symbols archive
  lib/
    main.dart                     config check, Supabase init, ProviderScope
    app.dart                      MaterialApp.router + theme
    core/
      config/app_config.dart      dart-define config, release validation
      theme/app_theme.dart        dark "System window" theme
      providers.dart              Riverpod DI: config, storage, Dio, API client
      network/
        pinned_http_client.dart   certificate pinning (dart:io HttpClient)
        auth_interceptor.dart     Bearer header, single-flight 401 refresh
        session_refresher.dart    POST /v1/auth/refresh + token rotation
        api_client.dart           JSON GET/POST wrapper
        api_exception.dart        API error model (code, status, fields)
      storage/
        secure_storage.dart       flutter_secure_storage: tokens + flags
        offline_queue_store.dart  durable FIFO queue file for sessions
      sync/sync_service.dart      offline queue controller (Notifier)
      router/
        routes.dart               route names
        app_router.dart           GoRouter + auth redirects
      widgets/
        app_shell.dart            bottom navigation shell
        async_status.dart         loading / retry / progress widgets
      utils/json_utils.dart       null-safe JSON readers
    features/
      auth/
        domain/auth_user.dart
        data/auth_repository.dart         Supabase sign-in -> /v1/auth/session
        application/auth_controller.dart  session state for the router
        presentation/splash_screen.dart
        presentation/sign_in_screen.dart
      onboarding/presentation/onboarding_quiz_screen.dart
      home/presentation/home_screen.dart
      workouts/
        domain/session_draft.dart         POST /v1/sessions payload + queue item
        presentation/log_workout_screen.dart
      plan/presentation/ai_plan_screen.dart
      quests/
        domain/quest.dart
        application/quest_providers.dart
        presentation/quest_log_screen.dart
      player/
        domain/player_card.dart
        application/player_providers.dart
        presentation/player_card_screen.dart
      ads/
        domain/ad_models.dart
        data/ads_repository.dart
        presentation/rewarded_ads_screen.dart
      subscription/
        domain/subscription_models.dart
        data/billing_repository.dart
        presentation/subscription_screen.dart
      settings/presentation/settings_screen.dart
```

Platform folders (`android/`, `ios/`) are not committed. Generate them once
from `app/`:

```bash
flutter create . --platforms=android,ios --org app.ascend --project-name ascend
```

Then set `minSdk` 23 (flutter_secure_storage) and add `uses-permission
android.permission.INTERNET` if missing.

---

## 2. State management: Riverpod (why)

**Pick: `flutter_riverpod` 2.x with `Notifier` / `FutureProvider`.**

| Reason | Detail |
|---|---|
| Compile-time safety | Providers and their result types are checked by the compiler; no `BuildContext` lookups, no runtime type strings like Bloc events |
| Less boilerplate for this app | Most state is async server data (player card, quests, credits, subscription). `FutureProvider.autoDispose` gives loading/error/data + refresh + caching in a few lines; the same in Bloc needs event, state and bloc classes per feature |
| Shared, overridable dependencies | Config, token store, Dio and the pinned client are providers. Tests can override `apiClientProvider` with a fake, and `appConfigProvider` with a test config |
| Fine-grained rebuilds | `ref.watch(syncRevisionProvider)` makes the player card refetch after a queued session syncs or a quest completes, without wiring manual events |
| Works with the shell | `go_router` redirects listen to `authControllerProvider` through a small `ChangeNotifier` bridge |
| Long-lived queues | `SyncController` (a `Notifier`) owns the connectivity subscription and flush logic; `ref.onDispose` cleans it up |

Bloc would also work. Riverpod wins here because the app is mostly remote
data plus one background queue, and the provider graph makes the pinned Dio
impossible to bypass by accident.

---

## 3. Routing and navigation

`GoRouter` with one redirect function and one `StatefulShellRoute.indexedStack`
(five tabs keep their own stacks).

```
/                         SplashScreen             (session bootstrap)
/onboarding               OnboardingQuizScreen     (quiz, 3 steps)
/sign-in                  SignInScreen             (Supabase email + password)
StatefulShellRoute
  /home                   HomeScreen               [tab 0] dashboard
  /quests                 QuestLogScreen           [tab 1] quest log
  /log                    LogWorkoutScreen         [tab 2] workout logging
  /player                 PlayerCardScreen         [tab 3] player card / profile
  /settings               SettingsScreen           [tab 4]
/plan                     AiPlanScreen             (full screen, pushes over shell)
/ads                      RewardedAdsScreen        (full screen)
/subscription             SubscriptionScreen       (full screen)
```

Redirect rules (`app_router.dart`):

| Auth state | Allowed location | Any other location goes to |
|---|---|---|
| bootstrapping | `/` | `/` |
| signed out, onboarding not done | `/onboarding` | `/onboarding` |
| signed out, onboarding done | `/sign-in` | `/sign-in` |
| signed in | all app routes | `/` `/sign-in` `/onboarding` go to `/home` |

The router is refreshed when `authControllerProvider` changes (login, logout,
onboarding done, bootstrap done). A successful sign-in lands on `/home`; sign
out from Settings lands on `/sign-in`. `context.push('/plan')` from Home opens
a full-screen page above the current tab; Back returns to the same tab.

---

## 4. Auth, tokens, secure storage

- Supabase Auth does the sign-in (`AuthRepository.signInWithPassword`). The
  Supabase access token is sent once to `POST /v1/auth/session` and never
  stored.
- Tokens come back as an Ascend access JWT (10 minutes, signed premium claim)
  and a rotating refresh token. Both are stored only through
  `flutter_secure_storage` (`TokenStore` in `core/storage/secure_storage.dart`:
  Android encrypted shared preferences, iOS Keychain
  `first_unlock_this_device`). `SharedPreferences` is not a dependency.
- Every API request gets `Authorization: Bearer <access JWT>` from
  `AuthInterceptor`. On a 401 it calls `SessionRefresher.refresh()` once and
  replays the request. `QueuedInterceptor` serializes parallel 401s, so only
  one rotation happens (refresh tokens are single-use on the server).
- A 401 from `/v1/auth/refresh` clears the stored tokens; the next API call or
  app start ends up signed out.
- App start (`AuthController.bootstrap`): read flags and tokens; rotate an
  expired access token; call `GET /v1/me` to verify the session; on network
  errors with valid tokens stay signed in and let screens retry.
- Premium is never read from client storage. The player card and subscription
  screens read live database state. After `POST /v1/premium/redeem` the
  returned fresh access JWT replaces the stored access token
  (`TokenStore.updateAccessToken`), and the controller re-mints claims with
  `refreshSessionClaims()`.

---

## 5. Certificate pinning

All API traffic goes through one function, `createPinnedDio(config)` in
`core/network/pinned_http_client.dart`. It wraps a `dart:io HttpClient`:

```dart
final client = HttpClient(context: SecurityContext(withTrustedRoots: !config.strictPinning));
client.badCertificateCallback = (cert, host, port) {
  final fingerprint = base64.encode(sha256.convert(cert.der).bytes);
  return pins.contains(fingerprint);
};
```

- Pins are base64 SHA-256 hashes of the DER certificate.
- `STRICT_PINNING=true` (release default) sets `withTrustedRoots: false`, so
  the system root store is not trusted at all. Every handshake must present a
  pinned certificate; a user-installed or corporate CA cannot intercept calls.
  Hostname checking is replaced by exact certificate identity.
- `STRICT_PINNING=false` keeps normal system trust and only applies pins when
  the platform rejects a certificate. Use it for local development only.
- `AppConfig.assertValid()` refuses to start a release build with HTTP, no
  pins, or fewer than two pins.
- Two pins are required (current leaf + backup / next certificate) so the
  server can rotate the certificate without bricking installed apps.
- Pin the host that terminates TLS for `API_BASE_URL` (your API gateway or
  the Supabase API domain if you call it directly; this app talks only to the
  Go API).

Get the pins:

```bash
# Leaf certificate currently served:
openssl s_client -connect api.ascend.app:443 -servername api.ascend.app </dev/null \
  | openssl x509 -outform der | openssl dgst -sha256 -binary | openssl base64
```

Pins are read from `API_CERT_PINS` (comma separated) via
`env/prod.json` + `--dart-define-from-file`. They are compiled into the app
binary; a rebuilt app is needed to change them.

Rotation procedure: deploy the next certificate, add its pin to the app
release before it is used, keep the old pin until all supported app versions
have the new pin, then remove the old pin.

---

## 6. Offline workout logging and background sync

Files: `features/workouts/domain/session_draft.dart`,
`core/storage/offline_queue_store.dart`, `core/sync/sync_service.dart`,
`features/workouts/presentation/log_workout_screen.dart`.

```mermaid
sequenceDiagram
    participant UI as LogWorkoutScreen
    participant SC as SyncController
    participant Q as OfflineQueueStore (file)
    participant API as Go API

    UI->>SC: submit(SessionDraft)
    SC->>Q: enqueue(draft)  (atomic file write, FIFO)
    SC->>SC: loadPending() -> pending count
    SC->>API: POST /v1/sessions (client_session_id = idempotency key)
    alt 200/201
        API-->>SC: award {xp_awarded, breakdown, level...}
        SC->>Q: remove(clientSessionId)
        SC->>SC: bump syncRevisionProvider (player card refetches)
        SC-->>UI: awarded (+150 XP)
    else network error / timeout / 5xx / 429 / 401
        SC->>SC: stop run, keep draft in queue
        SC-->>UI: queued (saved offline)
    else 4xx (validation, 409, ...)
        SC->>Q: remove(clientSessionId)
        SC-->>UI: rejected (server message)
    end

    Note over SC: connectivity_plus emits "online" later
    SC->>Q: readAll()
    SC->>API: POST /v1/sessions for each draft (oldest first)
    API-->>SC: award -> remove from queue, bump revision
```

- **Durable first:** the draft is written to
  `<app support dir>/offline/ascend_pending_sessions.json` before any network
  call. A crash or kill right after "Save session" cannot lose it.
- **Atomic writes:** temp file + rename, serialized through a future lock.
  A corrupt file is treated as an empty queue.
- **Idempotent:** `client_session_id` is generated once (UUID v4) and reused on
  every retry. A reply lost after the server awarded XP gives the same award
  on retry, not a second one.
- **Triggers for flush:** app start, connectivity change to online, after each
  submit, and "Sync now" in Settings / Home / Log screens.
- **What is NOT dropped:** network errors, timeouts, 408, 429, 5xx and 401
  (signed out with a pending queue) keep the draft. Only a permanent 4xx
  rejection removes it, with the server message shown to the user.
- **Activity key:** custom sessions use
  `custom:<type>:<duration>:<intensity>`, so the server repeat penalty counts
  identical sessions correctly.
- **While offline the app still needs to start:** `AuthController.bootstrap`
  accepts a refresh failure caused by the network and keeps the user signed in
  when stored tokens exist.

Limitation: sync runs while the Flutter engine is alive (foreground, and for
a short time after backgrounding). Waking the app from a killed state when
connectivity returns needs a native background task (`workmanager` or
`background_fetch`). `SyncController.flush()` is written so a background
callback can call it, but that plugin is not wired in this scaffold.

---

## 7. Release build configuration

`app/tool/build_release.sh`:

```bash
cd app
cp env/prod.example.json env/prod.json   # fill in URL, Supabase keys, pins
ENV_FILE=env/prod.json ./tool/build_release.sh android
ENV_FILE=env/prod.json ./tool/build_release.sh ios   # macOS only
```

Under the hood:

```bash
flutter build appbundle --release \
  --obfuscate \
  --split-debug-info=build/symbols/<version>/android/aab \
  --dart-define-from-file=env/prod.json

flutter build apk --release --obfuscate \
  --split-debug-info=build/symbols/<version>/android/apk \
  --dart-define-from-file=env/prod.json

flutter build ipa --release --obfuscate \
  --split-debug-info=build/symbols/<version>/ios \
  --dart-define-from-file=env/prod.json
```

- `--obfuscate` + `--split-debug-info` keeps stack traces readable only with
  the symbol files. The script tars them to
  `build/symbols/ascend-<version>-symbols.tar.gz`; archive that privately and
  upload it to crash reporting. Never commit or ship it.
- The script refuses to run while placeholder pins are in the env file.
- Signing: configure the Android upload keystore (`android/key.properties`,
  not committed) and the iOS distribution profile in Xcode before IPA builds.
- `env/prod.json` contains only the Supabase anon key (public by design) and
  the certificate pins. The Stripe secret, webhook secret, Supabase service
  key, JWT signing key and `INTENT_HMAC_KEY` stay on the server only.

---

## 8. Screen behaviour summary

| Screen | API calls | Notes |
|---|---|---|
| Onboarding quiz | none | 3 questions, sets local flag via `AuthController.completeOnboarding` |
| Sign in | Supabase `signInWithPassword`, `POST /v1/auth/session` | Error text from API error body |
| Home | `GET /v1/player/card` | Pending-sync banner, rank/level/streak, quick links |
| Log workout | `POST /v1/sessions` (or queue) | Activity type, duration 5–120 min, intensity, notes; pending list + Sync now |
| AI plan | none yet | UI shell; collects goal/equipment/days. No plan endpoint exists in Stage 3 |
| Quest log | `GET /v1/quests/today`, `POST /v1/quests/{id}/complete` | Per-quest busy state, refreshes card |
| Player card | `GET /v1/player/card` | Stats, streak, premium tile links to ads and plans |
| Rewarded ads | `GET /v1/ads/credits`, `POST /v1/ads/reward-intent`, `POST /v1/premium/redeem` | AdMob ad SDK itself is not wired; the screen obtains the claim token and explains the next step |
| Subscription | `GET /v1/subscription`, `POST /v1/billing/checkout-session`, `POST /v1/billing/portal-session` | Opens Stripe URLs externally; never sends price or payment state |
| Settings | `POST /v1/auth/logout` via `AuthController.signOut` | Pending queue count, Sync now, service info, sign out |

All API calls go through `apiClientProvider` → the pinned Dio. No feature code
creates a `Dio` or `HttpClient` directly.

---

## 9. Next steps to make it run

1. Install Flutter 3.24+.
2. In `app/`: `flutter create . --platforms=android,ios --org app.ascend --project-name ascend`
   (keeps `lib/`, `pubspec.yaml`).
3. `flutter pub get && flutter analyze` and fix anything the analyzer reports.
   This is the first real compile check; it was not possible in this
   environment.
4. Fill `env/dev.json`, run `flutter run --dart-define-from-file=env/dev.json`.
5. Add the AdMob rewarded ad plugin on the Rewarded ads screen and pass
   `intent.claimToken` as `customData`; credits then arrive through the AdMob
   S2S callback.
6. Optional: add `workmanager` for sync while the app is killed.
