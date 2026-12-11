# Readest

[English](README.md)

自建电子书阅读与全平台同步服务（Readest `v0.12.26` + 自建 Supabase + Cloudflare R2），入口域名 `https://read.xxvlab.com`。

## 架构与已解锁功能

### 服务清单

| 服务 | 镜像 | 网络 | CPU / 内存 | 职责 |
|---|---|---|---|---|
| `client` | `ghcr.io/readest/readest:0.12.26` | `app-readest`, `internal` | `0.25` / `1024m` | Next.js 前端与服务端 API |
| `kong` | `kong:2.8.1` | `app-readest`, `internal` | `0.10` / `384m` | 无状态 Supabase 内部网关（`/auth/v1/*`, `/rest/v1/*`） |
| `db` | `supabase/postgres:15.8.1.085` | `internal` | `0.20` / `768m` | PostgreSQL 数据库（含 Supabase 扩展与 Readest 迁移） |
| `auth` | `supabase/gotrue:v2.185.0` | `internal` | `0.05` / `128m` | 账号认证与 JWT 签发 |
| `rest` | `postgrest/postgrest:v14.3` | `internal` | `0.05` / `128m` | PostgreSQL REST API |

- **对象存储**：使用 **Cloudflare R2**（`OBJECT_STORAGE_TYPE=r2`），浏览器通过服务端签发的 Presigned URL 直传/直下书籍文件，不经过服务器中转流量，也不占用主服务器本地磁盘与备份空间。
- **单源反代（`site.caddy`）**：前端、`/auth/v1/*`、`/rest/v1/*` 与 `/gemini/v1/*` 全部收敛在 `https://read.xxvlab.com`，避免跨域请求。

### 已解锁的高级功能

- **`SELF_HOSTED=true`**：自动解锁全部付费功能（无论是否登录），包括第三方云同步（WebDAV / S3）、无限同步设备数、离线朗读 TTS 缓存、Audiobookshelf 离线下载、Anki 导出/同步、Nearby BookDrop 设备配对、Send to Readest、自定义 LLM 翻译器与自定义 TTS。
- **存储与翻译配额**：
  - `STORAGE_FIXED_QUOTA` 默认设置为 `8589934592`（`8 GiB`，控制在 Cloudflare R2 的 10 GB 免费额度安全线内），可在 `/srv/apps/readest/.env` 中覆盖。
  - `TRANSLATION_FIXED_QUOTA` 默认设置为 `10000000`（`1000 万字符/日`），可在 `/srv/apps/readest/.env` 中覆盖。
- **Gemini AI 全功能**：通过入口 Caddy 提供的无密钥同源透传 `/gemini/v1/*` 接入你自己的 Gemini API Key，解锁 **AI 翻译、X-Ray 实体分析、Context Dictionary 上下文词典、AI 助手对话与全书 RAG 向量检索**。

---

## 部署前准备

### 1. DNS 解析

在域名 DNS 控制台为 `read.xxvlab.com` 添加一条指向主服务器公网 IP 的 `A` 记录，并等待解析生效。务必在首次执行 `ops up readest` 之前完成，否则 Caddy 申请 Let's Encrypt 证书会因验证失败而触发限流。

### 2. 配置 Cloudflare R2 存储桶、CORS 与防扣费检查清单

1. 登录 Cloudflare Dashboard → **R2 Object Storage** → 创建一个私有存储桶（例如 `readest-files`），**存储类保持 `Standard`**（⚠️ 切勿选 Infrequent Access，IA 存储类没有免费额度）。
2. 进入 **Manage R2 API Tokens** → 创建一张具备 **Object Read & Write** 权限（仅限该桶）的 API Token，记录：
   - `Account ID`（`R2_ACCOUNT_ID`）
   - `Bucket Name`（`R2_BUCKET_NAME`）
   - `Access Key ID`（`R2_ACCESS_KEY_ID`）
   - `Secret Access Key`（`R2_SECRET_ACCESS_KEY`）
3. 在该存储桶的 **Settings → CORS Policy** 中添加如下规则（浏览器端直传/下载书籍必需）：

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

> 若后续同时从桌面端本地调试或扩展导入，可在 `AllowedOrigins` 中按需补充对应来源。

4. **R2 零费用安全检查清单**（R2 免费额度为 10 GB 存储、100 万次 Class A 写入、1000 万次 Class B 读取、出口流量免费，但**没有官方硬停机上限**）：
   - **不公开访问**：切勿开启 Public Access、`r2.dev` 子域或公开自定义域名，保持纯私有桶，避免爬虫刷出 Class B 请求。
   - **清理未完成分片**：在桶的 **Settings → Object lifecycle rules** 中添加规则——**7 天后自动中止未完成的分片上传（Abort incomplete multipart uploads）**，防止大文件上传中断残留占用空间。
   - **应用层 8 GiB 硬熔断 + 关闭注册**：保持默认的 `STORAGE_FIXED_QUOTA=8589934592`（8 GiB），并在注册完自己的账号后立即设置 `DISABLE_SIGNUP=true`。
   - **设置 \$1.00 预算告警**：在 Cloudflare Dashboard → **Manage Account → Billing → Billable Usage / Spend Management → Create budget alert** 创建阈值 `$1.00` 的邮件告警；如出现意外扣费可第一时间吊销 R2 API Token 止损。

---

## 生成密钥与 `.env`

在主服务器（`xxvlab-a1`）上创建 `/srv/apps/readest/.env`（权限 `600`）：

```bash
install -d -m 700 /srv/apps/readest
```

### 1. 生成数据库密码与 JWT 密钥

```bash
POSTGRES_PASSWORD=$(openssl rand -hex 32)
JWT_SECRET=$(openssl rand -hex 32)
```

### 2. 签发 `ANON_KEY` 与 `SERVICE_ROLE_KEY`

直接在服务器终端用 Python3 基于上面的 `JWT_SECRET` 签发标准 HS256 JWT（有效期 10 年，不依赖任何第三方网页）：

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

### 3. 写入 `/srv/apps/readest/.env`

将上面生成的 4 个值与 Cloudflare R2 凭据写入 `/srv/apps/readest/.env`：

```bash
cat <<'EOF' > /srv/apps/readest/.env
POSTGRES_PASSWORD=<填入上面生成的 POSTGRES_PASSWORD>
JWT_SECRET=<填入上面生成的 JWT_SECRET>
ANON_KEY=<填入上面生成的 ANON_KEY>
SERVICE_ROLE_KEY=<填入上面生成的 SERVICE_ROLE_KEY>

R2_ACCOUNT_ID=<Cloudflare Account ID>
R2_BUCKET_NAME=<R2 桶名，例如 readest-files>
R2_ACCESS_KEY_ID=<R2 Access Key ID>
R2_SECRET_ACCESS_KEY=<R2 Secret Access Key>

# 可选：个人账号注册完成后改为 true 关闭公开注册
# DISABLE_SIGNUP=true
# 可选：自定义配额（默认 8 GiB / 1000 万字符）
# STORAGE_FIXED_QUOTA=8589934592
# TRANSLATION_FIXED_QUOTA=10000000
EOF
chmod 600 /srv/apps/readest/.env
```

> 说明：[`apps/readest/.env.example`](.env.example) 中所有**未注释**的键都是 `ops up readest` 强制检查的必填项；可选覆写项在 `.env.example` 中保持注释状态，并在 [`compose.yaml`](compose.yaml) 中提供默认值。

---

## 首次同步、启动与关闭公开注册

1. 在本地 Git Bash 同步配置到主服务器（会自动运行 `ops lint`）：

   ```bash
   scripts/sync.sh xxvlab-a1
   ```

2. 登录主服务器启动服务：

   ```bash
   ops up readest
   ops status
   ```

   确认 `readest` 状态为 `5/5`。

3. 验证核心接口：

   ```bash
   curl -fsS https://read.xxvlab.com/runtime-config.js
   curl -fsS https://read.xxvlab.com/auth/v1/health
   ```

   `runtime-config.js` 应包含 `"selfHosted":true`、`"objectStorageType":"r2"`、`"storageFixedQuota":8589934592`。

4. 打开 `https://read.xxvlab.com` 注册并登录你自己的账号（默认 `ENABLE_EMAIL_AUTOCONFIRM=true`，无需配置 SMTP 即可直接注册生效）。

5. **强烈建议：注册完成后立即关闭公开注册**，防止陌生人注册并消耗你的 Cloudflare R2 额度：

   ```bash
   echo 'DISABLE_SIGNUP=true' >> /srv/apps/readest/.env
   ops up readest
   ```

### 管理员代建账号 / 邀请新用户（关闭公开注册后）

Readest 原生注册表单不含邀请码输入框，因此关闭公开注册（`DISABLE_SIGNUP=true`）后，可通过内网 GoTrue Admin API 由管理员统一开号或发送邀请：

1. **直接创建已激活账号（无需 SMTP）**：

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
   ' "friend@example.com" "临时初始密码"
   ```

2. **发送一次性邮件邀请链接（需在 `.env` 配置好 `SMTP_*`）**：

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

> **多用户 R2 配额提示**：`STORAGE_FIXED_QUOTA` 是**按每个用户单独计算**的。如果多个用户共享同一个 10 GB 免费 R2 存储桶，请按人数下调 `/srv/apps/readest/.env` 中的单人配额（例如 2 人共享时设为 `STORAGE_FIXED_QUOTA=4294967296`，即每人 4 GiB）。

---

## AI 功能配置（Gemini API Key）

### 为什么提供 `/gemini/v1/*` 透传代理？

- Readest 的 **AI 翻译、X-Ray、Context Dictionary（上下文词典）** 使用 `openaiCompatible.ts`，原本即可直接请求 Google Gemini 的 OpenAI 兼容端点。
- 但 Readest Web 端的 **AI 助手 / 笔记 RAG 对话**（`OpenRouterProvider.ts`）在浏览器 `fetch` 时硬编码附带了 `HTTP-Referer` 与 `X-Title` 请求头，会导致 Google `generativelanguage.googleapis.com` 在 CORS `OPTIONS` 预检阶段返回 `403 Forbidden`。
- 因此 [`site.caddy`](site.caddy) 在入口 Caddy 上提供了一个**无密钥同源透传**路由 `https://read.xxvlab.com/gemini/v1/*` → `https://generativelanguage.googleapis.com/v1beta/openai/*`：它只剥离 `HTTP-Referer`、`X-Title`、`Origin`，原样透传你自己的 `Authorization: Bearer <GEMINI_API_KEY>`。代理本身不保存任何密钥，因此没有公开盗刷风险。

前往 [Google AI Studio](https://aistudio.google.com/) 申请你的 `GEMINI_API_KEY`，然后在 Readest 网页端按下面两步配置：

### 1. 配置自定义翻译器（同时解锁 AI 翻译 + X-Ray + 上下文词典）

当 `SELF_HOSTED=true` 时，Readest 的 **X-Ray 实体提取**与 **Context Dictionary 上下文词典**会自动调用你设置的自定义 LLM 翻译器。

1. 打开 Readest **设置 → 翻译（或语言） → 自定义翻译器** → 添加服务（OpenAI 兼容）：
   - **Base URL**：`https://read.xxvlab.com/gemini/v1`
   - **API Key**：你的 `GEMINI_API_KEY`
   - **Model**：推荐 `gemini-2.5-flash`（追求极速/低成本可选 `gemini-2.5-flash-lite`）
2. 开启后，划词翻译、X-Ray 与上下文词典均可直接使用 Gemini。

### 2. 配置 AI 助手与全书 RAG 对话

1. 打开 Readest **设置 → AI**：
   - 开启 **Enable AI**
   - **Provider**：选择 `OpenRouter (Custom)`（它支持任意 OpenAI 兼容端点）
   - **Base URL**：`https://read.xxvlab.com/gemini/v1`（Web 端必须使用此同源地址以绕过 CORS 拦截）
   - **API Key**：你的 `GEMINI_API_KEY`
   - **Model**：`gemini-2.5-flash`
   - **Embedding Model**：`gemini-embedding-001`（用于全书语义索引与 RAG 检索；不需要 RAG 时可留空）
2. 点击 **Test Connection**，显示 `Connected` 即表示全部 AI 功能已打通。

---

## 多端客户端与同步说明

- **推荐方式：Web / PWA（开箱即用）**
  - 在电脑浏览器、iOS Safari（分享 → 添加到主屏幕）、Android Chrome（安装应用）中打开 `https://read.xxvlab.com` 登录同一账号即可使用。Web 端支持 PWA 离线缓存与 IndexedDB 本地存储，书籍与阅读进度/笔记自动与自建后端及 R2 同步。
- **官方商店桌面 / 手机原生 App 的限制**
  - Readest 官方 Releases / App Store / Google Play 分发的桌面和移动客户端在编译期固定了官方服务端地址，目前不支持在设置页切换自建服务器。若必须使用原生桌面/Android 客户端连此后端，需拉取 `readest/readest` 源码并在 `.env.tauri` 中写入 `NEXT_PUBLIC_SUPABASE_URL`、`NEXT_PUBLIC_SUPABASE_ANON_KEY`、`NEXT_PUBLIC_API_BASE_URL=https://read.xxvlab.com` 与 `NEXT_PUBLIC_SELF_HOSTED=true` 后自行编译打包。
- **关于第三方云同步（Google Drive / OneDrive / WebDAV / S3）**
  - 虽已通过 `SELF_HOSTED=true` 解除付费锁定，但官方预构建镜像内置的 Google Drive / OneDrive OAuth Client ID 仅允许 `web.readest.com` 回调。在自建 Web 域名下推荐使用内置的 **Cloudflare R2（已自动生效）** 或 **WebDAV / S3** 同步。

---

## 可选配置

### CJK 字体自建镜像（`FONT_BASE_URL`）

Readest 官方 CDN 仅对 `readest.com` 返回字体跨域头。如果需要在自定义域名加载 Readest 的 CJK WebFont，可将 `https://storage.readest.com/public/font/dist/` 镜像到同源或允许 CORS 的静态目录，并在 `.env` 中设置：

```env
FONT_BASE_URL=https://read.xxvlab.com/fonts
```

留空时仍可正常使用系统字体与 Google Fonts。

### OPDS 局域网/私网白名单

Web OPDS 代理默认禁止访问内网与回环地址。如需抓取内网书库（如 Calibre/Kavita），在 `.env` 中配置精确主机名/IP 列表（不含协议与端口）：

```env
READEST_TRUSTED_PRIVATE_HOSTS=calibre.lan,192.168.1.20
```

### SMTP 邮件验证（可选）

如果希望开启注册邮箱验证或找回密码邮件，在 `.env` 中取消注释并填写 `SMTP_HOST`、`SMTP_PORT`、`SMTP_USER`、`SMTP_PASS`、`SMTP_ADMIN_EMAIL`，并将 `ENABLE_EMAIL_AUTOCONFIRM=false`。

### 备用机 Gatus 监控参考片段

如需在 `ops-standby` 的 Gatus 中接入监控，可参考添加：

```yaml
  - <<: *defaults
    name: readest
    group: main
    url: "https://read.xxvlab.com/runtime-config.js"
    conditions:
      - "[STATUS] == 200"
      - "[CERTIFICATE_EXPIRATION] > 336h"
```

外部心跳 `external-endpoints` 下添加 `name: main-readest`（对应 `backup_main-readest`）。

---

## 备份、恢复测试与升级

### 备份与恢复

- **备份内容**：[`backup-hook.sh`](backup-hook.sh) 使用 `pg_dump` 导出 `auth`、`public`、`readest_meta` 三个业务 schema 并压缩校验，由 `ops backup` 连同 `/srv/apps/readest/.env` 一起备份到 `micro` 与 `b2`（保留 7 天 / 4 周 / 6 月）。电子书本体保存在 Cloudflare R2 中。
- **恢复演练**：定期执行以验证备份可用：

  ```bash
  ops backup readest
  ops restore-test readest
  ```

- **真实恢复**：

  ```bash
  ops restore readest
  ```

  [`restore-hook.sh`](restore-hook.sh) 会在停止应用后仅启动 `db`，清理旧的 `storage` / `readest_meta` / `public` / `auth` schema 并在单事务内原子导入备份，随后由 `ops` 拉起全部服务并做健康检查。

### 版本升级

1. 核对目标版本的 `docker/volumes/db/migrations/*.sql`，把新增的迁移 SQL 同步到本目录的 `volumes/db/migrations/`；
2. 更新 [`compose.yaml`](compose.yaml) 中的 `ghcr.io/readest/readest:<version>` 标签（切勿使用 `:latest`）；
3. 本地执行 `scripts/sync.sh xxvlab-a1`；
4. 在主服务器拉起新版本并执行增量数据库迁移（迁移脚本使用 `readest_meta.migrations` 幂等记录，已执行过的会自动跳过）：

   ```bash
   ops up readest
   cd /opt/ops/apps/readest && docker compose --env-file /srv/apps/readest/.env exec -T db sh /docker-entrypoint-initdb.d/zz-readest-migrations.sh
   ```
