# Readest

[中文](README.zh-CN.md)

Self-hosted Readest (`v0.12.26`) ebook reader and sync backend powered by self-hosted Supabase and Cloudflare R2, served at `https://read.xxvlab.com`.

## Architecture & Unlocked Features

### Services

| Service | Image | Networks | CPU / Mem | Role |
|---|---|---|---|---|
| `client` | `ghcr.io/readest/readest:0.12.26` | `app-readest`, `internal` | `0.25` / `1024m` | Next.js web UI and API routes |
| `kong` | `kong:2.8.1` | `app-readest`, `internal` | `0.10` / `384m` | Stateless Supabase internal gateway (`/auth/v1/*`, `/rest/v1/*`) |
| `db` | `supabase/postgres:15.8.1.085` | `internal` | `0.20` / `768m` | PostgreSQL with Supabase extensions and Readest migrations |
| `auth` | `supabase/gotrue:v2.185.0` | `internal` | `0.05` / `128m` | Authentication and JWT issuance |
| `rest` | `postgrest/postgrest:v14.3` | `internal` | `0.05` / `128m` | PostgreSQL REST API |

- **Object storage**: **Cloudflare R2** (`OBJECT_STORAGE_TYPE=r2`). Clients upload and download book files directly against R2 via presigned URLs, avoiding server proxy bandwidth, local disk growth, and large backup snapshots.
- **Single-origin routing (`site.caddy`)**: The web app, `/auth/v1/*`, `/rest/v1/*`, and `/gemini/v1/*` all share `https://read.xxvlab.com`.

### Unlocked Features

- **`SELF_HOSTED=true`**: Unlocks all premium features with or without sign-in: third-party sync (WebDAV / S3), unlimited sync devices, offline TTS audio cache, Audiobookshelf offline downloads, Anki export/sync, Nearby BookDrop pairing, Send to Readest, custom LLM translators, and custom TTS services.
- **Quotas**:
  - `STORAGE_FIXED_QUOTA` defaults to `8589934592` (`8 GiB`, safely within Cloudflare R2's 10 GB free tier), overridable in `/srv/apps/readest/.env`.
  - `TRANSLATION_FIXED_QUOTA` defaults to `10000000` (`10M` chars/day), overridable in `/srv/apps/readest/.env`.
- **Gemini AI features**: Edge Caddy exposes a keyless same-origin passthrough at `/gemini/v1/*` so your own Gemini API key works across **AI translation, X-Ray, Context Dictionary, and AI Assistant chat + RAG**.

---

## Prerequisites

### 1. DNS

Create an `A` record for `read.xxvlab.com` pointing to the main server's public IP and wait for propagation before running `ops up readest` so Let's Encrypt issuance succeeds on the first try.

### 2. Cloudflare R2 Bucket, CORS & Zero-Cost Guardrails

1. In Cloudflare Dashboard → **R2 Object Storage**, create a private bucket (e.g. `readest-files`) using the **Standard** storage class (never select Infrequent Access, which has no free tier).
2. Under **Manage R2 API Tokens**, create a token with **Object Read & Write** permission scoped strictly to this bucket and record:
   - `R2_ACCOUNT_ID`
   - `R2_BUCKET_NAME`
   - `R2_ACCESS_KEY_ID`
   - `R2_SECRET_ACCESS_KEY`
3. In the bucket's **Settings → CORS Policy**, add the following rule (required for browser uploads/downloads):

```json
[
  {
    "AllowedOrigins": [
      "https://read.xxvlab.com"
    ],
    "AllowedMethods": [
      "GET",
      "PUT",
      "HEAD",
      "DELETE"
    ],
    "AllowedHeaders": [
      "*"
    ],
    "ExposeHeaders": [
      "ETag",
      "Content-Length",
      "Content-Type"
    ],
    "MaxAgeSeconds": 3600
  }
]
```

4. **R2 Zero-Cost Safety Checklist** (R2's free tier covers 10 GB/month storage, 1M Class A writes, 10M Class B reads, and free egress, **with no native hard spending cap**):
   - **Keep the bucket private**: never enable Public Access, `r2.dev`, or a public custom domain.
   - **Clean up aborted uploads**: under **Settings → Object lifecycle rules**, add a rule to **Abort incomplete multipart uploads after 7 days**.
   - **Enforce app-level quota & lock signups**: keep the default `STORAGE_FIXED_QUOTA=8589934592` (`8 GiB`) and set `DISABLE_SIGNUP=true` immediately after registering your account.
   - **Enable a \$1.00 budget alert**: in Cloudflare Dashboard → **Manage Account → Billing → Billable Usage / Spend Management → Create budget alert**, set a `$1.00` email alert so any unexpected usage can be stopped immediately by revoking the R2 API token.

---

## Secrets & `/srv/apps/readest/.env`

On the main server (`xxvlab-a1`), prepare the data directory:

```bash
install -d -m 700 /srv/apps/readest
```

### 1. Generate Database Password & JWT Secret

```bash
POSTGRES_PASSWORD=$(openssl rand -hex 32)
JWT_SECRET=$(openssl rand -hex 32)
```

### 2. Sign `ANON_KEY` and `SERVICE_ROLE_KEY`

Generate standard HS256 JWTs signed with `JWT_SECRET` locally on the server (10-year expiry):

```bash
python3 - "$JWT_SECRET" <<'PY'
import base64, hashlib, hmac, json, sys, time

secret = sys.argv[1].encode()
now = int(time.time())
exp = now + 10 * 365 * 24 * 3600

def sign(role):
    b64 = lambda d: base64.urlsafe_b64encode(
        json.dumps(d, separators=(",", ":")).encode()
    ).rstrip(b"=").decode()
    head = b64({"alg": "HS256", "typ": "JWT"})
    body = b64({"role": role, "iss": "supabase", "iat": now, "exp": exp})
    msg = f"{head}.{body}".encode()
    sig = base64.urlsafe_b64encode(
        hmac.new(secret, msg, hashlib.sha256).digest()
    ).rstrip(b"=").decode()
    return f"{head}.{body}.{sig}"

print("ANON_KEY=" + sign("anon"))
print("SERVICE_ROLE_KEY=" + sign("service_role"))
PY
```

### 3. Write `/srv/apps/readest/.env`

```bash
cat <<'EOF' > /srv/apps/readest/.env
POSTGRES_PASSWORD=<generated POSTGRES_PASSWORD>
JWT_SECRET=<generated JWT_SECRET>
ANON_KEY=<generated ANON_KEY>
SERVICE_ROLE_KEY=<generated SERVICE_ROLE_KEY>

R2_ACCOUNT_ID=<Cloudflare Account ID>
R2_BUCKET_NAME=<R2 bucket name, e.g. readest-files>
R2_ACCESS_KEY_ID=<R2 Access Key ID>
R2_SECRET_ACCESS_KEY=<R2 Secret Access Key>

# Optional: set true after creating your own account
# DISABLE_SIGNUP=true
# Optional: quota overrides (defaults: 8 GiB / 10M chars)
# STORAGE_FIXED_QUOTA=8589934592
# TRANSLATION_FIXED_QUOTA=10000000
EOF
chmod 600 /srv/apps/readest/.env
```

> Note: Every uncommented key in [`.env.example`](.env.example) is required by `ops up readest`. Optional overrides remain commented in `.env.example` with defaults defined in [`compose.yaml`](compose.yaml).

---

## First Sync, Startup & Locking Signups

1. Sync from local Git Bash (runs `ops lint` before replacing `/opt/ops`):

   ```bash
   scripts/sync.sh xxvlab-a1
   ```

2. Start on the server and verify:

   ```bash
   ops up readest
   ops status
   ```

   Confirm `readest` reports `5/5`.

3. Verify endpoints:

   ```bash
   curl -fsS https://read.xxvlab.com/runtime-config.js
   curl -fsS https://read.xxvlab.com/auth/v1/health
   ```

   `runtime-config.js` should report `"selfHosted":true`, `"objectStorageType":"r2"`, and `"storageFixedQuota":8589934592`.

4. Open `https://read.xxvlab.com` and register your personal account (`ENABLE_EMAIL_AUTOCONFIRM=true` by default, so no SMTP setup is required for initial signup).

5. **Close public signups** immediately after creating your account:

   ```bash
   echo 'DISABLE_SIGNUP=true' >> /srv/apps/readest/.env
   ops up readest
   ```

### Admin User Management (Creating / Inviting Users While Signups Are Disabled)

Readest's built-in signup form does not include an invite-code field. With `DISABLE_SIGNUP=true`, an admin can still provision or invite users via GoTrue's internal Admin API:

1. **Create an active user directly (no SMTP required)**:

   ```bash
   cd /opt/ops/apps/readest
   docker compose --env-file /srv/apps/readest/.env exec -T client node -e '
     fetch("http://kong:8000/auth/v1/admin/users", {
       method: "POST",
       headers: {
         apikey: process.env.SUPABASE_ADMIN_KEY,
         Authorization: "Bearer " + process.env.SUPABASE_ADMIN_KEY,
         "Content-Type": "application/json",
       },
       body: JSON.stringify({
         email: process.argv[1],
         password: process.argv[2],
         email_confirm: true,
       }),
     }).then(r => r.text()).then(console.log);
   ' "friend@example.com" "temporary-password"
   ```

2. **Send a one-time email invite link (requires `SMTP_*` configured in `/srv/apps/readest/.env`)**:

   ```bash
   cd /opt/ops/apps/readest
   docker compose --env-file /srv/apps/readest/.env exec -T client node -e '
     fetch("http://kong:8000/auth/v1/invite", {
       method: "POST",
       headers: {
         apikey: process.env.SUPABASE_ADMIN_KEY,
         Authorization: "Bearer " + process.env.SUPABASE_ADMIN_KEY,
         "Content-Type": "application/json",
       },
       body: JSON.stringify({ email: process.argv[1] }),
     }).then(r => r.text()).then(console.log);
   ' "friend@example.com"
   ```

> **Multi-user R2 quota note**: `STORAGE_FIXED_QUOTA` is enforced **per user**. If N users share a single 10 GB free Cloudflare R2 bucket, divide `STORAGE_FIXED_QUOTA` in `/srv/apps/readest/.env` accordingly (e.g., `STORAGE_FIXED_QUOTA=4294967296` = 4 GiB per user when shared by 2 users).

---

## AI Configuration (Gemini API Key)

### Why `/gemini/v1/*` exists in `site.caddy`

- Readest's **AI translation, X-Ray, and Context Dictionary** (`openaiCompatible.ts`) can talk directly to Gemini's OpenAI-compatible endpoint.
- However, Readest Web's **AI Assistant / RAG chat** (`OpenRouterProvider.ts`) adds `HTTP-Referer` and `X-Title` headers on browser `fetch`, causing `generativelanguage.googleapis.com` to reject the CORS `OPTIONS` preflight with `403 Forbidden`.
- [`site.caddy`](site.caddy) adds a **keyless same-origin passthrough** at `/gemini/v1/*` → `https://generativelanguage.googleapis.com/v1beta/openai/*` that strips `HTTP-Referer`, `X-Title`, and `Origin` while forwarding your own `Authorization` header untouched. No API key is stored on the server.

Create a `GEMINI_API_KEY` in [Google AI Studio](https://aistudio.google.com/), then configure two places in Readest:

### 1. Custom Translator (Unlocks AI Translation + X-Ray + Context Dictionary)

With `SELF_HOSTED=true`, both **X-Ray** and **Context Dictionary** reuse your configured OpenAI-compatible custom translator.

1. Go to **Settings → Language / Translation → Custom Translators** → Add OpenAI-compatible provider:
   - **Base URL**: `https://read.xxvlab.com/gemini/v1`
   - **API Key**: your `GEMINI_API_KEY`
   - **Model**: `gemini-2.5-flash` (or `gemini-2.5-flash-lite`)

### 2. AI Assistant & Book RAG

1. Go to **Settings → AI**:
   - Enable **AI**
   - **Provider**: `OpenRouter (Custom)`
   - **Base URL**: `https://read.xxvlab.com/gemini/v1`
   - **API Key**: your `GEMINI_API_KEY`
   - **Model**: `gemini-2.5-flash`
   - **Embedding Model**: `gemini-embedding-001` (leave empty to disable RAG)
2. Click **Test Connection** and confirm `Connected`.

---

## Clients & Multi-Device Sync

- **Recommended: Web / PWA**: Open `https://read.xxvlab.com` on desktop, iOS Safari (Add to Home Screen), or Android Chrome (Install app). Supports offline caching and automatic sync with your backend and R2.
- **Prebuilt store desktop/mobile apps**: Official store/release binaries bake the hosted Readest Cloud endpoints at build time and do not offer a runtime server switcher. Using native binaries against this server requires building from source with `.env.tauri` pointing `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY`, `NEXT_PUBLIC_API_BASE_URL=https://read.xxvlab.com`, and `NEXT_PUBLIC_SELF_HOSTED=true`.
- **Google Drive / OneDrive**: Official prebuilt web images embed OAuth Client IDs restricted to `web.readest.com`, so they fail `redirect_uri_mismatch` on custom domains. Use the built-in Cloudflare R2 backend or WebDAV/S3 instead.

---

## Optional Settings & Monitoring

- **CJK webfont mirror (`FONT_BASE_URL`)**: Readest's default font CDN sends CORS headers only for `readest.com`. Mirror `https://storage.readest.com/public/font/dist/` to a CORS-enabled path and set `FONT_BASE_URL=https://read.xxvlab.com/fonts` in `.env` if needed.
- **OPDS private network allowlist**: Set `READEST_TRUSTED_PRIVATE_HOSTS=calibre.lan,192.168.1.20` in `.env` to let the OPDS proxy reach trusted LAN feeds.
- **SMTP email verification**: Uncomment `SMTP_*` variables and set `ENABLE_EMAIL_AUTOCONFIRM=false` in `.env`.
- **Gatus snippet for `ops-standby`**:

```yaml
  - <<: *defaults
    name: readest
    group: main
    url: "https://read.xxvlab.com/runtime-config.js"
    conditions:
      - "[STATUS] == 200"
      - "[CERTIFICATE_EXPIRATION] > 336h"
```

Plus `name: main-readest` under `external-endpoints` (for `backup_main-readest`).

---

## Backup, Restore & Upgrades

- **Backup**: [`backup-hook.sh`](backup-hook.sh) dumps the `auth`, `public`, and `readest_meta` schemas as `supabase_admin` and validates the gzip archive (`micro` and `b2` targets, 7d / 4w / 6m retention). Book binaries live in Cloudflare R2.
- **Verify backup**: `ops backup readest` and `ops restore-test readest`.
- **Restore**: `ops restore readest` ([`restore-hook.sh`](restore-hook.sh) starts `db`, drops `storage, readest_meta, public, auth`, recreates `public` with Supabase default privileges, and restores atomically).
- **Upgrades**:
  1. Sync any new SQL files from the target release's `docker/volumes/db/migrations/` into `volumes/db/migrations/`.
  2. Bump the pinned `ghcr.io/readest/readest:<version>` tag in [`compose.yaml`](compose.yaml).
  3. Run `scripts/sync.sh xxvlab-a1`.
  4. On the server:

     ```bash
     ops up readest
     cd /opt/ops/apps/readest && docker compose --env-file /srv/apps/readest/.env exec -T db sh /docker-entrypoint-initdb.d/zz-readest-migrations.sh
     ```
