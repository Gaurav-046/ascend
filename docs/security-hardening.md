# Ascend · CI/CD and security hardening

Status date: 2027-01-01. This covers Stages 1–6 as they exist in the repo
(XP design, database migrations, backend design and stubs, Flutter scaffold,
client screens). The backend Go service is not built yet, so backend items
below say what is **in place as stub/design** versus **not yet possible**.

---

## 1. CI/CD pipeline

File: `.github/workflows/ci.yml`. Runs on every pull request and on pushes to
`main`.

| Job | Tool | Fails the run when |
|---|---|---|
| `secrets` | gitleaks (pinned 8.21.2) over full git history | a secret or private key is found (config in `.gitleaks.toml`) |
| `backend` | gofmt, `go vet`, `go test -race`, `go build`, `govulncheck` | unformatted code, vet warning, failing test, or a reachable Go vulnerability |
| `container-scan` | Trivy image scan on `backend/Dockerfile` | any HIGH or CRITICAL image vulnerability with a fix (skipped while no Dockerfile) |
| `flutter` | `flutter pub get`, `flutter analyze`, `flutter test` | analyzer error or failing test (test step notes when no test folder) |
| `flutter` deps | Trivy filesystem scan of `app/pubspec.lock` | any HIGH or CRITICAL dependency vulnerability with a fix |
| `flutter` build | `flutter build apk --release --obfuscate --split-debug-info=...` | build error (skipped while no `android/` or `ios/` folder) |
| `database` | PostgreSQL 18 service, apply `db/migrations/*.sql`, run `db/tests/smoke_test.sql` | any migration error or smoke test failure (must print `ALL TESTS PASSED`) |
| `ci-ok` | gate job, `needs` all jobs | any needed job failed, timed out or was cancelled |

**Blocking merge:** after the repo is pushed to GitHub, turn on branch
protection for `main`:

1. Settings → Branches → Add branch protection rule for `main`.
2. Require status check **`CI gate`** and the individual jobs (`Secret scan`,
   `Backend (Go) lint, test, build, vuln scan`, `Container image scan`,
   `Flutter analyze, test, dependency scan`, `Database migrations and smoke
   test`).
3. Require a pull request before merging, require approvals, dismiss stale
   reviews, require branches to be up to date, and block force pushes.

"Flutter pub audit equivalent": there is no built-in Dart audit command.
Trivy reads `pubspec.lock` (Dart support) and fails on HIGH/CRITICAL. OSV-Scanner
is an acceptable alternative if you prefer it.

No workflow contains secrets today. When one is added, read it from
`${{ secrets.NAME }}` or a cloud secrets manager only.

---

## 2. Secrets

- No hardcoded secrets were found in the repo. `app/env/*.example.json` hold
  placeholders only (`YOUR_SUPABASE_ANON_KEY`, `BASE64_SHA256_PIN...`).
- Real config goes in `app/env/prod.json` (build time) and environment
  variables or a secrets manager on the backend. `.gitignore` excludes
  `app/env/*.json` (except examples), `.env*`, keystores and keys.
- Pre-commit scanner: `.pre-commit-config.yaml` runs gitleaks on staged files
  plus `detect-private-key` and `check-added-large-files`. Setup per machine:

  ```bash
  pip install pre-commit && pre-commit install
  ```

- CI runs the same gitleaks scan on every pull request.
- The Supabase anon key ships in the client by design and is protected by RLS;
  the `service_role` key must stay server-side only.

---

## 3. Cloudflare WAF and rate limiting

Not applied yet: this needs the Cloudflare account and the API domain. Steps
for the API host (`api.ascend.app`, DNS proxied / orange cloud):

1. **TLS:** SSL/TLS mode **Full (strict)**; turn on Automatic HTTPS Rewrites
   and HSTS. Origin accepts connections only from Cloudflare IP ranges.
2. **WAF managed rules:** enable Cloudflare Managed Ruleset and OWASP Core
   Ruleset. Stop only on high-confidence/score ≥ 40 attacks; log first, then
   block.
3. **Rate limiting rules (edge)** — first line of defence. App-level limits in
   `docs/backend-architecture.md` stay as second line.

   | Rule | Path | Limit | Action |
   |---|---|---|---|
   | Auth | `/v1/auth/*` | 30 requests / minute / IP | block for 1 minute |
   | Session write | `POST /v1/sessions` | 60 / minute / IP | block for 1 minute |
   | Ads and billing | `/v1/ads/*`, `/v1/premium/*`, `/v1/billing/*` | 30 / minute / IP | block for 1 minute |
   | Webhooks | `/v1/webhooks/*` | 600 / minute / IP, allow only provider IP ranges | block for 1 minute |
   | API default | `/v1/*` | 300 / minute / IP | managed challenge |

4. **Bot protection:** Bot Fight Mode on; Under Attack Mode as a break-glass
   switch.
5. **Headers:** add security headers (HSTS, `X-Content-Type-Options: nosniff`,
   `Referrer-Policy: no-referrer`) at the edge or in backend middleware.
6. **Origin lock:** firewall on the origin accepts 443 only from Cloudflare
   published IP ranges. Never expose the origin directly.
7. **Custom rule:** block requests to `/v1/webhooks/*` that are not POST, and
   drop bodies over 1 MB on `/v1/*` for the Go API.

While `MONETIZATION_ENABLED=false`, the ads and billing paths can return 404 at
the edge as well (defence in depth; the backend already disables them).

---

## 4. Final security review checklist

| Item | Status | Evidence |
|---|---|---|
| RLS enabled on **every** table | PASS | 13 tables created in `0002`, `0003`, `0006`; 13 `enable row level security` statements in `0004` (12 tables) and `0006` (`refresh_tokens`). Smoke test checks cross-user isolation |
| Writes to money/XP tables only via service role or `security definer` functions | PASS | `0004` policies; `0005` functions; smoke test `A cannot write premium_balance`, `anon cannot read premium_balance` |
| All premium checks server-side | PASS (design + stub) | Client never sends premium; token claim is server-signed; `auth.HasPremium` is the single gate; flag off → always premium. No client gating exists |
| Certificate pinning active in release builds | PASS (config), not runtime-tested | `app_config.dart`: `STRICT_PINNING` defaults true, release build fails without ≥ 2 pins and https URL; `tool/build_release.sh` refuses placeholder pins; single pinned Dio used for all API calls. Not yet run on a device |
| No sensitive data in logs | PASS so far | Client has no `print`/`debugPrint`/Dio log interceptor; backend design uses explicit `slog` fields only (section 8), no tokens/payment data. Login throttling and lockout audit logs planned server-side |
| No secrets hardcoded or committed | PASS | grep + gitleaks config; placeholder-only examples; `.gitignore` added |
| No ad/payment SDK keys or calls | PASS (testing phase) | `MONETIZATION_ENABLED=false` on both sides; routes hidden; no SDK dependencies in `pubspec.yaml` |
| Tokens only in secure storage | PASS | `flutter_secure_storage`; no SharedPreferences anywhere |
| Release builds obfuscated with split symbols | PASS (script) | `tool/build_release.sh`, not yet run (no platform folders) |
| Database smoke test green | PASS | `db/tests/smoke_test.sql` → `ALL TESTS PASSED` on PostgreSQL 18 |
| Backend unit tests for the premium flag | PASS (new) | `backend/internal/auth/premium_test.go`; runs in CI |

---

## 5. Remaining gaps (Stages 1–6 review)

| # | Gap | Impact | Next step |
|---|---|---|---|
| 1 | **Go backend service does not exist.** Only `backend/go.mod`, `feature_flags.go` and `auth/premium.go` stubs exist. | CI covers the stub package only. No live API, endpoints, JWT middleware, rate limits or logs run yet. | Build `backend/cmd/api` from `docs/backend-architecture.md`; CI `backend` and `container-scan` jobs then cover it. |
| 2 | **No `backend/Dockerfile`.** | Image scan is skipped. | Add a distroless static build Dockerfile; Trivy image scan starts automatically. |
| 3 | **No Flutter platform folders** (`android/`, `ios/`) and **no `pubspec.lock`** committed. | Release build step in CI is skipped; deps scan runs only after `flutter pub get` in CI. | Run `flutter create . --platforms=android,ios --org app.ascend --project-name ascend` in `app/`, commit `pubspec.lock`. |
| 4 | **Flutter code never analyzed or run.** Flutter SDK was not available on the build machine. | First CI `flutter analyze` may fail on lint/type issues. | Run CI once, fix analyzer findings before merge. |
| 5 | **No Flutter tests.** Only the DB smoke test and new Go flag tests exist. | Client logic (XP estimate, sync queue) has no automated coverage. | Add widget/unit tests for `SyncController` and the log sheet. |
| 6 | **Not a git repository yet** (no `.git`). | Workflows cannot run until the code is pushed to GitHub. | `git init`, push to GitHub, apply branch protection. |
| 7 | **Cloudflare not configured.** | No edge WAF/rate limit today; only app-level limits exist in design. | Apply section 3 steps when the API domain exists. |
| 8 | **Screens 4–7 still Stage 4 placeholders** (home, player card, quest log, settings); Trailhead restyle and player-card image share are not built. | Not security, but the UI is incomplete; hidden monetization blocks live in old-style screens. | Continue screen build order (4–7). |
| 9 | **Screens not run on a device**; pinning and secure storage are checked by code reading only. | Runtime behaviour unverified. | Smoke test on Android/iOS with a real pinned cert. |
| 10 | **`service_role` bypasses RLS by design.** | Any leak of that key exposes all data. | Keep it only in the backend environment; never in the app or CI logs. Rotate on staff change. |
| 11 | **Backend webhook signature checks (AdMob ECDSA, Stripe)** are design only, and monetization is off. | Fine while flagged off; must exist before flag goes on. | Implement in the Go service and test with provider sandboxes before enabling. |
| 12 | **Optional:** CodeQL / Dependabot / SAST, and a `gosec` step in CI. | Extra code-level scanning. | Add if desired; not required for the high-severity gate now. |
