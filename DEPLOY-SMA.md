# Axelor — tester-env deployment notes

Upstream (runnable app): https://github.com/axelor/open-suite-webapp
Upstream (module library): https://github.com/axelor/axelor-open-suite
Fork: https://github.com/sma-rl-dev/axelor (branch `tester-env-baseline`)
Fork (modules): https://github.com/sma-rl-dev/axelor-open-suite
Tested refs: open-suite-webapp **v9.2.1** @ `a61e9206f00a40eb5b3cc83bd035e77efba61905`,
nested submodule `modules/axelor-open-suite` **v9.2.1** @ `8d48b7f96f54d674c380881ce505f9ae0d4f35bf`.

Status: `forked_submodule` (fork-backed submodule in the corpus repo at
`apps/axelor`; deploy/verify/reset and the post-reset browser verification proven
from the fork path alone — see the 2026-12-17 fork-path proof run below).

## Editable source layout

Two upstream repos, both under our control:

- This repo (`sma-rl-dev/axelor`, fork of `axelor/open-suite-webapp`) is the runnable
  webapp: Gradle build config, `src/main/resources`, and the nested submodule
  `modules/axelor-open-suite`.
- `modules/axelor-open-suite` points at our fork `sma-rl-dev/axelor-open-suite`
  (see `.gitmodules` on this branch); the gitlink stays pinned at upstream
  v9.2.1 `8d48b7f96f54d674c380881ce505f9ae0d4f35bf`. This is the mutation surface:
  26 business modules, ~999 view XML files, action/domain/Java sources.
- Everything needed for deployment lives in this fork checkout. The five tooling
  files (`tester-env`, `docker-compose.tester-env.yml`, `Dockerfile.tester-env`,
  `docker-entrypoint.tester-env.sh`, `.dockerignore`) are committed on
  `tester-env-baseline`; `.work/prospects/axelor-webapp` was prospect-phase scratch
  and is no longer the source of truth.

## Image build path (`tester-env-axelor:dev`)

- `Dockerfile.tester-env`, multi-stage: `eclipse-temurin:21-jdk` builder ->
  `tomcat:10.1.50-jdk21-temurin` runner. Nothing is cloned inside the image: the
  build context is this checkout, `COPY . .` brings in the webapp AND the populated
  `modules/axelor-open-suite` tree, so a source mutation is a one-line edit plus
  rebuild (`.dockerignore` keeps `.git`, build outputs and `node_modules` out).
- Gradle runs `--no-daemon --build-cache -x test -x check -x spotlessApply build`;
  dependency downloads, the wrapper and the build cache live in BuildKit cache
  mounts (`/root/.gradle`, `/app/.gradle`, `sharing=locked`) so they survive
  `COPY` layer changes. Front-end node/yarn caches ride along under `/root/.gradle`.
- Build args: `GRADLE_WORKERS=12` (used for the measured builds; default 8),
  `GRADLE_JVMARGS=-Xmx6g`.
- Measured cold build 2026-12-17: **281s**, Gradle **125/125 tasks**, `BUILD
  SUCCESSFUL in 2m55s`, image 989 MB (`sha bb5fe3469aa8`). Cache mounts warm on
  dependencies only (no app task-cache hits) — a true cold measurement.
- Runner stage installs `postgresql-client` (boot needs `unaccent` + the host-side
  reset path needs `pg_dump`/`pg_restore`), fonts for the report engine, and
  `docker-entrypoint.tester-env.sh` as the Tomcat entrypoint.

## First boot and seed

- Compose: `docker-compose.tester-env.yml` (project `tester-env-axelor`, scoped by
  `RUN_ID`): app + `postgres:16` (user/db/password `axelor`, `--encoding=UTF8
  --locale=C`), volumes `app-data` (/data scratch), `db-data`, `db-snapshot`.
- First boot installs all modules and imports the **in-tree demo dataset** (712
  CSVs, ~22.5k rows under `<module>/src/main/resources/apps/demo-data`) — this
  dataset IS the deterministic seed; `APP_LANGUAGE=en` selects the English variant.
  Measured 2026-12-17: **~1039s** over two idempotent `./tester-env deploy`
  invocations (08:01:12Z-08:18:31Z), Tomcat logging `Server startup in [434,518] ms`.
- Credentials (deterministic, from `demo-data/en/auth_user.csv`):
  **admin / admin** (group admins), demo/demo (users) plus role-scoped demo users.
  Login verified HTTP 200 with no change-password dialog.
- `deploy` snapshots the seeded DB with `pg_dump` into the `db-snapshot` volume.

## Deterministic reset / verify

- `./tester-env reset` = snapshot restore path: drops + recreates the DB from the
  seeded `pg_dump`, clears `/data`, restarts the app. Measured 2026-12-17: **141s**,
  exit 0, with `./tester-env verify` returning **identical counts before and
  after**: partners=75, products=79, companies=1, users=24 (REST-asserted).
  No module reinstall, so per-episode reset is ~2.3 min.
- `./tester-env reset --fresh` (or a missing snapshot) falls back to the slow
  path: `down -v` + full first boot + re-import.

## Browser smoke evidence (2026-12-17)

- Login `admin/admin` at `http://172.16.0.1:18920/#/login`; CRM app menu and
  Contacts view reachable: seeded Contacts "1 to 28 of 28"
  (P0002 MICHEL Loic, P0003 GARCIA Daniel, ... companies APOLLO, BLUEBERRY
  TELECOM, MASSON SA ...).
- State-changing workflow: created contact "Smoke Test Partner" through the UI
  (form `#/ds/sc.root.sale.contacts/form/NEW`, Ctrl+S save) -> saved as
  **Reference P0076**, Contacts pager 29 of 29, last row P0076 reopens as
  "Smoke Test Partner". Run dirs:
  `.work/tmp/vibe-browser-check/20261217-082205Z-axelor`,
  `.work/tmp/vibe-browser-check/20261217-083550Z-axelor`.

## CLI command surface

```bash
./tester-env deploy          # build image from source, start app+db, wait for
                             # module install + demo data, login, pg_dump snapshot
./tester-env reset [--fresh] # snapshot restore (~141s); --fresh = wipe + slow boot
./tester-env verify          # assert app info, admin login, demo counts via REST
./tester-env stop            # stop app+db (data + snapshot volumes preserved)
./tester-env status          # compose state, health, URL, credentials, snapshot
./tester-env logs [app|db]   # follow logs
```

## Environment variables

| Var | Default | Notes |
|---|---|---|
| `IMAGE_TAG` | `tester-env-axelor:dev` | image name; `scripts/rl-env` sets a content-addressed tag |
| `RUN_ID` | *(empty)* | scopes compose project/containers/volumes |
| `PORT` | `18920` | host port -> container 8080 |
| `TESTER_ENV_BROWSER_ORIGIN` | `http://localhost:PORT` | browser-visible origin |
| `APP_MODE` | `dev` | Axelor application.mode |
| `APP_LANGUAGE` | `en` | UI locale; demo data ships `en` and `fr` |
| `APP_DEMO_DATA` | `true` | import the in-tree demo dataset (the seed) |
| `APP_LOAD_APPS` | `all` | studio.apps.install value |
| `JAVA_XMX` | `4096m` | app heap |
| `AXELOR_ADMIN_USER/PASSWORD` | `admin/admin` | seeded admin credentials |
| `AXELOR_READY_TIMEOUT` | `1800` | seconds to wait after restore |
| `AXELOR_FIRST_BOOT_TIMEOUT` | `3600` | seconds to wait on first boot |

## 2026-12-17 fork-path proof run

Executed entirely from the submodule checkout `apps/axelor` — fork branch
`tester-env-baseline` + sma-rl-dev nested submodule + tooling commit alone; the
image `tester-env-axelor:dev` (989 MB, id `5fcebf54aea2`) was NOT rebuilt:

- `./tester-env status`: project `tester-env-axelor`, app + db healthy, app info
  HTTP 200, admin/admin, snapshot present.
- `./tester-env verify` (pre-reset): OK — partners=75 products=79 companies=1 users=24.
- `./tester-env reset`: snapshot restore, exit 0, **145s** (2:24.72) — app UP,
  admin login OK, demo data partners=75 products=79 companies=1.
- `./tester-env verify` (post-reset): OK — **identical counts**
  partners=75 products=79 companies=1 users=24.
- Post-reset browser verification (browser-checker, PASS): login admin/admin;
  seeded Contacts cards view "1 to 32 of 32"; the smoke record "Smoke Test
  Partner" / P0076 absent (highest reference P0075); seeded detail form browsable
  (P0042 GARCIA Steven, main company P0040 TGM Consulting, related contacts,
  created 17/12/2026).
- Final cleanup (last stack use; browser work complete): `./tester-env stop`, then
  `docker compose -p tester-env-axelor -f docker-compose.tester-env.yml
  --project-directory <corpus>/apps/axelor down -v --remove-orphans` — removed
  containers `tester-env-axelor-app-1` / `tester-env-axelor-db-1`, volumes
  `tester-env-axelor_{db-data,db-snapshot,app-data}`, network
  `tester-env-axelor_default`. Post-checks: no tester-env-axelor containers
  (`docker ps -a`) or volumes (`docker volume ls`), port 18920 closed
  (curl HTTP 000); image `tester-env-axelor:dev` kept for the next deploy.

## Browser origin note

The port is published on **all interfaces** (`18920:8080`). The shared browser
container (default docker bridge, gateway `172.16.0.1`) reaches the app only via
`http://172.16.0.1:18920/` — loopback-only publishing makes it unreachable from
other containers (`host.docker.internal` does not resolve on the default bridge).
A busybox probe from the bridge returned the `/ws/public/app/info` JSON. Corpus
convention: all-interfaces publish (see status/apps/z-wave-js-ui.toml).
