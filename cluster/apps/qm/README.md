# QM trial

Repository-only deployment preparation. Nothing here authorizes applying resources,
creating cluster secrets, pushing Git or triggering Argo CD automatically. After
review, the operator deploys through the existing `root-apps` / `cnpg` / `qm` Argo CD
applications. The intended URL is <https://qm.kblb.io>; it is not yet a verified live
service. Live acceptance remains in `openspec/changes/add-qm/tasks.md`.

## Runtime and risk

- QM release `v0.1.20`, source `ff2f9054af2c72d5f391960db9346dc6bf683f63`.
  Immutable core, Docker daemon/client, sandbox-base and Node runner digests are
  recorded in `deployment.yaml`, `sandbox.Dockerfile` and `initialize-images.sh`.
- One Recreate pod on `homelab`: initialize data ownership, start the restartable
  privileged Docker sidecar, prepare execution images, then start core as UID 1000.
  No host Docker/containerd socket, host networking, host PID/IPC namespace or
  Kubernetes service-account token is mounted into this pod.
- The dedicated daemon is privileged. Access to its Unix socket is effectively
  privileged access to this node. NetworkPolicy, container capabilities and resource
  limits are not a hostile-workload security boundary. Use disposable work, not
  secrets or workloads you cannot afford to expose to that risk.
- Docker listens only on `/run/qm-docker/docker.sock`, group 1000, under a 0770
  directory. No unauthenticated TCP listener. `QM_CORE_CONTAINER` stays unset:
  nested execution endpoints bind to pod loopback, shared with core.
- The initialization build only copies the checksum-verified upstream execution
  agent into the pinned base. It installs no dependencies. Matching builds are
  reused from persistent Docker storage. The upstream publish provider hard-codes
  `node:24`; initialization seeds that daemon-local tag from a pinned Node image.
- Core and Docker mount the same core PVC at `/data`, so published application
  snapshot bind mounts resolve correctly inside the daemon. Only port 8000 is
  exposed by the Service. API 8080, broker 8099 and nested ports stay private.
- Private apps use QM's authenticated `/d/` route; no wildcard ingress is installed.
  Native authentication protects the UI. No oauth2-proxy or email transport is used.
- Startup/readiness use `/readyz`, which checks dependencies. There is deliberately
  no database-sensitive liveness probe. Shutdown allows 30 seconds of core drain
  within a 90-second pod grace period; Docker stops after core.

## Prerequisites before the operator syncs

1. Review the privileged-node risk and the pinned images. Confirm `qm.kblb.io` reaches
   existing Traefik and `letsencrypt-prod` can issue its certificate. HTTP redirects
   use a QM-only middleware, not a change to global ingress configuration.
2. On `homelab`, check `findmnt -T /var/lib` and `df -h /var/lib /pool/config`.
   Docker uses `/var/lib/qm-docker`, not `/pool` or the host runtime's data directory.
   Its startup refuses anything other than ext-family or XFS backing storage; Docker
   must additionally confirm overlay2 works (XFS needs `ftype=1`). No silent vfs
   fallback. Verify sufficient real capacity for 30 GiB Docker plus 10 GiB core
   growth and node headroom. PV sizes are **not quotas**.
3. Seed `kv/secret/qm` in the existing Vault, privately, using a dedicated OpenRouter
   key and your actual administrator email. Do not reuse another application's key.
   No QM credentials have been generated or installed by this change.
4. Let the existing CNPG Argo application reconcile its new role/database and CA-read
   RBAC. Require `qm-database-credentials` ExternalSecret Ready, CNPG managed-role
   success, and `Database/qm` Ready before accepting QM startup.
5. Sync QM through Argo CD. Require both QM ExternalSecrets Ready, its SecretStore
   Ready, PVCs Bound, initialization complete, `/readyz` successful and valid HTTPS.
   `root-apps` already auto-syncs children: publishing this Git change is a deployment
   action. Do not push it until the prerequisites and review are complete.

### First-time secret creation

Use Node 24+ and a private shell without tracing or session recording. The generator
writes one new 0600 JSON file and refuses to overwrite it. **Run this only for an
empty Vault path and a new deployment**; regenerating keys for existing data can make
that data unreadable. Keep the Vault item stable across pod replacements.

```bash
private_dir=$(mktemp -d)
read -rp 'Administrator email: ' admin_email
read -rsp 'Dedicated OpenRouter key: ' OPENROUTER_API_KEY; printf '\n'
export OPENROUTER_API_KEY
node cluster/apps/qm/generate-secrets.mjs "$admin_email" "$private_dir/qm.json"
unset OPENROUTER_API_KEY
vault kv put kv/secret/qm @"$private_dir/qm.json"
rm "$private_dir/qm.json"
rmdir "$private_dir"
```

Use your normal secure Vault login; do not put Vault tokens, generated JSON or login
links in Git, chat or logs. Back up the Vault item with the deployment's data. It
contains `ADMIN_EMAIL`, `OPENROUTER_API_KEY`, `POSTGRES_PASSWORD`, eight independent
signing/encryption secrets and a private P-256 `AUTH_SIGNING_JWK`. ESO derives both
client-secret environment variables from the same `AUTH_CLIENT_SECRET`, and derives
both email allowlists plus `ADMIN_GRANTS` from the single administrator address.

`cnpg-system/qm-database-credentials` and `apps/qm-runtime` consume the same Vault
password property. The runtime template URL-encodes it. The `qm` role owns only the
new `qm` database; it has no superuser, replication, role/database creation or RLS
bypass privileges. `btree_gin` and `pg_trgm` are managed in that database. No existing
database is modified. PostgreSQL PUBLIC grants can still permit connections to
other databases; actual table isolation must be checked, not inferred from a role
name.

Only `ca.crt` is mirrored from `cnpg-system/cnpg-cluster-ca` into
`apps/qm-postgres-ca`, and mounted at `/etc/qm-postgres/ca.crt`. QM enables verified
TLS, including the service hostname. **Never copy `ca.key`**. ESO 0.5.8 needs the
separate `qm-ca-reader-token` Secret; the corresponding account can get only the
source CA Secret and inspect its own permissions. Kubernetes RBAC cannot restrict
individual Secret keys, so ESO can read the source key but projects only the public
certificate. Neither that token nor the CA private key is mounted into QM.

## Native administrator login

The core image does not contain the CLI command. Use the pinned release's CLI on an
administrator workstation with Node 24+, Git, npm and kubectl. Install its locked
production dependencies without lifecycle scripts:

```bash
qm_source=$(mktemp -d)
git clone --depth 1 --branch v0.1.20 https://github.com/yc-software/qm.git "$qm_source"
test "$(git -C "$qm_source" rev-parse HEAD)" = ff2f9054af2c72d5f391960db9346dc6bf683f63
npm ci --prefix "$qm_source/cli" --omit=dev --ignore-scripts --no-audit --no-fund
```

In a private, unrecorded terminal, fetch only the two required runtime fields. This
is an operator command after deployment, not a step performed during preparation.
The temporary working directory avoids accidentally loading another QM config or
`.env` file.

```bash
(
  export PUBLIC_WEB_URL=https://qm.kblb.io
  export PORTAL_SESSION_SECRET="$(kubectl -n apps get secret qm-runtime -o jsonpath='{.data.PORTAL_SESSION_SECRET}' | base64 -d)"
  export ADMIN_GRANTS="$(kubectl -n apps get secret qm-runtime -o jsonpath='{.data.ADMIN_GRANTS}' | base64 -d)"
  login_dir=$(mktemp -d)
  cd "$login_dir"
  node "$qm_source/cli/bin/qm.ts" admin-login
  cd /
  rmdir "$login_dir"
)
rm -rf "$qm_source"
```

Open the printed bearer URL privately within five minutes and confirm the email.
It is single-use and checks the existing administrator grant; it does not create an
account or grant. Do not paste it into shared tools. Verify the administrator view,
then verify private routes reject anonymous access. No SMTP/Resend or Google client
is required. Ordinary email sign-in is explicitly disabled.

## Limits, updates and rotation

`config.env` selects OpenRouter, two workers, and $5 per-scope and organization
24-hour budget windows. Provider billing can lag; set a spending cap on the dedicated
OpenRouter key as well. `PI_MODEL` may select a provider-supported model instead of
QM's default `openrouter/auto`.

Core requests 500m/1Gi and is limited to 2 CPU/2Gi; Docker requests 500m/1Gi and is
limited to 2 CPU/4Gi. Sandbox CPU defaults to 1. Nested cgroup accounting still needs
live verification. Docker rotates container logs; there is no automated volume or
image pruning. Never run `docker system prune --volumes`. Inspect actual disk use and
remove only positively identified unused images, not active sandbox volumes.

NetworkPolicy permits Traefik ingress, cluster DNS, the CNPG primary, Traefik
callbacks, and public IPv4 HTTP(S). It denies ordinary unrelated private/LAN egress
and direct access from other pods. Nested networking, split DNS/hairpin callbacks
and node-origin traffic need live verification. Privileged compromise can bypass
these restrictions.

Kustomize content hashes cause controlled Recreate rollouts on configuration or
initialization changes. ESO updates **do not** restart core automatically. For
password, provider, administrator, auth-key or CA rotation:

1. Quiesce QM by setting `spec.replicas: 0` in Git and let Argo CD reconcile it.
2. Update only the intended Vault fields, or coordinate CNPG CA renewal. Wait for
   both relevant ExternalSecrets and CNPG's role update to converge. CA refresh is
   hourly; verify the mirrored certificate before resuming.
3. Increment `SECRET_REVISION` in `config.env` and restore replicas to 1 in Git.
4. Verify readiness, TLS, authentication and a real model request. Session/signing
   rotations may invalidate existing links and sessions. Do not blindly replace
   encryption keys: use QM's supported re-encryption procedure or preserve them.

A rollback must account for database migrations. Do not assume changing the image
back also rolls back its schema; restore a matching coordinated backup when needed.

## Coordinated backup and restore

Existing CNPG/Backblaze backups protect PostgreSQL, **not** QM's files or Docker
volumes. Record the image digests and Git revision with every backup.

1. Set QM replicas to 0 through GitOps. Wait for the whole pod, including Docker, to
   stop. Do not stop shared CNPG, Vault or Traefik. This quiesces QM's database writes,
   core files and Docker named volumes together.
2. With `umask 077`, dump **only `qm`** from the current CNPG primary, for example:

   ```bash
   primary=$(kubectl -n cnpg-system get pod -l cnpg.io/cluster=cnpg-cluster,cnpg.io/instanceRole=primary -o jsonpath='{.items[0].metadata.name}')
   kubectl -n cnpg-system exec "$primary" -c postgres -- pg_dump -U postgres -d qm -Fc > qm.dump
   ```

3. On the node, back up `/pool/config/qm` and the entire **stopped**
   `/var/lib/qm-docker` directory, preserving numeric ownership, ACLs and xattrs
   (`tar --numeric-owner --acls --xattrs`, or equivalent filesystem snapshots).
   Docker's named volumes contain sandbox homes. Copying only core `/data` loses them.
4. Include a protected export of `kv/secret/qm`, the manifests and the public database
   CA. Keep this whole backup encrypted and off-node; temporary plaintext dumps and
   secret files must not be left in the repository or shared storage.
5. Resume through GitOps only after the coordinated backup is complete.

For restore, first test on isolated resources. With QM stopped, restore only its
`qm` database using `pg_restore --clean --if-exists --exit-on-error --dbname=qm` as an
appropriate database administrator; never target `postgres` or `paperless`. Restore
both filesystem trees with their recorded ownership, the matching Docker version and
compatible backing filesystem, and the original Vault keys. Restore/rebind the
existing retained claims rather than pointing at empty paths. If the destination
CNPG differs, use its verified CA rather than disabling TLS. Increment
`SECRET_REVISION`, resume, and verify a transcript, upload bytes, sandbox file and
published app. This procedure is documented, not yet restore-tested.

## Shutdown and removal

For a reversible trial shutdown, keep the resources and set replicas to 0 in Git.
Argo CD would undo a manual scale against the committed desired state. Removing the
QM Application must retain `pv-qm-data`, `pvc-qm-data`, `pv-qm-docker` and
`pvc-qm-docker` via their Argo retention annotations and PV Retain policies. CNPG's
Database has reclaim policy `retain` and is managed by the separate CNPG application.
Keep its owner credentials, Vault keys and backups. Destroying QM data is a separate,
explicitly authorized operation; never remove shared CNPG, Vault or ingress.
