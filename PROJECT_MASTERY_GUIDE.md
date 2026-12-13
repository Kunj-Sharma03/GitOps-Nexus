# GitOps Nexus — Complete Project Mastery Guide

---

## 1. 30-Second Elevator Pitch & System Blueprint

### What It Does
**GitOps Nexus** is a self-hosted, cloud-native developer platform (a lightweight alternative to GitHub Codespaces + GitHub Actions) that lets developers browse GitHub repositories, edit and commit code directly from the browser via Monaco Editor, trigger isolated Docker-based CI/CD pipelines with live log streaming, and launch disposable Kubernetes (K3s) terminal sandboxes—all deployed reproducibly onto a single AWS EC2 host (`t3.small`) via Terraform and paired with a Backstage Internal Developer Portal (IDP).

**Core problem solved:** Eliminates local environment setup ("works on my machine"), avoids costly per-minute managed cloud IDE/CI billing, enforces per-repo RBAC for small teams, and prevents runaway sandbox compute costs via pod resource limits and automated TTL garbage collection.

---

### Tech Stack & Why (Verified from Manifests & Configs)

| Layer | Technology & Version | Exact Role in This Codebase |
| :--- | :--- | :--- |
| **Frontend SPA** | React `19.2`, TypeScript `5.9`, Vite `7.2`, Tailwind CSS `4.1`, React Router `7.9` | Static SPA hosted on **Vercel** ([frontend/vercel.json](./frontend/vercel.json)); manages JWT auth, repo explorer, editor, CI console, and sandbox dashboard. |
| **Browser IDE & Terminal** | `@monaco-editor/react` `4.7`, `@xterm/xterm` `5.5` (+ `addon-fit`, `addon-web-links`), `socket.io-client` `4.8` | VS Code-grade editing with conflict-aware commits, real-time CI log tailing, and bi-directional PTY terminal streaming. `three` `0.181` powers WebGL shader backgrounds (`LiquidEther`, `ColorBends`). |
| **API Server** | Node.js `20-alpine`, Express `5.1`, TypeScript `5.9`, Socket.IO `4.8`, Zod `4.1` | Stateless REST API + WebSocket gateway handling auth, RBAC, GitHub proxying, in-memory read caching, job enqueueing, and PTY exec proxying. |
| **Auth & Security** | `jsonwebtoken` `9.0`, `bcrypt` `6.0`, GitHub OAuth 2.0 | Local email/password auth + GitHub OAuth 2.0 login; issues 7-day JWTs and stores GitHub OAuth access tokens to commit/clone on behalf of users. |
| **GitHub Integration** | `@octokit/rest` `22.0`, `simple-git` `3.30` | Octokit handles remote file trees, file reads, commits, diffs, and commit history with exponential-backoff retries; `simple-git` clones repos in the Worker for CI/Docker sandboxes. |
| **Database & ORM** | PostgreSQL (Supabase), Prisma `6.19` | Stores `User`, `Repo`, `RepoCollaborator`, `Job`, `Session`, `SshKey`, and `RefreshToken`. API uses Session Pooler/Direct (`:5432`); Worker uses PgBouncer Transaction Pooler (`:6543`). |
| **Queue & Pub/Sub** | Redis `7-alpine` (AOF enabled), `ioredis` `5.8`, `bullmq` `5.65` | Decouples heavy CI/sandbox operations (`ci-jobs`, `repo-jobs`) from the Express API event loop and streams live container `stdout`/`stderr` via Redis Pub/Sub channel `job-logs`. |
| **Execution Runtimes** | K3s (`@kubernetes/client-node` `1.4`) & Docker Engine (`dockerode` `4.0` + `docker-cli`) | **Production sandboxes:** ephemeral K3s Pods (`node:20-alpine` + `alpine/git` init container) in namespace `gitops-sandboxes`. **CI jobs & fallback sandboxes:** host Docker daemon via mounted `/var/run/docker.sock`. |
| **Artifacts & Alerts** | `archiver` `7.0`, `nodemailer` `7.0` (Brevo SMTP) | Zips `/dist` build outputs on CI exit code `0` and emails job completion alerts with attached log files. |
| **Reverse Proxy & TLS** | Nginx `alpine`, Certbot (`certbot/certbot`) | Terminates TLS 1.2/1.3 (Let's Encrypt) for `kunjdevaws.duckdns.org`, proxies `/api` and `/health`, and upgrades `/socket.io` WebSockets with a 24h read timeout. |
| **IaC & IDP** | Terraform `>= 1.5` (AWS provider `~> 5.0`), Spotify Backstage | Terraform provisions VPC SG, EC2 (`t3.small`, Ubuntu 24.04, encrypted gp3 EBS, EIP) and cloud-init (2GB swap, Docker, UFW, K3s + RBAC). Backstage provides a Service Catalog & Software Template scaffolder. |

---

### ASCII Architecture Diagram (Actual Runtime Data Flow)

```text
                       [ Developer Browser ]
                     React 19 + Monaco + xterm.js
                         (Hosted on Vercel)
                          /               \
            HTTPS (REST) /                 \ WSS (/socket.io & /terminal)
                        v                   v
        +--------------------------------------------------+
        |         AWS EC2 t3.small (Ubuntu 24.04)          |
        |         2GB RAM + 2GB EBS Swap (Cloud-Init)      |
        |                                                  |
        |   [ Nginx :80/:443 ] <--- [ Certbot (12h loop) ] |
        |          |                                       |
        |          v (http://api:3000)                     |
        |   +------------------------------------------+   |
        |   |         API Server (Express + IO)        |   |
        |   |  • In-Memory TTL Cache (Map in RAM)      |---+---+---> GitHub REST & OAuth
        |   |  • JWT Auth + RBAC + Zod Validation      |   |   |     (api.github.com)
        |   |  • RedisSub ('job-logs') -> Socket Rooms |   |   |
        |   |  • /terminal NS -> K8s Exec / Dockerode  |   |   |
        |   +----+------------+------------------+-----+   |   |
        |        |            |                  |         |   |
        |   BullMQ Enqueue    | SQL (:5432)      | Exec    |   |
        |        v            v                  |         |   |
        |   +---------+   [ Supabase Postgres ]  |         |   |
        |   | Redis 7 |        ^                 |         |   |
        |   |  (AOF)  |        | SQL (:6543      |         |   |
        |   +----+----+        | PgBouncer)      |         |   |
        |        |             |                 |         |   |
        |   BullMQ Pop / Pub   |                 |         |   |
        |        v             |                 |         |   |
        |   +------------------------------------+     +---+------------------+
        |   |    Worker Process (BullMQ + Cron)  |     |  Backstage IDP :7007 |
        |   |  • ci-run -> docker run + zip      |     |  (Catalog/Scaffolder)|
        |   |  • session-start/stop -> K3s/Docker|     +----------------------+
        |   |  • 5-min sessionCleanup interval   |
        |   |  • Brevo SMTP Notifications        |---> Brevo SMTP (port 587)
        |   +--------+------------------+--------+
        |            |                  |
        |   /var/run/docker.sock   172.17.0.1:6443 (kubeconfig)
        |            v                  v
        |   [ Host Docker ]    [ K3s Control Plane ]
        |   • CI containers    • Namespace: gitops-sandboxes
        |     (node:18-alpine) • ResourceQuota (20 pods, 8 CPU, 8Gi)
        |   • Fallback sandbox • Sandbox Pods (init: alpine/git,
        |     containers         main: node:20-alpine, 2h deadline)
        +--------------------------------------------------+
```

### Architectural Decisions (Why X Over Y?)

| Decision | Chosen Approach | Standard Alternative | Why This Fits GitOps Nexus (Codebase Mechanics) |
| :--- | :--- | :--- | :--- |
| **Container Orchestration** | **K3s** (`--disable traefik --disable local-storage`) on single EC2 | Amazon **EKS** / Full Multi-Node Kubernetes | K3s cuts control-plane RAM overhead to ~400–600 MB on a single `t3.small` (2 vCPU / 2 GB RAM + 2 GB EBS swap) and avoids EKS's \$73/mo control-plane fee + multi-node cost (\$150+/mo), while preserving standard K8s APIs (`@kubernetes/client-node`, `V1Pod`, `ResourceQuota`, `LimitRange`, `Role`/`RoleBinding`). |
| **Async Job Execution** | **BullMQ + Redis** (`ci-jobs` queue) | Synchronous HTTP execution inside Express | `POST /api/repos/:id/jobs` and `POST /api/sessions` persist `QUEUED`/`STARTING` rows and return `201` immediately, keeping the Express event loop non-blocking and avoiding Nginx `proxy_read_timeout 300s` timeouts during multi-minute `git clone`, Docker builds, or Pod startups—while adding Redis-backed lock-expiry crash recovery. |
| **Real-Time CI Log Streaming** | **Redis Pub/Sub** (`job-logs`) + **Socket.IO Rooms** | Polling PostgreSQL (`SELECT` every 1–3s) | `worker/src/ciWorker.ts` publishes every `stdout`/`stderr` chunk directly to Redis `'job-logs'` and `api/src/index.ts` pushes to `io.to('job:' + jobId)` in sub-millisecond hops instead of hammering Supabase Postgres with high-frequency `INSERT`/`SELECT` polling during burst CI output. |
| **Primary Database** | **PostgreSQL** (Supabase `:5432` Direct + `:6543` PgBouncer) | **MongoDB** (Document Store) | Enforces strict relational integrity across `User`, `Repo`, `RepoCollaborator`, and `Job` (`onDelete: Cascade`, `@@unique([repoId, userId])`, `@@unique([userId, name])`), supports atomic multi-table ownership transfer inside `prisma.$transaction` (`api/src/routes/collaborators.ts`), and splits stateful API queries (`:5432`) from bursty worker traffic (`:6543?pgbouncer=true`). |
| **Developer Portal (IDP)** | **Spotify Backstage** (`:7007`) + **Custom React SPA** | Custom IDP from scratch (or Backstage-only UI) | Delegates standardized `catalog-info.yaml` discovery, TechDocs, PG Search, and golden-path scaffolding (`backstage/templates/gitops-service-template/template.yaml` generating `.gitops.yml`) to Backstage, while keeping latency-sensitive interactive UX (Monaco Web IDE, `xterm.js` PTY terminal, live CI console) in a lean React 19 + Vite SPA on Vercel. |

---

## 2. Folder-by-Folder & File-by-File Breakdown ("What Does What")

### Layer A: Entry Points & HTTP/WebSocket Routing

* **[api/src/index.ts](./api/src/index.ts)** — Bootstraps the Express HTTP server, attaches Socket.IO (log streaming + terminal handler), bridges Redis Pub/Sub to WebSocket rooms, and mounts all REST routers.
  * **Key Logic:** Creates `httpServer` + `io` (`cors: origin '*'`), subscribes `redisSub` to `'job-logs'` and relays `{ jobId, line }` to `io.to('job:' + jobId)`. Handles `join-job`/`leave-job` on the default namespace, calls `setupTerminalHandler(io)`, mounts `/api/auth`, `/api/repos` (both `repoRoutes` and `collaboratorRoutes`), `/api/jobs`, `/api/sessions`, `/api/debug`, plus `/health`, `/api/health` (`SELECT 1`), `/api/echo`, `/api/users/count`, and 404/500 handlers.
  * **Connections:** Calls all route modules, `setupTerminalHandler`, `prisma`, `ioredis`. Entry point for `gitops-api` container.

* **[api/src/routes/auth.ts](./api/src/routes/auth.ts)** — Handles local email/password registration/login, GitHub OAuth 2.0 login/account-linking, current-user lookup, and refresh token rotation.
  * **Key Endpoints:** `POST /signup` (hashes password, creates user, returns 7d JWT), `POST /login` (verifies bcrypt hash), `GET /me` (JWT-protected profile), `GET /github` (redirects to GitHub OAuth with `user:email repo` scope), `GET /github/callback` (exchanges `code` for GitHub `access_token`, fetches `/user` & `/user/emails`, upserts/links user + stores `githubAccessToken`, creates a 30d `RefreshToken` row, redirects to `${FRONTEND_URL}?token=${jwtToken}`), `POST /refresh` (validates and rotates DB `RefreshToken`, returns new JWT + refresh token).
  * **Connections:** Mounted at `/api/auth`. Depends on `prisma`, `lib/auth.ts`, `middleware/auth.ts`, `@octokit/rest`.

* **[api/src/routes/repos.ts](./api/src/routes/repos.ts)** — Core GitOps REST router for repository CRUD, GitHub browsing, file commits/reverts, cache management, and CI job creation/listing.
  * **Key Endpoints:** All routes gated by `router.use(authMiddleware)`. `POST /` (registers repo + invalidates cache), `GET /` (lists owned + collaborated repos via `getUserAccessibleRepos`), `GET /:id`, `GET /:id/branches`, `GET /:id/commits`, `GET /cache/stats`, `GET /:id/files` (recursive blob tree), `GET /:id/file-content` (returns `{ content, sha, path }` or auto-falls back to README), `GET /:id/diff`, `POST /:id/commit` (WRITE+, 200KB cap, supports `dryRun` & `parentSha` optimistic locking with `409` conflict handling, invalidates repo cache), `POST /:id/revert` (WRITE+, defaults `dryRun: true`), `POST /:id/refresh-cache`, `POST /:id/jobs` (WRITE+, creates `Job` row + enqueues `'ci-run'` on `ciQueue`), `GET /:id/jobs` (last 50 jobs), `DELETE /:id` (OWNER only).
  * **Connections:** Mounted at `/api/repos`. Depends on `prisma`, `lib/git.ts`, `lib/cache.ts`, `lib/queue.ts`, `lib/rbac.ts`.

* **[api/src/routes/collaborators.ts](./api/src/routes/collaborators.ts)** — Manages per-repository team access (listing, adding, role updates, removal, and atomic ownership transfer).
  * **Key Endpoints:** `GET /:id/collaborators` (VIEWER+), `POST /:id/collaborators` (uses `requireAdmin`), `PATCH /:id/collaborators/:userId` (uses `requireAdmin`, blocks self-modification unless OWNER), `DELETE /:id/collaborators/:userId` (allows self-removal or ADMIN+, blocks removing owner), `POST /:id/transfer` (uses `requireOwner`, executes `prisma.$transaction` swapping owner and demoting old owner to ADMIN).
  * **Connections:** Mounted at `/api/repos` in `api/src/index.ts`. Depends on `prisma`, `middleware/auth.ts`, `middleware/rbac.ts`, `lib/rbac.ts`.

* **[api/src/routes/jobs.ts](./api/src/routes/jobs.ts)** — Serves CI job status, persisted log files, and downloadable artifact zips.
  * **Key Endpoints:** Gated by `authMiddleware`. `GET /:id` (returns DB `Job`), `GET /:id/logs` (reads `job.logsPath` synchronously from local disk and splits lines), `GET /:id/artifacts` (streams `job.artifactsPath` via `res.download`).
  * **Connections:** Mounted at `/api/jobs`. Depends on `prisma`, Node `fs`.

* **[api/src/routes/sessions.ts](./api/src/routes/sessions.ts)** — Manages ephemeral sandbox lifecycle (list, create, inspect, terminate).
  * **Key Endpoints:** `GET /` (lists user's `STARTING`/`RUNNING` sessions), `POST /` (validates `{ repoId?, ttlMinutes: 5..120 (default 30) }` via Zod, enforces max 3 active sessions per user, inserts `Session` with `status: 'STARTING'`, enqueues `'session-start'` on `ciQueue`), `GET /:id` (owner check), `DELETE /:id` (owner check, marks `STOPPED`, enqueues `'session-stop'` on `ciQueue`).
  * **Connections:** Mounted at `/api/sessions`. Depends on `prisma`, `zod`, `lib/queue.ts`.

* **[api/src/routes/debug.ts](./api/src/routes/debug.ts)** — Dev-only helper endpoint (`POST /api/debug/set-token`) blocked when `NODE_ENV === 'production'` to manually inject a user's `githubAccessToken` for local smoke tests.

* **[worker/src/index.ts](./worker/src/index.ts)** — Entry point for the background worker process; initializes BullMQ workers for `repo-jobs` and `ci-jobs` plus a 5-minute session cleanup loop.
  * **Key Components:** Shared `IORedis` connection with exponential retry; `worker` listening to `'repo-jobs'` (`populateRepoMetadata`); `ciWorker` listening to `'ci-jobs'` dispatching `'ci-run'` -> `processCiJob`, `'session-start'` -> `sessionStart`, `'session-stop'` -> `sessionStop`; `runCleanup()` called on boot and every `300000ms` (5 min) with failure-log suppression after 3 consecutive DB errors.
  * **Connections:** Invokes `ciWorker.ts`, `jobs/populateRepoMetadata.ts`, `jobs/sessionStart.ts`, `jobs/sessionStop.ts`, `jobs/sessionCleanup.ts`.

---

### Layer B: Middleware, Auth & RBAC

* **[api/src/middleware/auth.ts](./api/src/middleware/auth.ts)** — Express JWT authentication guard.
  * **Key Function:** `authMiddleware(req, res, next)` extracts `Authorization: Bearer <token>`, verifies it via `verifyToken()`, attaches `req.userId` and `req.userEmail`, or returns `401`.
  * **Connections:** Used by all protected route files; calls `lib/auth.ts`.

* **[api/src/lib/auth.ts](./api/src/lib/auth.ts)** — Low-level password hashing and JWT signing/verification utilities.
  * **Key Functions:** `hashPassword(password)` (bcrypt 10 rounds), `comparePassword(password, hash)`, `generateToken({ userId, email })` (signs JWT with 7-day expiry using `process.env.JWT_SECRET || 'fallback-secret'`), `verifyToken(token)`.
  * **Connections:** Called by `routes/auth.ts` and `middleware/auth.ts`.

* **[api/src/lib/rbac.ts](./api/src/lib/rbac.ts)** — Repository Role-Based Access Control engine defining the 4-tier numeric hierarchy (`OWNER: 100 > ADMIN: 75 > WRITE: 50 > VIEWER: 25`).
  * **Key Functions:** `hasPermission(userRole, requiredRole)`, `getUserRepoRole(userId, repoId)` (checks `repo.userId` first for implicit `OWNER`, else queries `RepoCollaborator`), `canUserPerformAction()`, `getUserAccessibleRepos(userId)` (merges owned + collaborated repos with `role` and `isOwner`), `addCollaborator()`, `updateCollaboratorRole()` (blocks assigning `OWNER`), `removeCollaborator()`, `getRepoCollaborators(repoId)`.
  * **Connections:** Called directly by `routes/repos.ts`, `routes/collaborators.ts`, and `middleware/rbac.ts`. Depends on `prisma`.

* **[api/src/middleware/rbac.ts](./api/src/middleware/rbac.ts)** — Express middleware factory wrapping `lib/rbac.ts`.
  * **Key Functions:** `requireRepoAccess(requiredRole)` (extracts `userId` from `(req as any).user?.id` — *notable mismatch with `authMiddleware` which sets `req.userId`* — resolves role, attaches `req.repoRole`), convenience exports `requireViewer`, `requireWriter`, `requireAdmin`, `requireOwner`, `requirePermission`.
  * **Connections:** Imported by `routes/collaborators.ts`.

---

### Layer C: Business Logic & Background Services

* **[api/src/lib/git.ts](./api/src/lib/git.ts)** — GitHub REST/Git abstraction layer with retries, timeouts, branch fallbacks, and caching.
  * **Key Functions:** `withRetries(fn, attempts=3, delay=500, timeoutMs=7000)` (`Promise.race` hard timeout + exponential backoff, skips retry on 4xx); `parseGitHubUrl(gitUrl)` (handles HTTPS, SSH `git@`, trailing `.git`); `getBranches()` (120s cache); `getFileTree()` (fetches branch -> commit tree SHA -> recursive blob tree, falls back to repo default branch, 120s cache); `readFile()` (60s cache, base64 decode); `readFileWithMeta()` (uncached `{ content, sha }` for conflict detection); `findReadme()` (multi-tier lookup: root candidates -> common dirs `docs/.github/packages` -> recursive tree fallback); `compareCommits()`, `listCommits()`, `createOrUpdateFile()` (uses user's OAuth token if present, fetches SHA if omitted for last-write-wins or enforces `parentSha` optimistic lock); `getFileAtRef()`; `cloneRepoTemporary()` & `cleanupTempRepo()`.
  * **Connections:** Called by `routes/repos.ts`. Depends on `@octokit/rest`, `simple-git`, `lib/cache.ts`.

* **[api/src/lib/cache.ts](./api/src/lib/cache.ts)** — In-process, TTL-based key-value memory cache (`Map<string, { value, expiresAt }>`) with hit/miss telemetry and prefix invalidation.
  * **Key Functions:** `cacheGet`, `cacheSet(key, value, ttlMs=60000)`, `cacheGetOrMiss`, `cacheDel`, `cacheClear`, `cacheDelPrefix(prefix)`, `invalidateRepoCache(owner, repo)` (purges `tree:`, `file:`, `readme:` prefixes), `getCacheStats`.
  * **Connections:** Called by `lib/git.ts` and `routes/repos.ts`.

* **[api/src/lib/queue.ts](./api/src/lib/queue.ts)** — Instantiates shared BullMQ producer queues (`repoQueue` for `'repo-jobs'` and `ciQueue` for `'ci-jobs'`) over a single `IORedis` connection.
  * **Connections:** Called by `routes/repos.ts` and `routes/sessions.ts`.

* **[api/src/lib/terminal.ts](./api/src/lib/terminal.ts)** — Real-time Socket.IO `/terminal` namespace controller bridging browser `xterm.js` sessions to K3s Pod exec or Docker container exec PTYs.
  * **Key Function:** `setupTerminalHandler(io)` — authenticates handshake via `jwt.verify(token, process.env.JWT_SECRET!)`, verifies session ownership and `RUNNING` state in Prisma on `'start'`, then:
    * If `SANDBOX_RUNTIME === 'kubernetes'`: creates `PassThrough` stdin/stdout/stderr streams and runs `k8sExec.exec(k8sNamespace, podName, 'sandbox', ['/bin/sh'], ..., tty=true)`.
    * Else (Docker): attaches via `docker.getContainer(id).exec({ Cmd: ['/bin/sh'], Tty: true })` and resizes PTY.
    * Stores live handles in `activeSessions` Map (`${socket.id}:${sessionId}`), forwards `'input'` -> `streamIn.write()`, handles `'resize'` (Docker only), and closes streams on `'disconnect'`.
  * **Connections:** Initialized by `api/src/index.ts`. Depends on `@kubernetes/client-node`, `dockerode`, `prisma`, `jsonwebtoken`.

* **[worker/src/ciWorker.ts](./worker/src/ciWorker.ts)** — Executes queued CI/CD build jobs in isolated Docker containers (or simulated mode if `DOCKER_ENABLED !== 'true'`), streams logs to disk and Redis Pub/Sub, archives `/dist` artifacts, and triggers email notifications.
  * **Key Function:** `processCiJob({ jobId, repoId, command, branch }, onLog?)` — marks `Job` as `RUNNING`, fetches user's `githubAccessToken` to construct an authenticated HTTPS clone URL, clones into `workspaces/${jobId}` and checks out `branch`, runs `spawn('docker', ['run', '--rm', '-v', ..., 'node:18-alpine', 'sh', '-c', command], { shell: true })`, publishes every `stdout`/`stderr` chunk to Redis `'job-logs'` and writes to `logs/${jobId}.log`, zips `dist/` via `archiver` into `artifacts/${jobId}.zip` on exit `0`, deletes `workDir`, updates `Job` (`SUCCESS`/`FAILED`, `exitCode`, `logsPath`, `artifactsPath`), and calls `sendJobNotification()`.
  * **Connections:** Invoked by `worker/src/index.ts`. Depends on `simple-git`, `child_process`, `ioredis`, `archiver`, `worker/src/prisma.ts`, `services/notifications.ts`.

* **[worker/src/services/k8sProvider.ts](./worker/src/services/k8sProvider.ts)** — Kubernetes Pod lifecycle manager for ephemeral sandboxes using `@kubernetes/client-node`.
  * **Key Class (`KubernetesSandboxProvider`):**
    * `startPodSession({ sessionId, userId, repoGitUrl, defaultBranch })`: deletes any colliding pod (`gracePeriodSeconds: 0`), constructs a `V1Pod` (`restartPolicy: 'Never'`, `activeDeadlineSeconds: 7200`, `emptyDir` workspace at `/app`), optionally attaches an `alpine/git:latest` init container (`git clone --branch <branch> --depth 1 ... || git clone ...`, limits `300m/256Mi`), creates the `node:20-alpine` main container (`sleep 3600` loop, limits `500m/512Mi`, `allowPrivilegeEscalation: false`), and polls `readNamespacedPodStatus` every `1.5s` up to `45s` until `phase === 'Running'`.
    * `stopPodSession(sessionId)`: force-deletes `sandbox-<sanitizedSessionId>`.
    * `cleanupExpiredPods(activeSessionIds)`: lists all pods labeled `app.kubernetes.io/name=gitops-sandbox` and deletes any whose `gitops.session.id` label is not in `activeSessionIds`.
  * **Connections:** Called by `jobs/sessionStart.ts`, `jobs/sessionStop.ts`, `jobs/sessionCleanup.ts`.

* **[worker/src/jobs/sessionStart.ts](./worker/src/jobs/sessionStart.ts)** — Provisions a sandbox environment for a `STARTING` session using either K3s (`k8sProvider.startPodSession`) or Docker (`dockerode` with `gitops-sandbox:latest`, 512MB RAM, 0.5 CPU, `CapDrop: ['ALL']`, `no-new-privileges`, non-root `node` user) and transitions DB status to `RUNNING` (or `STOPPED` on failure).
  * **Connections:** Called by `worker/src/index.ts`. Depends on `k8sProvider`, `dockerode`, `simple-git`, `worker/src/prisma.ts`.

* **[worker/src/jobs/sessionStop.ts](./worker/src/jobs/sessionStop.ts)** — Tears down a sandbox Pod (K8s mode) or stops/removes the Docker container + deletes `workspaces/session-${sessionId}` (Docker mode).
  * **Connections:** Called by `worker/src/index.ts`. Depends on `k8sProvider`, `dockerode`, `fs-extra`.

* **[worker/src/jobs/sessionCleanup.ts](./worker/src/jobs/sessionCleanup.ts)** — Periodic garbage collector that queries `STARTING`/`RUNNING` sessions with `expiresAt < now`, terminates their K3s pods or Docker containers, marks them `EXPIRED`, and calls `k8sProvider.cleanupExpiredPods(activeSet)` in Kubernetes mode.
  * **Connections:** Scheduled every 5 min by `worker/src/index.ts`.

* **[worker/src/services/notifications.ts](./worker/src/services/notifications.ts)** — Sends HTML/text CI completion emails with attached log files via Brevo SMTP (`nodemailer`), gracefully falling back to mock logging if `BREVO_SMTP_USER`, `BREVO_SMTP_PASS`, or `EMAIL_FROM` are missing.
  * **Connections:** Called by `worker/src/ciWorker.ts`.

* **[worker/src/jobs/populateRepoMetadata.ts](./worker/src/jobs/populateRepoMetadata.ts)** — Legacy/unwired `repo-jobs` handler that fetches GitHub repo metadata via Octokit and attempts to update `defaultBranch`, `description`, `stars`, and `language` on `prisma.repo`. (Note: `description`, `stars`, `language` are not present in `schema.prisma`, and no API endpoint currently enqueues this job.)

---

### Layer D: Data & ORM Clients

* **[api/prisma/schema.prisma](./api/prisma/schema.prisma)** — Single source of truth for the PostgreSQL database schema shared by both `api` and `worker` builds (copied into `worker` during `Dockerfile` build and `deploy.sh`).
* **[api/src/lib/prisma.ts](./api/src/lib/prisma.ts)** — Singleton `PrismaClient` instance for the API server with `beforeExit` graceful disconnect.
* **[worker/src/prisma.ts](./worker/src/prisma.ts)** — Provides both a lazy singleton (`getPrisma`) and `withPrisma(operation)` which instantiates a fresh `PrismaClient` per job and disconnects it in `finally` to avoid stale/dropped PgBouncer connections.

---

### Layer E: Frontend SPA (State, Client & Views)

* **[frontend/src/App.tsx](./frontend/src/App.tsx)** — Root router: extracts `?token=` from OAuth callback URL into `localStorage.setItem('jwt', ...)` and strips the query string; renders `Landing` when logged out, or `AppProvider` + `ColorBends` + `Layout` wrapping `/dashboard`, `/editor`, `/jobs`, and `/sandboxes` when authenticated.
* **[frontend/src/lib/api.ts](./frontend/src/lib/api.ts)** — Centralized Fetch wrapper (`apiFetch`) attaching `Authorization: Bearer <jwt>` from `localStorage('jwt')`, resolving `API_BASE` (`VITE_API_URL` or `http://localhost:3000/api`) and `SOCKET_URL`, and exporting typed API helpers for repos, commits, reverts, jobs, sessions, and collaborators.
* **[frontend/src/lib/AppContext.tsx](./frontend/src/lib/AppContext.tsx)** — React Context persisted to `sessionStorage('gitops-app-state')` tracking `{ selectedRepo, selectedBranch, selectedPath }` across route transitions (`/dashboard` -> `/editor` / `/jobs`).
* **[frontend/src/lib/utils.ts](./frontend/src/lib/utils.ts)** — `buildGitHubUrl()` (normalizes any git/SSH/HTTPS URL to GitHub blob links) and `buildPermalink()`.
* **Pages:**
  * **[Landing.tsx](./frontend/src/pages/Landing.tsx)** & **[Login.tsx](./frontend/src/pages/Login.tsx)** — Marketing/entry views initiating `${API_BASE}/auth/github` OAuth redirect.
  * **[RepoBrowser.tsx](./frontend/src/pages/RepoBrowser.tsx)** — Main dashboard pairing `UnifiedExplorer` (lazy-loaded repo/folder tree + client search), `BranchSelector`, `FileViewer`, Add-Repo modal, and `CollaboratorsPanel`.
  * **[Editor.tsx](./frontend/src/pages/Editor.tsx)** — Full Web IDE wrapping `MonacoWrapper` with `Ctrl+S` save, 5s `localStorage` draft autosave & recovery, `parentSha` 409 conflict modal (with force-overwrite retry), commit history list, and 1-click file revert.
  * **[JobRunner.tsx](./frontend/src/pages/JobRunner.tsx)** — CI trigger form, 3-second polling job list with status filters, artifact download button, and live `JobLogs` viewer.
  * **[Sandboxes.tsx](./frontend/src/pages/Sandboxes.tsx)** — Sandbox card grid (5-second polling), launch modal (optional repo + 5–120m TTL), terminate confirmation, and `Terminal` modal.
* **Key Interactive Components:**
  * **[Terminal.tsx](./frontend/src/components/Terminal.tsx)** — Mounts `XTerm` + `FitAddon` + `WebLinksAddon`, connects to `${SOCKET_URL}/terminal` with `auth: { token }`, emits `start`/`input`/`resize`, renders `output`/`exit`/`error`.
  * **[JobLogs.tsx](./frontend/src/components/JobLogs.tsx)** — Hydrates historical logs via `GET /api/jobs/:id/logs`, opens a Socket.IO connection to `SOCKET_URL`, emits `join-job`, appends live `'log'` lines, and auto-scrolls.
  * **[UnifiedExplorer.tsx](./frontend/src/components/UnifiedExplorer.tsx)** — Transforms flat GitHub blob path arrays into an expandable nested folder tree with client-side search filtering.
  * **[MonacoWrapper.tsx](./frontend/src/components/MonacoWrapper.tsx)**, **[CollaboratorsPanel.tsx](./frontend/src/components/CollaboratorsPanel.tsx)**, **[Layout.tsx](./frontend/src/components/Layout.tsx)**, **[BranchSelector.tsx](./frontend/src/components/BranchSelector.tsx)**, **[FileViewer.tsx](./frontend/src/components/FileViewer.tsx)**, **[CommitPanel.tsx](./frontend/src/components/CommitPanel.tsx)**, **[DiffViewer.tsx](./frontend/src/components/DiffViewer.tsx)** — Modular UI widgets (note `CommitPanel` and `DiffViewer` are standalone reusable widgets not currently mounted in the main routes).

---

### Layer F: Infrastructure, Containers, Kubernetes, IaC & Backstage IDP

* **[docker-compose.prod.yml](./docker-compose.prod.yml)** — Orchestrates 6 production containers on bridge network `gitops-network`: `redis` (AOF), `api`, `worker`, `nginx`, `certbot`, and `backstage` (`deecodeew/gitops-backstage:latest` on `:7007`). Mounts `/var/run/docker.sock` and `/opt/gitops-nexus/k3s-docker.yaml:/root/.kube/config:ro` into both `api` and `worker`.
* **[api/Dockerfile](./api/Dockerfile)** & **[worker/Dockerfile](./worker/Dockerfile)** — Build `node:20-alpine` images with `docker-cli` (and `git` in worker), generate Prisma Client from `api/prisma/schema.prisma`, compile TypeScript, and `npm prune --production`.
* **[worker/Dockerfile.sandbox](./worker/Dockerfile.sandbox)** — Custom `node:18-alpine` image with `nano, vim, git, curl, bash, jq` running as non-root `USER node` (used when `SANDBOX_RUNTIME=docker`).
* **[nginx/nginx.conf](./nginx/nginx.conf)** & **[nginx/conf.d/api.conf](./nginx/conf.d/api.conf)** — Global HTTP tuning (gzip, security headers, `limit_req_zone` definitions) + HTTPS vhost for `kunjdevaws.duckdns.org` with HTTP->HTTPS redirect, ACME webroot, `/api` proxy (300s timeout), and `/socket.io` WebSocket upgrade proxy (86400s timeout).
* **[k8s/namespaces/gitops-sandboxes.yaml](./k8s/namespaces/gitops-sandboxes.yaml)** & **[k8s/rbac/sandbox-controller-rbac.yaml](./k8s/rbac/sandbox-controller-rbac.yaml)** — Declarative Kubernetes manifests defining namespace `gitops-sandboxes`, `ResourceQuota` (max 20 pods, 4/8 CPU req/lim, 4Gi/8Gi RAM req/lim), `LimitRange` (default `500m/512Mi`, max `2/2Gi`), and least-privilege `ServiceAccount`/`Role`/`RoleBinding` for `gitops-sandbox-controller`.
* **[terraform/environments/aws/main.tf](./terraform/environments/aws/main.tf)**, **[terraform/modules/aws-compute/main.tf](./terraform/modules/aws-compute/main.tf)**, **[user_data.sh.tpl](./terraform/environments/aws/templates/user_data.sh.tpl)** — Modular AWS IaC provisioning an Ubuntu 24.04 EC2 instance (`t3.small`, 25GB encrypted gp3 EBS), Security Group (ports 22, 80, 443), and static Elastic IP. Cloud-init creates a 2GB swapfile (`vm.swappiness=10`), installs Docker + Compose, configures UFW (including `172.17.0.0/16 -> 6443`), installs K3s (`--disable traefik --disable local-storage`), applies namespace/RBAC, and writes `/opt/gitops-nexus/k3s-docker.yaml` pointing to `172.17.0.1`.
* **[deploy/deploy.sh](./deploy/deploy.sh)** & **[deploy/setup-ssl.sh](./deploy/setup-ssl.sh)** — Bash automation to pull, build, run `docker compose up -d`, execute `prisma migrate deploy`, and provision Let's Encrypt TLS certificates.
* **[backstage/gitops-portal/app-config.production.yaml](./backstage/gitops-portal/app-config.production.yaml)** & **[backstage/templates/gitops-service-template/template.yaml](./backstage/templates/gitops-service-template/template.yaml)** — Backstage New Backend System (`packages/backend/src/index.ts`) with Catalog, Scaffolder (GitHub module), TechDocs, Search (PG), Kubernetes, and MCP Actions plugins, plus a software template (`gitops-nexus-node-service`) that scaffolds a Node/Express microservice with `.gitops.yml` and `catalog-info.yaml`.

---

## 3. End-to-End Execution Flows (The "Spine")

### Flow 0: GitHub OAuth Login & RBAC-Protected Dashboard Load

1. **OAuth Initiation (SPA -> API -> GitHub):**
   * User clicks "Login with GitHub" in `Landing.tsx` or `Login.tsx` (`window.location.href = ${API_BASE}/auth/github`).
   * `api/src/routes/auth.ts` (`GET /github`) generates an 8-byte `state` via `crypto.randomBytes(8)`, requests `user:email repo` scopes, and `302` redirects to `https://github.com/login/oauth/authorize` using `GITHUB_CLIENT_ID` and `GITHUB_OAUTH_REDIRECT`.
2. **Code Exchange & GitHub Profile Resolution:**
   * GitHub redirects back to `GET /api/auth/github/callback?code=...`.
   * `auth.ts` exchanges `code` via `POST https://github.com/login/oauth/access_token` for `accessToken`, instantiates `new Octokit({ auth: accessToken })`, and fetches `GET /user` + `GET /user/emails` (selecting the primary/verified email).
3. **User Upsert / Account Linking & Token Issuance:**
   * `auth.ts` looks up the user by `githubId`, falls back to email linking (`prisma.user.findUnique({ where: { email } })`), or creates a new `User` row—persisting `githubAccessToken` so future API commits and private CI clones act on the user's behalf.
   * It writes a 30-day `RefreshToken` row, signs a 7-day JWT via `generateToken({ userId, email })` (`api/src/lib/auth.ts`), and redirects to `${FRONTEND_URL}?token=${jwtToken}`.
4. **SPA Token Capture & Authenticated Route Mount:**
   * `frontend/src/App.tsx` reads `params.get('token')` in `useEffect`, saves `localStorage.setItem('jwt', urlToken)`, updates `token` state, cleans the URL via `window.history.replaceState({}, document.title, '/dashboard')`, and mounts `<AppProvider>` + `<Layout>` + `<RepoBrowser />`.
5. **RBAC-Protected Dashboard Load:**
   * `UnifiedExplorer.tsx` and `RepoBrowser.tsx` call `getRepos()` (`frontend/src/lib/api.ts`), sending `GET /api/repos` with `Authorization: Bearer <jwt>`.
   * `api/src/middleware/auth.ts` (`authMiddleware`) verifies the JWT via `verifyToken()` and sets `req.userId` + `req.userEmail`.
   * `api/src/routes/repos.ts` calls `getUserAccessibleRepos(req.userId!)` (`api/src/lib/rbac.ts`), merging `prisma.repo.findMany({ where: { userId } })` (`role: 'OWNER', isOwner: true`) and `prisma.repoCollaborator.findMany({ where: { userId } })` (`role: collab.role, isOwner: false`), returning `{ repos }` to populate the sidebar explorer and role badges.

---

### Flow 1: Web IDE File Edit & Conflict-Safe Commit to GitHub

1. **File Load (Uncached Metadata Read):**
   * User clicks "Edit File" in `RepoBrowser.tsx` -> navigates to `/editor` (`Editor.tsx`), which reads `selectedRepo`, `selectedBranch`, `selectedPath` from `AppContext`.
   * `Editor.tsx` calls `getFileContent(repoId, path, branch)` in `frontend/src/lib/api.ts` -> `GET /api/repos/:id/file-content?path=...&branch=...` with `Authorization: Bearer <jwt>`.
   * `api/src/routes/repos.ts` runs `authMiddleware` (sets `req.userId`), calls `getUserRepoRole(req.userId, id)` (ensures >= `VIEWER`), then calls `readFileWithMeta(repo.gitUrl, path, branch)` in `api/src/lib/git.ts`.
   * `readFileWithMeta` deliberately **bypasses** `cache.ts` and hits `octokit.repos.getContent`, base64-decoding the file and returning `{ content, sha, path }`. `Editor.tsx` stores `sha` in React state for optimistic concurrency control.
2. **Edit & Draft Persistence:**
   * Keystrokes in `MonacoWrapper` update `content` and `dirty = true`. Every 5 seconds, `Editor.tsx` saves a local draft to `localStorage['draft:<repoId>:<path>:<branch>']`.
3. **Commit Request & Optimistic Locking:**
   * User presses `Ctrl+S` -> `Editor.tsx:doSave()` calls `postCommit(repoId, path, content, message, branch, false, sha)` -> `POST /api/repos/:id/commit`.
   * `api/src/routes/repos.ts`:
     * Validates `path` & `content` type, checks `getUserRepoRole` (rejects `VIEWER` with `403`), enforces `COMMIT_MAX_BYTES` (`200KB`).
     * Loads the user's `githubAccessToken` from PostgreSQL (`prisma.user.findUnique`) so the commit is authored using the user's OAuth credentials rather than a global token.
     * Calls `createOrUpdateFile(..., token, parentSha)` in `api/src/lib/git.ts`, which base64-encodes `content` and calls `client.repos.createOrUpdateFileContents({ owner, repo, path, message, content, branch, sha: targetSha, committer })`.
4. **Conflict Handling vs. Cache Invalidation:**
   * **If GitHub returns `409` (file changed remotely since load):** `repos.ts` catches `'409'` and returns HTTP `409`. `Editor.tsx` opens `ConfirmModal` ("Overwrite anyway?"); confirming retries `postCommit` with `parentSha = undefined`, causing `createOrUpdateFile` to fetch the latest remote SHA first (last-write-wins).
   * **On success:** `repos.ts` immediately purges stale in-memory cache entries via `cacheDelPrefix` for `tree:`, `file:`, and `readme:` prefixes of `owner/repo`, and returns `{ result: { content, commit } }`. `Editor.tsx` updates local `sha`, clears `dirty`, and displays a success toast.

---

### Flow 2: Containerized CI/CD Job Execution & Real-Time Log Streaming

1. **Job Creation & Queueing (API Plane):**
   * User submits a command (e.g., `npm test`) in `JobRunner.tsx:handleCreateJob()` -> `createJob(repoId, command, branch)` -> `POST /api/repos/:id/jobs`.
   * `api/src/routes/repos.ts` verifies `authMiddleware` and `getUserRepoRole !== 'VIEWER'`, creates a `Job` row in Supabase Postgres (`status: 'QUEUED'`, `commands: [command]`), and enqueues `{ jobId, repoId, command, branch, meta }` onto BullMQ `ciQueue` (`ci-jobs`) in Redis via `api/src/lib/queue.ts`. Returns `201 { jobId }` immediately (non-blocking).
2. **Live Subscription (Frontend -> API -> Redis):**
   * `JobRunner.tsx` selects `jobId` and mounts `<JobLogs jobId={selectedJobId} />`.
   * `JobLogs.tsx` fetches any existing logs via `GET /api/jobs/:id/logs` and connects via `socket.io-client` to `SOCKET_URL`, emitting `'join-job', jobId`.
   * `api/src/index.ts` places the socket into room `job:${jobId}` (while `redisSub` continuously listens to Redis channel `'job-logs'`).
3. **Worker Execution & Pub/Sub Streaming (Worker Plane):**
   * `worker/src/index.ts` (`ciWorker`) pops `'ci-run'` from Redis and calls `processCiJob()` in `worker/src/ciWorker.ts`.
   * `processCiJob` opens a `withPrisma()` connection: updates `Job` to `RUNNING` + `startedAt`, fetches `repo` and the repo owner's `user.githubAccessToken`, and injects the token into the HTTPS URL (`https://<token>@github.com/...`).
   * Clones the repo into `worker/workspaces/${jobId}` via `simple-git` and checks out `branch`.
   * Spawns `docker run --rm -v <absWorkDir>:/app -w /app node:18-alpine sh -c <command>`.
   * Every `stdout`/`stderr` chunk triggers `log(msg)`:
     1. Appends to `worker/logs/${jobId}.log` via `WriteStream`.
     2. Publishes `JSON.stringify({ jobId, line })` to Redis channel `'job-logs'`.
   * `api/src/index.ts` receives the Redis message and calls `io.to('job:' + jobId).emit('log', line)` -> `JobLogs.tsx` appends the line in real time.
4. **Artifact Archiving, Cleanup & Notification:**
   * When the container exits with `code === 0` and `workDir/dist` exists, `ciWorker.ts` zips `dist/` (level 9 compression) into `worker/artifacts/${jobId}.zip` using `archiver`.
   * Removes `workDir`, updates `Job` in Postgres (`status: SUCCESS/FAILED`, `exitCode`, `finishedAt`, `logsPath`, `artifactsPath`), and calls `sendJobNotification()` (`worker/src/services/notifications.ts`) to email the repo owner with duration, artifact link, and attached log file.

---

### Flow 3: Ephemeral K3s Sandbox Provisioning & Interactive Web Terminal

1. **Session Creation (API -> Postgres -> BullMQ):**
   * User clicks "Launch Container" in `Sandboxes.tsx:handleCreate()` -> `createSession(repoId, ttl)` -> `POST /api/sessions`.
   * `api/src/routes/sessions.ts` validates `{ repoId?, ttlMinutes }` with Zod (`createSessionSchema`), counts the user's `STARTING`/`RUNNING` sessions in Prisma (hard cap of **3**), computes `expiresAt = now + ttlMinutes`, inserts a `Session` row (`status: 'STARTING'`), and enqueues `'session-start'` (`{ sessionId }`) onto `ciQueue`. Returns `201 { session }`.
2. **Pod Provisioning (Worker -> K3s API):**
   * `worker/src/index.ts` dispatches `'session-start'` to `worker/src/jobs/sessionStart.ts`.
   * `sessionStart` loads the session (and optional `Repo` URL/branch) via `withPrisma()`. Because `SANDBOX_RUNTIME=kubernetes` in production, it calls `k8sProvider.startPodSession()` (`worker/src/services/k8sProvider.ts`).
   * `k8sProvider` submits a `V1Pod` (`sandbox-<sessionId>`) to K3s namespace `gitops-sandboxes`:
     * `activeDeadlineSeconds: 7200` (2-hour K8s-enforced ceiling).
     * Shared `emptyDir` volume mounted at `/app`.
     * **Init container** (`alpine/git:latest`, `300m CPU / 256Mi RAM`): shallow-clones the repo (`--depth 1`) into `/app`.
     * **Main container** (`node:20-alpine`, `500m CPU / 512Mi RAM`, `allowPrivilegeEscalation: false`): runs `while true; do sleep 3600; done` so the Pod stays alive for exec attachments.
   * `k8sProvider` polls `readNamespacedPodStatus` every `1.5s` (up to `45s`) until `phase === 'Running'`, then `sessionStart.ts` updates Postgres: `status: 'RUNNING', containerId: podInfo.podName`.
3. **Interactive PTY Attachment (Browser -> Socket.IO `/terminal` -> K3s Exec):**
   * `Sandboxes.tsx` (polling `GET /api/sessions` every 5s) sees `RUNNING`, enables "Open Terminal", and mounts `<Terminal sessionId={id} />`.
   * `Terminal.tsx` initializes `xterm.js`, opens a Socket.IO connection to `${SOCKET_URL}/terminal` with `auth: { token: localStorage.getItem('jwt') }`, and emits `'start', { sessionId, cols, rows }`.
   * `api/src/lib/terminal.ts` middleware verifies the JWT, confirms `session.userId === userId` and `session.status === 'RUNNING'` in Prisma, creates Node `PassThrough` streams (`stdin`, `stdout`, `stderr`), and calls `k8sExec.exec('gitops-sandboxes', podName, 'sandbox', ['/bin/sh'], stdoutStream, stderrStream, stdinStream, true)`.
   * Bi-directional loop: browser keystrokes (`xterm.onData`) -> Socket `'input'` -> `stdinStream.write()`; Pod output -> `stdoutStream`/`stderrStream` `'data'` -> Socket `'output'` -> `xterm.write()`.
4. **Teardown & Garbage Collection:**
   * **Manual:** `DELETE /api/sessions/:id` marks `STOPPED` and enqueues `'session-stop'` -> `sessionStop.ts` -> `k8sProvider.stopPodSession()` (force deletes Pod).
   * **Automated:** Every 5 minutes, `worker/src/index.ts` runs `sessionCleanup.ts`, deleting pods for sessions past `expiresAt`, marking them `EXPIRED`, and sweeping orphaned pods via `k8sProvider.cleanupExpiredPods()`.

---

## 4. Data Models & External Dependencies

### Database Schema (`api/prisma/schema.prisma`)

```text
User (users)
 ├── 1:N ──> Repo (repos) [onDelete: Cascade]
 │            ├── 1:N ──> RepoCollaborator (repo_collaborators) [onDelete: Cascade]
 │            └── 1:N ──> Job (jobs) [onDelete: Cascade]
 ├── 1:N ──> RepoCollaborator (repo_collaborators) [onDelete: Cascade]
 ├── 1:N ──> Job (jobs) [no cascade on user delete]
 ├── 1:N ──> Session (sessions) [onDelete: Cascade]  (repoId is nullable String — NO FK to Repo!)
 ├── 1:N ──> SshKey (ssh_keys) [onDelete: Cascade]
 └── 1:N ──> RefreshToken (refresh_tokens) [onDelete: Cascade]
```

| Model (`@@map`) | Key Fields | Constraints & Indexes | Notes / Current Usage |
| :--- | :--- | :--- | :--- |
| **`User`** (`users`) | `id` (cuid), `email`, `name?`, `passwordHash?`, `githubId?`, `avatar?`, `githubAccessToken?` (`@db.Text`) | `@unique` on `email` and `githubId` | Supports both local password auth and GitHub OAuth account linking. `githubAccessToken` is stored in plaintext. |
| **`Repo`** (`repos`) | `id`, `name`, `gitUrl`, `defaultBranch` (`"main"`), `localPath?`, `userId` | `@@unique([userId, name])` | `localPath` is unused (API fetches remotely via Octokit; Worker clones ephemerally). |
| **`RepoCollaborator`** (`repo_collaborators`) | `id`, `role` (`RepoRole`: `OWNER\|ADMIN\|WRITE\|VIEWER`), `repoId`, `userId`, `invitedBy?` | `@@unique([repoId, userId])`, `@@index([userId])` | Powers RBAC alongside `Repo.userId` (owner). |
| **`Job`** (`jobs`) | `id`, `branch`, `commands` (`String[]`), `status` (`JobStatus`: `QUEUED\|RUNNING\|SUCCESS\|FAILED\|CANCELLED\|TIMEOUT`), `startedAt?`, `finishedAt?`, `logsPath?`, `artifactsPath?`, `exitCode?`, `errorMessage?`, `repoId`, `userId` | `@@index([repoId, status])`, `@@index([userId, status])` | `CANCELLED` and `TIMEOUT` statuses exist in the enum, though job cancellation/timeouts are not yet enforced in `ciWorker.ts`. |
| **`Session`** (`sessions`) | `id`, `containerId?`, `status` (`SessionStatus`: `STARTING\|RUNNING\|STOPPED\|EXPIRED`), `expiresAt`, `repoId?`, `userId` | `@@index([userId, status])` | `containerId` stores either a Docker container ID or a K3s Pod name (`sandbox-<id>`). `repoId` has no foreign key constraint. |
| **`SshKey`** (`ssh_keys`) | `id`, `name`, `publicKey`, `privateKeyEnc`, `fingerprint`, `userId` | `@@unique([userId, fingerprint])` | **Schema-only (dormant):** Planned in `DEVELOPMENT_PLAN.md` (Days 24–25) but no routes or services read/write it yet. |
| **`RefreshToken`** (`refresh_tokens`) | `id`, `token`, `userId`, `expiresAt` | `@unique` on `token` | Written during GitHub OAuth callback and rotated by `POST /api/auth/refresh`, but the frontend never receives or calls `/refresh`. |

---

### External Integrations & Critical Environment Variables

| Dependency | Critical `.env` Variables | Where Used | What Breaks If It Goes Offline / Misconfigured |
| :--- | :--- | :--- | :--- |
| **Supabase PostgreSQL** | `API_DATABASE_URL` (`:5432`, mapped to `DATABASE_URL` & `DIRECT_URL`), `WORKER_DATABASE_URL` (`:6543?pgbouncer=true`, mapped to `DATABASE_URL`) | `api/src/lib/prisma.ts`, `worker/src/prisma.ts`, `backstage` (`POSTGRES_*`) | Total outage: `/api/health` returns `503`, auth/RBAC/repo listing fail, CI jobs cannot load repo URLs or update statuses, and `sessionCleanup` enters error-suppression mode after 3 consecutive failures. |
| **Redis 7 (Local Container)** | `REDIS_URL` (default `redis://127.0.0.1:6379`; prod `redis://redis:6379`) | `api/src/index.ts`, `api/src/lib/queue.ts`, `worker/src/index.ts`, `worker/src/ciWorker.ts` | `POST /api/repos/:id/jobs` and `POST /api/sessions` fail/hang on enqueue; Worker cannot consume jobs; live CI log streaming (`job-logs` Pub/Sub) stops completely. *(Browsing/editing files still works since `cache.ts` is in-memory).* |
| **GitHub OAuth & REST API** | `GITHUB_CLIENT_ID`, `GITHUB_CLIENT_SECRET`, `GITHUB_OAUTH_REDIRECT`, optional fallback `GITHUB_TOKEN` | `api/src/routes/auth.ts`, `api/src/lib/git.ts`, `worker/src/ciWorker.ts`, `worker/src/services/k8sProvider.ts` | GitHub login breaks; uncached file trees/commits/diffs fail after 3 retries (`withRetries` 7s timeout each -> ~21s+ latency); CI/sandbox `git clone` fails. *(Cached branch/tree/file reads continue serving for 60–120s until TTL expires).* |
| **K3s Control Plane** | `SANDBOX_RUNTIME=kubernetes`, `K8S_NAMESPACE=gitops-sandboxes`, `SANDBOX_IMAGE` (default `node:20-alpine`), kubeconfig at `/opt/gitops-nexus/k3s-docker.yaml` | `api/src/lib/terminal.ts`, `worker/src/services/k8sProvider.ts`, `worker/src/jobs/session*.ts` | Sandbox creation fails (transitions DB status to `STOPPED`), interactive terminals fail with `"Kubernetes Pod Exec failed"`, and expired pod cleanup fails. *(CI jobs are unaffected because they use Docker directly).* |
| **Host Docker Daemon** | `DOCKER_ENABLED="true"`, `/var/run/docker.sock` bind mount | `worker/src/ciWorker.ts`, `worker/src/jobs/session*.ts` (Docker mode), `api/src/lib/terminal.ts` (Docker mode) | All CI jobs fail to spawn build containers (unless `DOCKER_ENABLED` is unset, which falls back to 2-second simulated progress logs). |
| **Auth & Frontend Routing** | `JWT_SECRET`, `FRONTEND_URL`, `VITE_API_URL` (Vercel build env) | `api/src/lib/auth.ts`, `api/src/lib/terminal.ts`, `api/src/routes/auth.ts`, `frontend/src/lib/api.ts` | Missing `JWT_SECRET` triggers `'fallback-secret'` in HTTP auth while `/terminal` WebSocket auth throws (`process.env.JWT_SECRET!` is `undefined`). Wrong `FRONTEND_URL` breaks OAuth redirect; wrong `VITE_API_URL` points the browser at `localhost:3000`. |
| **Brevo SMTP (Optional)** | **Code expects:** `BREVO_SMTP_USER`, `BREVO_SMTP_PASS`, `EMAIL_FROM` <br>**Compose passes:** `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASS`, `SMTP_FROM` | `worker/src/services/notifications.ts`, `docker-compose.prod.yml` | Non-fatal: `notifications.ts` detects missing `BREVO_SMTP_*` vars and silently logs `[Mock] Would send ... notification` without failing CI jobs. |
| **Nginx + Let's Encrypt (Certbot)** | Domain hardcoded as `kunjdevaws.duckdns.org` in `nginx/conf.d/api.conf` | `nginx/conf.d/api.conf`, `docker-compose.prod.yml` | If TLS certs expire or fail to issue, HTTPS requests and WSS upgrades from the Vercel frontend fail with SSL/mixed-content errors. |
| **Backstage IDP** | `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_HOST`, `POSTGRES_PORT`, `GITHUB_TOKEN` | `docker-compose.prod.yml`, `backstage/gitops-portal/app-config*.yaml` | Independent of core GitOps Nexus API/Worker—if Backstage goes down, the Web IDE, CI runner, and K3s sandboxes remain completely operational, and only service catalog/scaffolding on `:7007` is unavailable. |

---

## Resume Metrics & Benchmark Defense

Use this table to back every quantitative claim on your resume with the exact code path and runtime mechanism that produces it:

| Resume Claim / Benchmark | Code Mechanism & Exact Files | How to Defend It in an Interview |
| :--- | :--- | :--- |
| **Sub-4s K3s Sandbox Cold Starts (`45s -> <4s`) & Zero Idle Waste** | [worker/src/services/k8sProvider.ts](./worker/src/services/k8sProvider.ts), [worker/src/jobs/sessionStart.ts](./worker/src/jobs/sessionStart.ts), [worker/src/jobs/sessionCleanup.ts](./worker/src/jobs/sessionCleanup.ts), [k8s/namespaces/gitops-sandboxes.yaml](./k8s/namespaces/gitops-sandboxes.yaml) | Instead of booting full VMs (30–60s), `startPodSession` schedules lightweight pods using pre-cached `alpine/git:latest` (`git clone --depth 1` shallow init container) and `node:20-alpine` (`sleep 3600` loop) with `1.5s` `readNamespacedPodStatus` polling (45s timeout). Idle leakage is capped by `activeDeadlineSeconds: 7200`, `LimitRange` (`500m CPU / 512Mi RAM`), manual `DELETE /api/sessions/:id` (`sessionStop.ts`), and the 5-minute `sessionCleanup` sweep. |
| **Real-Time CI/CD Log Streaming (`<50ms`–`<100ms` push vs. 3–5s DB polling) & Non-Blocking API** | [api/src/routes/repos.ts](./api/src/routes/repos.ts), [api/src/lib/queue.ts](./api/src/lib/queue.ts), [worker/src/ciWorker.ts](./worker/src/ciWorker.ts), [api/src/index.ts](./api/src/index.ts), [frontend/src/components/JobLogs.tsx](./frontend/src/components/JobLogs.tsx) | `POST /api/repos/:id/jobs` inserts a `QUEUED` DB record, enqueues to BullMQ `ciQueue`, and returns `201` immediately. `ciWorker.ts` streams every `proc.stdout`/`proc.stderr` chunk directly into Redis Pub/Sub channel `'job-logs'`, which `api/src/index.ts` relays to room `job:${jobId}` over Socket.IO—eliminating database polling overhead during burst builds. |
| **Fast Web IDE Browsing (`~700ms -> <15ms` cached reads) & Conflict-Safe GitOps Commits** | [api/src/lib/cache.ts](./api/src/lib/cache.ts), [api/src/lib/git.ts](./api/src/lib/git.ts), [api/src/routes/repos.ts](./api/src/routes/repos.ts#L280-L291), [frontend/src/pages/Editor.tsx](./frontend/src/pages/Editor.tsx#L99-L118) | `git.ts` caches `getBranches` (120s), `getFileTree` (120s), and `findReadme` (60s) in RAM via `cache.ts`, avoiding ~700ms Octokit REST roundtrips while `POST /:id/commit` and `POST /:id/revert` immediately purge stale entries via `cacheDelPrefix()`. `readFileWithMeta()` bypasses cache to return the latest blob `sha`, passed as `parentSha` to `createOrUpdateFile()` for GitHub `409` optimistic locking + a `200KB` `COMMIT_MAX_BYTES` guard. *(Note: `readFile()` only caches on the 404 fallback path—see Gotcha #4.)* |
| **`<90s` Automated IaC Provisioning & `~$15/mo` Single-EC2 Hosting (~80% Cost Savings)** | [terraform/environments/aws/main.tf](./terraform/environments/aws/main.tf), [terraform/modules/aws-compute/main.tf](./terraform/modules/aws-compute/main.tf), [user_data.sh.tpl](./terraform/environments/aws/templates/user_data.sh.tpl), [docker-compose.prod.yml](./docker-compose.prod.yml) | Terraform declaratively provisions Security Group, encrypted `gp3` EBS, `t3.small`, and EIP in one apply. `user_data.sh.tpl` disables K3s `traefik` and `local-storage` (`--disable traefik --disable local-storage`) to trim memory and creates a `2GB` EBS swapfile (`vm.swappiness=10`, `vfs_cache_pressure=50`). Offloading Postgres to Supabase (`:5432` API / `:6543?pgbouncer=true` Worker), using a pre-built Backstage image (`deecodeew/gitops-backstage:latest`), and hosting the React SPA on Vercel keeps the stack stable on a ~$15/mo host vs. $100+/mo multi-node clusters. |

---

## 5. Realistic Leading Questions & Trade-Off Defense

> **Interview Rule: Do not volunteer unpatched bugs unprompted. Present the working architecture first; only discuss current flaws and hardening upgrades when asked about limitations, edge cases, or multi-tenant production scaling.**

*Live Codebase Audit Status: Verified against current working tree (`api/src/middleware/rbac.ts`, `frontend/src/pages/JobRunner.tsx`, `api/src/lib/git.ts`, `worker/src/ciWorker.ts`) — **0 items currently `[FIXED]`**; all listed items remain open in the codebase.*

### Q1: Walk me through what happens if a malicious user runs a CI command like `echo hi; cat /root/.kube/config` or an infinite fork bomb in your CI runner.
* **What they are really testing:** Whether you recognize **host-level command injection**, **missing container cgroup/network/timeout isolation** in `ciWorker.ts` (compared to your K3s sandboxes), and **Docker-out-of-Docker bind-mount path pitfalls**.
* **How to answer:**
  * **What works today:** CI jobs run in the decoupled BullMQ worker (`worker/src/ciWorker.ts`) rather than the API process, using `--rm` ephemeral `node:18-alpine` containers so the build container is deleted on exit.
  * **Current flaws / trade-offs:** In `worker/src/ciWorker.ts` (lines 60–70), `dockerArgs` are passed to `spawn('docker', dockerArgs, { shell: true })` with `command` interpolated directly inside `sh -c`. Because `shell: true` invokes `/bin/sh -c` **on the worker container itself**, an unescaped shell metacharacter or quote in `command` breaks out of the `docker run` argument list and executes directly inside `gitops-worker`—where `/root/.kube/config` (mounted read-only at `/opt/gitops-nexus/k3s-docker.yaml`) and `/var/run/docker.sock` live. Furthermore, unlike `sessionStart.ts` (which sets `Memory`, `NanoCpus`, `CapDrop: ['ALL']`, `no-new-privileges`, `User: 'node'`) and `k8sProvider.ts` (which sets `activeDeadlineSeconds: 7200`, CPU/memory limits), `ciWorker.ts` passes **zero** `--memory`, `--cpus`, `--pids-limit`, `--network`, `--user`, or execution timeout flags, so a fork bomb or `while(1)` inside the CI container can starve the `t3.small` host. Additionally, `-v ${absWorkDir}:/app` resolves inside the `gitops-worker` container (`/app/workspaces/${jobId}`), which is a named Docker volume (`worker_workspaces`)—when passed to the host Docker daemon via `/var/run/docker.sock`, the host Docker daemon looks for `/app/workspaces/${jobId}` on the **EC2 host filesystem** rather than inside `worker`'s container mount namespace.
  * **Production upgrade:** Set `shell: false` (or pass `Cmd: ['/bin/sh', '-c', command]` via `dockerode` so `command` is never parsed by the worker's shell), enforce `--memory=512m --cpus=0.5 --pids-limit=64 --cap-drop=ALL --security-opt=no-new-privileges --user=node` plus a hard `AbortController`/timeout (`JobStatus.TIMEOUT`), or better yet, run CI pipelines as Kubernetes `Job` resources in `gitops-sandboxes` (matching `k8sProvider.ts`) using `initContainers` + `emptyDir` so `/var/run/docker.sock` doesn't need to be mounted at all.

---

### Q2: How do you enforce `ADMIN` and `OWNER` permissions on collaborator management routes—have you actually tested adding a collaborator end-to-end?
* **What they are really testing:** Whether you noticed the subtle **request-property mismatch** between `authMiddleware` and `rbacMiddleware` (`req.userId` vs. `req.user.id`).
* **How to answer:**
  * **What works today:** `api/src/lib/rbac.ts` implements a clean 4-level RBAC hierarchy (`OWNER: 100 > ADMIN: 75 > WRITE: 50 > VIEWER: 25`), and `api/src/routes/repos.ts` enforces it directly on every route by calling `getUserRepoRole(req.userId!, req.params.id)`. Likewise, `GET` and `DELETE` in `api/src/routes/collaborators.ts` call `getUserRepoRole((req as any).userId, repoId)` directly and work properly.
  * **Current flaw:** `api/src/middleware/auth.ts` attaches `req.userId` and `req.userEmail` onto `AuthRequest`, **not** `req.user`. However, `api/src/middleware/rbac.ts` (`requireRepoAccess`, line 25) reads `const userId = (req as any).user?.id`. Because `routes/collaborators.ts` wires `requireAdmin` on `POST /:id/collaborators` and `PATCH /:id/collaborators/:userId`, and `requireOwner` on `POST /:id/transfer`, `userId` evaluates to `undefined` and those three endpoints immediately return `401 { error: 'Authentication required' }` before ever reaching the handler.
  * **Production upgrade:** Change line 25 of `api/src/middleware/rbac.ts` to `const userId = (req as AuthRequest).userId` (or standardize on `req.user = { id, email }` inside `authMiddleware`), refactor `repos.ts` to use `requireViewer`/`requireWriter`/`requireOwner` declaratively instead of repeating `getUserRepoRole` boilerplate, and add Supertest integration tests verifying all 4 roles across every endpoint.

---

### Q3: Your architecture claims the API and Worker can scale independently across multiple servers. What actually breaks the moment I spin up 2 API replicas and move the Worker to another EC2 instance?
* **What they are really testing:** Whether you recognize **in-memory state**, **local filesystem coupling**, and **single-node WebSocket state** hiding behind your queue/Pub-Sub decoupling.
* **How to answer:**
  * **What works today:** Job queueing (`bullmq` over Redis) and live log streaming (`job-logs` Redis Pub/Sub) are genuinely decoupled over the network, and `Postgres` is hosted externally on Supabase—so the worker doesn't need to be co-located with the API for job dispatch or live logs.
  * **What breaks on multi-node / multi-replica scale-out:**
    1. **Split-brain & unbounded cache (`api/src/lib/cache.ts`):** The cache is a process-local `Map` with no max-size eviction. When a user commits on API Replica A, `cacheDelPrefix()` only clears Replica A's memory; Replica B continues serving stale file trees/READMEs for up to 120 seconds.
    2. **Local disk coupling for CI logs & artifacts (`worker/src/ciWorker.ts` vs. `api/src/routes/jobs.ts`):** The worker writes logs to `worker/logs/${jobId}.log` and zips to `worker/artifacts/${jobId}.zip` on its local filesystem, and `api/src/routes/jobs.ts` calls `fs.existsSync`/`fs.readFileSync`/`res.download` on those exact paths. Even on a single host in `docker-compose.prod.yml`, `worker_logs` is only mounted on `worker` (not `api`), and `worker/artifacts` isn't in a shared volume at all—so `GET /api/jobs/:id/logs` and `/artifacts` break across containers/hosts.
    3. **WebSocket rooms & TTY state (`api/src/index.ts`, `api/src/lib/terminal.ts`):** Socket.IO has no `@socket.io/redis-adapter`, and `terminal.ts` stores active PTY streams in a local `activeSessions` Map, meaning socket connections and `join-job` rooms must hit the exact same API replica (and `/terminal` still needs sticky sessions or a dedicated PTY gateway).
  * **Production upgrade:** Replace `cache.ts`'s `Map` with Redis (`SET EX` + `SCAN`/versioned repo keys) with `allkeys-lru` eviction; stream completed CI logs and upload artifact `.zip`s to S3/R2 (storing object keys in `Job.logsPath` / `Job.artifactsPath` and returning presigned URLs); attach `@socket.io/redis-adapter` to `io`; and route `/terminal` through sticky load balancing or a stateful K8s-exec proxy service.

---

### Q4: If I have a valid account on GitOps Nexus and guess or intercept another team's `jobId`, can I watch their live build logs or download their compiled build artifacts?
* **What they are really testing:** **Broken Object Level Authorization (IDOR)** on `/api/jobs` and **unauthenticated WebSocket rooms** in `api/src/index.ts`.
* **How to answer:**
  * **What works today:** `/api/repos` routes carefully enforce `getUserRepoRole`, `/api/sessions/:id` checks `session.userId === req.userId`, and the `/terminal` Socket.IO namespace (`api/src/lib/terminal.ts`) verifies both the JWT in `terminalNs.use()` and `session.userId === userId` before attaching a PTY.
  * **Current flaws:**
    1. **IDOR on REST (`api/src/routes/jobs.ts`):** `GET /api/jobs/:id`, `GET /api/jobs/:id/logs`, and `GET /api/jobs/:id/artifacts` apply `authMiddleware` (confirming the caller is *logged in*), but **never** check `getUserRepoRole(req.userId!, job.repoId)`. Any authenticated user with a `jobId` (even though `cuid()` is hard to guess, it's still an authorization bypass) can read another team's job metadata, logs, and build artifacts.
    2. **Unauthenticated WebSocket log room (`api/src/index.ts`, lines 24–62):** Unlike `/terminal`, the default Socket.IO namespace has **no JWT middleware** and `cors: { origin: '*' }`. Any unauthenticated client can connect and emit `socket.emit('join-job', jobId)` to receive live `stdout`/`stderr` streams (which may leak cloned repo details or env output).
  * **Production upgrade:** In `api/src/routes/jobs.ts`, query `job` and require `await getUserRepoRole(req.userId!, job.repoId)` (`VIEWER`+) before returning data. On the default Socket.IO namespace in `api/src/index.ts`, add JWT handshake middleware (matching `terminal.ts`), validate `getUserRepoRole` inside the `join-job` handler before calling `socket.join`, and restrict Socket.IO + Express CORS to `process.env.FRONTEND_URL`.

---

### Q5: You wrote a nice least-privilege Kubernetes Role in `k8s/rbac/sandbox-controller-rbac.yaml`. Is your API/Worker actually authenticating as that ServiceAccount in production?
* **What they are really testing:** Whether you know the difference between **writing** an RBAC manifest and **wiring** the kubeconfig to actually use it—and the host-takeover blast radius of your current Docker/K8s mounts.
* **How to answer:**
  * **What works today:** `k8s/namespaces/gitops-sandboxes.yaml` and `k8s/rbac/sandbox-controller-rbac.yaml` accurately model least-privilege boundaries: isolating sandboxes in `gitops-sandboxes`, bounding cluster blast radius via `ResourceQuota` (20 pods, 8 CPU, 8Gi RAM) + `LimitRange`, and scoping `gitops-sandbox-manager` strictly to `pods`, `pods/log`, `pods/exec`, `pods/status`, and `events` within that namespace.
  * **Current flaw:** In `terraform/environments/aws/templates/user_data.sh.tpl` (lines 115–170), cloud-init creates that `ServiceAccount` and `RoleBinding`, **but then copies K3s's full cluster-admin kubeconfig** (`/etc/rancher/k3s/k3s.yaml`) to `/opt/gitops-nexus/k3s-docker.yaml` with `chmod 644` (world-readable!) and mounts it into both `api` and `worker`. Combined with mounting `/var/run/docker.sock` on both `api` and `worker`, both containers currently run with cluster-admin K3s authority and host-root-equivalent Docker privileges.
  * **Production upgrade:** Generate a bound ServiceAccount token (`kubectl create token gitops-sandbox-controller -n gitops-sandboxes` or a dedicated non-expiring/rotated kubeconfig for that SA) inside `user_data.sh.tpl` with `chmod 600` (owned by the container UID) instead of copying `k3s.yaml`, or deploy `api` and `worker` directly as Pods inside K3s using `serviceAccountName: gitops-sandbox-controller`. At the same time, remove `/var/run/docker.sock` from `api` (if K3s is the runtime) and migrate CI builds to K8s Jobs so `worker` doesn't need the Docker socket either.

---

### Q6: Walk me through your GitHub OAuth flow from security principles—how do you prevent login CSRF, token leakage, and database compromise exposing users' private GitHub repos?
* **What they are really testing:** Real-world OAuth 2.0 security hygiene in `api/src/routes/auth.ts` and `frontend/src/App.tsx`.
* **How to answer:**
  * **What works today:** OAuth tokens are exchanged server-side (`POST https://github.com/login/oauth/access_token`) so `GITHUB_CLIENT_SECRET` never reaches the browser, `user:email` + `repo` scopes allow per-user attributed commits (`repos.ts` line 269), and passwords for local accounts are hashed with `bcrypt` (`SALT_ROUNDS = 10`).
  * **Current flaws / trade-offs:**
    1. **Unverified OAuth `state` (`api/src/routes/auth.ts`, line 93):** `GET /github` generates a random 8-byte `state`, **but `GET /github/callback` ignores `req.query.state`** (even noted in a `// NOTE:` comment on line 98), leaving the login flow exposed to OAuth login CSRF.
    2. **JWT in URL query string & `localStorage`:** Callback redirects to `${FRONTEND_URL}?token=${jwtToken}` (`auth.ts` line 182), exposing the 7-day JWT in browser history, Nginx access logs, and `Referer` headers; `App.tsx` then persists it in `localStorage('jwt')`, which is readable by any XSS payload.
    3. **Unused `RefreshToken` (`auth.ts` lines 172–176, 189–212):** A 30-day `RefreshToken` is created in Postgres on OAuth login, but it is **never sent** to the frontend (and local `/login` doesn't create one), so `POST /api/auth/refresh` is dead code from the UI's perspective.
    4. **Plaintext `githubAccessToken` at rest:** Stored raw in `users.githubAccessToken` with `repo` scope—a DB breach or SQL leak compromises every user's private GitHub repositories.
  * **Production upgrade:** Store a cryptographic `state` + PKCE `code_verifier` in a signed `HttpOnly; SameSite=Lax` cookie and verify both on callback; issue a short-lived one-time exchange code in the redirect (or set `HttpOnly; Secure; SameSite=None` cookies directly for JWT + refresh token); encrypt `githubAccessToken` at rest using AES-256-GCM with a key from AWS KMS/Secrets Manager; or migrate to a **GitHub App** with short-lived, repo-scoped installation tokens.

---

### Q7: What happens under concurrent requests to `POST /api/sessions`, and what happens if your 5-minute K8s cleanup runs right as a user starts a new sandbox?
* **What they are really testing:** Classic **TOCTOU (Time-of-Check to Time-of-Use) quota race** and **background-sweeper race condition** in `sessions.ts` and `sessionCleanup.ts`.
* **How to answer:**
  * **What works today:** `api/src/routes/sessions.ts` caps active sessions at `3` and validates TTLs (`5..120` mins) via Zod, while `worker/src/jobs/sessionCleanup.ts` performs two-phase cleanup—expiring DB sessions and sweeping orphaned K3s pods via `k8sProvider.cleanupExpiredPods(activeSet)`.
  * **Current concurrency & cleanup bugs:**
    1. **Quota bypass race (`api/src/routes/sessions.ts`, lines 48–68):** `prisma.session.count()` and `prisma.session.create()` run as two separate queries without a transaction or lock. Three parallel requests fired when a user has 2 sessions all read `activeCount === 2` and all insert, bypassing the 3-session cap.
    2. **Premature deletion of initializing Pods (`worker/src/jobs/sessionCleanup.ts`, lines 31–50):** When building `activeSet` to pass to `cleanupExpiredPods`, it queries `where: { status: 'RUNNING' }`—**omitting `'STARTING'`**. If the 5-minute cron fires during the window where `sessionStart.ts` has created the Pod in K3s and is polling for `Running` (before updating Postgres to `RUNNING`), the sweeper treats that brand-new Pod as an orphan and force-deletes it mid-boot!
    3. **Early-return skips orphan sweep (line 21):** `if (expiredSessions.length === 0) return;` exits *before* reaching `k8sProvider.cleanupExpiredPods(activeSet)`. If a worker crashed mid-`sessionStart` (leaving a Pod running while the DB says `STOPPED` or `STARTING` without expiring yet), that orphan Pod won't be swept until some *unrelated* session happens to expire.
  * **Production upgrade:** Wrap the `count + create` in a `prisma.$transaction` using a per-user PostgreSQL advisory lock (`SELECT pg_advisory_xact_lock(hashtext($userId))`). In `sessionCleanup.ts`, query `status: { in: ['STARTING', 'RUNNING'] }` for `activeSet`, check `pod.metadata.creationTimestamp` for a 2-minute grace window before deleting orphans, and run `cleanupExpiredPods` unconditionally regardless of `expiredSessions.length`.

---

### Q8: Why does `worker/src/prisma.ts` wrap operations in `withPrisma()` creating a new `PrismaClient` every time, and what are the performance and scaling trade-offs?
* **What they are really testing:** Whether you understand **Prisma connection pools**, **Supabase PgBouncer transaction pooling (`:6543`)**, and the cost of per-invocation client instantiation.
* **How to answer:**
  * **Why it was written that way:** Supabase's transaction pooler (PgBouncer on port `6543` with `?pgbouncer=true`) drops idle server connections and doesn't support long-lived prepared statements across transactions. Earlier during development, long-lived connections in the worker dropped intermittently (evidenced by the `consecutiveDbFailures` suppression logic in `worker/src/index.ts`), so `withPrisma()` in `worker/src/prisma.ts` (lines 21–30) was added to instantiate a fresh `new PrismaClient()` per call and `$disconnect()` in `finally`.
  * **Trade-off / limitation:** Every `new PrismaClient()` spawns a new Prisma Query Engine connection pool and TCP/TLS handshake to Supabase. In `worker/src/ciWorker.ts`, `withPrisma` is called **twice** per CI job (once at start, once at finish)—under high job throughput on a `t3.small`, spinning up and tearing down clients on every job adds hundreds of milliseconds of latency, memory churn, and risks hitting Supabase's `max_client_conn` during bursts. Furthermore, Backstage in `docker-compose.prod.yml` connects to the same Supabase pooler on `:5432` with `NODE_ENV: development`.
  * **Production upgrade:** Replace `withPrisma()`'s per-call instantiation with the module-level `getPrisma()` singleton already exported in `worker/src/prisma.ts`, tune the connection string with `connection_limit=5&pool_timeout=10&pgbouncer=true` (Prisma disables prepared statements automatically when `pgbouncer=true`), and wrap queries with lightweight retry-on-`P1017`/`P2024` instead of recreating the client.

---

### Q9: Can a developer launch a K3s sandbox for a private GitHub repo, run `vim`, and are they prevented from scanning AWS IMDS (`169.254.169.254`) or internal services?
* **What they are really testing:** Deep operational knowledge of your K3s sandbox runtime (`sessionStart.ts`, `k8sProvider.ts`, `gitops-sandboxes.yaml`, `terminal.ts`, and EC2 metadata security).
* **How to answer:**
  * **What works today:** `k8sProvider.ts` cleanly separates repo cloning (`alpine/git:latest` init container with `--depth 1`) from the interactive runtime (`node:20-alpine`), enforces `allowPrivilegeEscalation: false`, caps pod lifetime at `activeDeadlineSeconds: 7200`, and caps CPU/RAM via `LimitRange` + `ResourceQuota`.
  * **Three concrete gaps in the current implementation:**
    1. **Private repo auth missing in K3s sandboxes:** Unlike `ciWorker.ts` (which injects `user.githubAccessToken` into the HTTPS clone URL), `worker/src/jobs/sessionStart.ts` (lines 40–56) passes raw `repo.gitUrl` straight to `k8sProvider.startPodSession()`, so cloning a private GitHub repo inside the `git-clone` init container fails with authentication errors.
    2. **No `NetworkPolicy` & no IMDSv2 enforcement:** `k8s/namespaces/gitops-sandboxes.yaml` defines `ResourceQuota` and `LimitRange` but **no Kubernetes `NetworkPolicy`**, and `terraform/modules/aws-compute/main.tf` (`aws_instance.server`) doesn't enforce IMDSv2 (`metadata_options { http_tokens = "required" }`). Additionally, K3s uses Flannel/iptables by default, so sandbox pods can reach EC2 instance metadata (`169.254.169.254`), localhost/host services (`172.17.0.1`, Redis `:6379`, API `:3000`, Backstage `:7007`), or scan LAN/RFC1918 CIDRs.
    3. **Terminal resize ignored in K3s mode:** `api/src/lib/terminal.ts` (line 211) explicitly skips resize events when `session.isK8s` is true (`if (!session?.isK8s && session?.execDocker)`), so full-screen TUI tools like `vim`, `nano`, or `htop` stay locked at default columns/rows when the browser window resizes.
  * **Production upgrade:** Mount a short-lived K8s `Secret` (containing the Git token as a `.git-credentials` file—never in Pod `command` args where `kubectl describe` leaks it) exclusively into the `git-clone` init container; install a K3s CNI supporting `NetworkPolicy` (e.g. Calico/Cilium) with a default-deny egress policy blocking `169.254.169.254/32` and private CIDRs (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) while allowing DNS (`53`) and public HTTPS (`443`); set `http_tokens = "required"` + `http_put_response_hop_limit = 1` in Terraform; and implement K8s exec resize frames (WebSocket channel `4` JSON `{ Width, Height }`) in `terminal.ts`.

---

### Q10: You packed Nginx, Certbot, API, Worker, Redis, Backstage, K3s, Docker CI, and up to 20 sandbox pods onto one `t3.small` (2 vCPU / 2GB RAM) with 2GB EBS swap. Where is the breaking point, and how would you evolve this for 50 active developers?
* **What they are really testing:** Capacity planning, failure modes of memory overcommit + swap on Kubernetes, and Terraform state hygiene (`terraform.tfstate`).
* **How to answer:**
  * **What works today:** For a solo developer or small demo, disabling K3s `traefik` and `local-storage` (`user_data.sh.tpl` line 106), offloading PostgreSQL to Supabase and the frontend to Vercel, using a pre-built Backstage Docker image (`deecodeew/gitops-backstage:latest`), and provisioning a 2GB EBS swapfile (`vm.swappiness=10`) keeps steady-state cost around ~$15/month with reproducible Terraform IaC.
  * **Where it breaks:**
    1. **Resource oversubscription & swap thrashing:** `k8s/namespaces/gitops-sandboxes.yaml` sets `ResourceQuota` to `20 pods / 4 CPU requests / 8 CPU limits / 4Gi memory requests / 8Gi memory limits` on a 2 vCPU / 2GB RAM host. Add K3s control-plane (~400–600MB), Backstage (~400–700MB), API + Worker + Redis + Nginx, plus an unthrottled Docker CI `npm run build` (`ciWorker.ts`), and physical RAM saturates immediately. Once EBS swap (`gp3` 3000 IOPS baseline) begins thrashing, K3s kubelet triggers `MemoryPressure` pod evictions and API event-loop latency spikes into seconds.
    2. **Single Point of Failure & local Terraform state:** A single EC2 host reboot/disk failure takes down API, Worker, Redis AOF queue, active K3s pods, and local job logs/artifacts simultaneously. Also, `terraform/environments/aws/main.tf` has the S3 remote state backend commented out (lines 14–20) and `terraform.tfstate` sits locally on disk—risking state drift or secret exposure if committed.
  * **Evolution for 50 active developers:**
    1. Enable Terraform S3 + DynamoDB state locking immediately.
    2. Split **Control Plane** (stateless API replicas behind an ALB + managed ElastiCache Redis + Backstage) from the **Execution Plane** (dedicated autoscaling EC2/EKS worker nodes with `t3.large`/`c6i.large` nodes, no swap for predictable K8s QoS, and gVisor/Kata Containers runtime isolation for untrusted code).
    3. Move CI logs/artifacts to S3, and cap per-node sandbox density via node taints and K3s/EKS Cluster Autoscaler.

---

## 6. Rapid-Fire "Gotcha" Checklist

Keep these 5 exact code-level gotchas in mind so you are never blindsided during a live code walkthrough:

1. **Broken Artifact Download Auth & Hardcoded `localhost:3000` URLs**
   * **Where:** [frontend/src/pages/JobRunner.tsx](./frontend/src/pages/JobRunner.tsx#L45-L46), [worker/src/ciWorker.ts](./worker/src/ciWorker.ts#L139), [backstage/templates/gitops-service-template/template.yaml](./backstage/templates/gitops-service-template/template.yaml#L102)
   * **Gotcha:** `JobRunner.tsx` reads `localStorage.getItem('token')`—but `App.tsx` and `api.ts` store the JWT under `'jwt'`—and fetches `http://localhost:3000/api/jobs/${selectedJobId}/artifacts` instead of `${API_BASE}`, causing artifact downloads in production to fail with `401`/network error. Similarly, `ciWorker.ts` embeds `http://localhost:3000/api/jobs/${jobId}/artifacts` in notification emails, and Backstage's template links to `http://localhost:3000/repos/...`.
   * **Fix:** Use `API_BASE` + `localStorage.getItem('jwt')` in `JobRunner.tsx`, and inject `API_PUBLIC_URL` / `FRONTEND_URL` env vars into `ciWorker.ts` and Backstage templates.

2. **Nginx Rate Limiting Configured Globally, Never Applied to Locations**
   * **Where:** [nginx/nginx.conf](./nginx/nginx.conf#L48-L49) vs. [nginx/conf.d/api.conf](./nginx/conf.d/api.conf#L51-L63)
   * **Gotcha:** `nginx.conf` defines `limit_req_zone` for `api_limit` (`10r/s`) and `auth_limit` (`5r/m`), giving the impression of brute-force protection—but `api.conf` never adds `limit_req zone=api_limit` or `limit_req zone=auth_limit` inside `location /api` or a dedicated `location /api/auth` block, so zero rate limiting is actually enforced.
   * **Fix:** Add `location /api/auth { limit_req zone=auth_limit burst=5 nodelay; ... }` and `limit_req zone=api_limit burst=20 nodelay;` inside `location /api` in `api.conf`.

3. **SMTP Env Var Name Mismatch + Committed Default DB Credentials in Compose**
   * **Where:** [worker/src/services/notifications.ts](./worker/src/services/notifications.ts#L25-L27) vs. [docker-compose.prod.yml](./docker-compose.prod.yml#L97-L101) & [docker-compose.prod.yml](./docker-compose.prod.yml#L155-L157)
   * **Gotcha:** `notifications.ts` checks `BREVO_SMTP_USER`, `BREVO_SMTP_PASS`, and `EMAIL_FROM`, whereas `docker-compose.prod.yml` and `.env.production.example` supply `SMTP_USER`, `SMTP_PASS`, and `SMTP_FROM`—silently forcing production email alerts into `[Mock]` console mode. Worse, `docker-compose.prod.yml` lines 155–157 hardcode fallback Supabase credentials (`POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_HOST`) directly on the `backstage` service.
   * **Fix:** Align `notifications.ts` to read `SMTP_HOST`/`SMTP_PORT`/`SMTP_USER`/`SMTP_PASS`/`SMTP_FROM`, remove hardcoded credentials from `docker-compose.prod.yml` (use `${VAR:?required}`), and rotate the exposed Supabase database password.

4. **Silent Cache-Write Miss on `readFile()` + Split-Brain `JWT_SECRET` Fallback**
   * **Where:** [api/src/lib/git.ts](./api/src/lib/git.ts#L136-L137) vs. [api/src/lib/git.ts](./api/src/lib/git.ts#L147); [api/src/lib/auth.ts](./api/src/lib/auth.ts#L4) vs. [api/src/lib/terminal.ts](./api/src/lib/terminal.ts#L49)
   * **Gotcha:** In `git.ts:readFile()`, when a file exists on the requested branch (the 99% happy path), line 137 returns `Buffer.from(data.content, 'base64').toString('utf-8')` **without calling `cacheSet(cacheKey, ...)`**—the cache is only populated inside the 404 default-branch fallback (line 147)! Separately, `lib/auth.ts` falls back to `'fallback-secret'` if `JWT_SECRET` is unset, whereas `lib/terminal.ts` passes `process.env.JWT_SECRET!` directly to `jwt.verify()`, causing HTTP routes to succeed while `/terminal` WebSockets fail with `"Invalid token"`.
   * **Fix:** Call `cacheSet(cacheKey, content, cacheTtl)` before returning on line 137 of `git.ts`, and export/reuse `verifyToken()` from `lib/auth.ts` inside `lib/terminal.ts` (failing fast on startup if `JWT_SECRET` is missing in production).

5. **UFW Docker Subnet Mismatch, Schema-Drifted Worker Job & Silent Failure Swallow**
   * **Where:** [terraform/environments/aws/templates/user_data.sh.tpl](./terraform/environments/aws/templates/user_data.sh.tpl#L96), [worker/src/jobs/populateRepoMetadata.ts](./worker/src/jobs/populateRepoMetadata.ts#L31-L33), [worker/src/ciWorker.ts](./worker/src/ciWorker.ts#L205)
   * **Gotcha:**
     * `user_data.sh.tpl` allows UFW port `6443` only from `172.17.0.0/16` (Docker's default `docker0` bridge), while `docker-compose.prod.yml` creates a custom bridge network (`gitops-network`), which Docker Engine typically assigns `172.18.0.0/16` or higher—potentially blocking containers from reaching the K3s API on `172.17.0.1:6443`.
     * `populateRepoMetadata.ts` attempts to write `description`, `stars`, and `language` to `prisma.repo.update`, fields that do not exist on `Repo` in `api/prisma/schema.prisma`.
     * `ciWorker.ts` line 205 wraps the `catch` block's `FAILED` DB update + notification in `try { ... } catch (_) {}`; if that secondary DB update fails (e.g., transient PgBouncer drop), the `Job` remains permanently stuck in `RUNNING`.
   * **Fix:** Allow `172.16.0.0/12` (or interface `br-+`) on UFW port `6443`, remove/align `populateRepoMetadata.ts` with `schema.prisma`, and log/retry the `FAILED` status update in `ciWorker.ts` (or use BullMQ's `worker.on('failed')` handler as a safety net).
