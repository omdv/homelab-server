# openGym

Workout and body-weight tracking at **https://gym.kblb.io**. Argo CD deploys one configuration directly from this directory. The ingress is public: no Google allowlist or oauth2-proxy login. Users register and authenticate through openGym itself.

## Release and runtime

[Upstream release v1.4.6](https://github.com/DuarteSantos8/openGym/releases/tag/v1.4.6), source revision `97f0c91925106f505838e22e7cdc9ce49a323deb`. These immutable OCI index digests include Linux amd64 and arm64 images:

| Image | Index digest |
| --- | --- |
| `ghcr.io/duartesantos8/opengym-api:1.4.6` | `sha256:1913df42d97a3187a02281359b4b8b4835c844ea0f6665cb17cca07e74ec7f00` |
| `ghcr.io/duartesantos8/opengym-web:1.4.6` | `sha256:0090133859add25df7e53d707176071d10654bac4611ab57924430b76f6b0d53` |
| `ghcr.io/duartesantos8/opengym-mcp:1.4.6` | `sha256:ecc1f9048aabd508b1bb41c0a64deb26da24583c50dc9777f6def04352cd1287` |

All three images move together. The API runs as upstream's root-default user and writes `/data`; nginx runs as UID 101 on port 8080; MCP runs as UID 1000 on port 3100 with no data mount. The Service exposes only nginx. The containers share loopback, with API on 3000. One replica and `Recreate` prevent overlapping API writers during deployment updates. Do not scale this file-backed workload above one replica or create a second workload against the claim.

API resources: CPU request 100m / limit 1000m, memory 128Mi / 512Mi. Web: CPU 20m / 200m, memory 32Mi / 128Mi. MCP: CPU 20m / 200m, memory 64Mi / 256Mi. Startup allows 150 seconds; readiness and liveness check all three containers. Failed API or MCP readiness makes the whole pod unready. API `/api/health` also reports an unwritable data directory as unhealthy; MCP probes its native `/mcp/health` directly.

The complete data directory is on a 10Gi local PV at `/pool/config/opengym`. **The PV capacity is not a disk quota.** Uploads are limited to 200MiB per profile and 100MiB per video, with a 512MiB minimum-free threshold; nginx accepts media requests up to 112MiB. Monitor host free space, data growth, restarts, and readiness. No external database, media downloader, AI Coach, or provider credential is required.

## Runtime configuration

Edit the **`data` section of `configmap.yaml`** for all explicitly configured non-secret environment values. This is the explicit Kubernetes ConfigMap manifest. Kustomize adds a content hash to its name (`opengym-config-<hash>`) and rewrites all three containers' `envFrom` references. A configuration-only commit therefore changes the Pod template and Argo CD recreates the workload automatically. Do not disable the name hash or manually restart pods. Expect brief downtime with `Recreate`; reverting the Git change restores the corresponding configuration revision without replacing storage.

`PASSWORD_LOGIN=1` is a feature flag, not a password. There are no credential values in this configuration and no deployment Secret is required. Never put passwords, API keys, bearer tokens, or signing material into `configmap.yaml`. A future deployment-owned credential must use a targeted `secretKeyRef` backed by the existing external-secret workflow. Native user credentials and signing material remain in the API's persistent data; MCP receives authorization per request, not from a shared token.

## AI assistant integration (MCP)

The [upstream MCP interface](https://github.com/DuarteSantos8/openGym/blob/v1.4.6/docs/MCP_REMOTE.md) is enabled at **https://gym.kblb.io/mcp**. The MCP container talks to the API at `127.0.0.1:3000`; nginx forwards `/mcp` and native OAuth discovery through the existing HTTPS route. No additional Service port, ingress, data mount, or network-policy allowance is needed. Only scoped API tokens are accepted by MCP, not full browser/mobile sessions.

Version 1.4.6 fixes [ChatGPT connector sign-in](https://github.com/DuarteSantos8/openGym/issues/1251): ChatGPT's metadata prefers `private_key_jwt` but also supports `none`, which openGym now accepts with PKCE. No client secret or additional environment setting is required.

After Argo CD reconciles:

1. In a compatible assistant, add a remote MCP connector with URL `https://gym.kblb.io/mcp` and native OAuth authentication; leave optional client credentials empty.
2. Sign in to openGym and review the requested categories. Start with read-only access. Grant **Change directly** only for categories where you want the assistant to modify workouts or routines.
3. Alternatively, create a scoped token in **Settings → Integrations → API tokens** and configure it privately in a client that supports an `Authorization: Bearer` header. Never store that token in Git, a ConfigMap, or a shared MCP environment.
4. Revoke the connection/token in openGym when it is no longer needed. It authorizes the chosen assistant to receive the selected training data; assistant plan and connector availability are controlled by that provider.

MCP connects an external assistant and does not require a server-side AI-provider key. The separate built-in AI Coach is configured through the admin dashboard.

These read-only checks are for the operator **after deployment**, not deployment commands:

```sh
curl -fsS https://gym.kblb.io/.well-known/oauth-protected-resource/mcp
curl -fsS https://gym.kblb.io/.well-known/oauth-authorization-server
curl -si https://gym.kblb.io/mcp \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"connectivity-check","version":"1"}}}'
```

Metadata must name the public origin and `/mcp` resource. The unauthenticated MCP request should return **401** with `WWW-Authenticate`, not an HTML app shell, Google redirect, or backend-unavailable response. After authorizing your own client, confirm it lists only permitted tools and that revocation removes access. Do not cache or challenge `/mcp`, `/api/oauth/`, or the OAuth discovery routes at Cloudflare.

For rollback, revert this integration change in Git; Argo CD restores the earlier two-container workload with `MCP=off` and the existing data. Disabling MCP is **not** token revocation: revoke assistant grants separately if their API access must also end. Do not delete the PVC or data to undo an integration.

## AI Coach

`COACH_DISABLED` is not set, so the server does not force-disable the built-in Coach. After Argo CD reconciles the ConfigMap change and replaces the Pod, open **Settings → Account → Admin dashboard → AI Coach → Set up the Coach**. Connect a supported provider, run **Test the Coach**, and turn on the Coach switch.

Removing the environment override does not itself configure a provider or turn on the Coach. API-key and OpenAI-compatible providers work with the current image. Configure credentials privately in the admin dashboard, never in the ConfigMap or Git. ChatGPT's MCP subscription connector remains independent of this setup.

## Infrastructure prerequisites

Use an authorized kubeconfig and verify the context before any operator-run infrastructure work. Configuration changes are deployed by Argo CD.

```sh
kubectl config current-context
kubectl get nodes -o wide
kubectl -n networking get pods -l app.kubernetes.io/name=traefik --show-labels
kubectl get clusterissuer letsencrypt-prod
```

The policy expects Traefik pods labelled `app.kubernetes.io/name=traefik` in `networking`, matching the checked-in chart. Confirm the live labels, NetworkPolicy enforcement, and that Traefik is not using a host-network arrangement that bypasses pod selectors. The API's port 3000 must not be reachable from other workloads. Kubelet probes and pod-local web-to-API traffic remain necessary.

The local PV is pinned to the existing `kubernetes.io/hostname=homelab` label on node **homelab** (amd64). Prepare the dedicated directory on that host:

```sh
# Run on the verified storage host, not on the workstation.
sudo install -d -o 0 -g 0 -m 0700 /pool/config/opengym
sudo test -d /pool/config/opengym
```

Do not change ownership recursively on existing data without checking its contents and backup first. No custom node label is required. If `homelab` is unavailable, the workload stays pending rather than opening an empty directory on another node. A deliberate storage migration must restore the data on the new host before updating the PV placement.

An already-created PV may reject an affinity change because the field is immutable on the cluster's Kubernetes version/configuration. Do not enable automatic force replacement or delete a bound claim to bypass that error; preserve the data and arrange a controlled storage-resource migration if Argo CD reports it.

The repository configures a proxied wildcard DNS record for `kblb.io`, and `gym.kblb.io` resolves through Cloudflare. This does not prove the live origin is correct. Verify DNS targets this cluster, Cloudflare uses encrypted origin connections, and the HTTP-01 challenge can reach cert-manager's solver. Disable content rewriting such as Rocket Loader for this hostname if active; do not cache `/api/` or put Cloudflare Access/challenges in front of native API requests. These are host-scoped checks, not instructions to weaken other services' protection.

## Validate the manifests

Run from the repository root; these render commands do not contact the cluster:

```sh
KUBECONFIG=/dev/null kubectl kustomize cluster/apps/opengym
helm template apps cluster/apps/main --show-only templates/opengym.yaml
yamllint -c .github/lint/.yamllint.yaml cluster/apps/opengym
openspec validate configure-opengym-mcp --strict
```

All manifests are in this directory; there are no enrollment overlays or alternate source paths. The HTTPS route has no authentication or CORS middleware. The separate HTTP route only redirects to HTTPS.

## Accounts and public access

The API uses `INVITE_ONLY=1`. New profiles require a valid invitation issued by an existing administrator. Existing profiles can still sign in normally. `FIRST_USER_ADMIN=1` remains configured, but does not bypass the invitation requirement.

After Argo CD syncs the configuration, sign in at **https://gym.kblb.io**. Administrators can issue invitations; invited users choose **Create new profile**, provide the invitation, and register with a password or passkey. There is no Google sign-in step. Keep this hostname stable: passkeys registered at localhost or another domain will not authenticate here.

`PASSWORD_LOGIN=1` enables password-based profile creation and **Sign in with password** using the profile name. Passkeys remain available; guest mode stays disabled. Invite-only signup does not replace profile authentication; protected API requests still require a valid native session or bearer token. Existing profiles and administrator assignments survive the removal of the external login gate.

An empty restored volume, or deletion of every profile, leaves nobody able to issue invitations. Restore the existing account database; invite-only mode does not automatically reopen signup or grant access to the first visitor.

Verify after deployment that HTTP redirects to HTTPS, TLS validates, the site and `/api/config` respond without a Google redirect, native registration works, and `/api/me` rejects an unauthenticated request. Keep credentials, session cookies, invitations, and pairing tokens out of Git and terminal logs.

## Native app and acceptance checks

In an authenticated browser, use Settings → Account → Pair the mobile app. Redeem the one-time code in the app using `https://gym.kblb.io`. Save a small test workout and confirm the browser sees it. A redeemed code must not issue another usable token. Signing out everywhere revokes paired devices too; pair them again afterward.

Test both native origins:

```sh
for origin in https://localhost capacitor://localhost; do
  curl -si -X OPTIONS https://gym.kblb.io/api/pair/redeem \
    -H "Origin: $origin" \
    -H 'Access-Control-Request-Method: POST' \
    -H 'Access-Control-Request-Headers: Content-Type, Authorization'
done
```

Expect 204, exactly one matching `Access-Control-Allow-Origin`, and permission for POST and both headers. No login redirect, HTML replacement, duplicate allow-origin, or proxy CORS handler is acceptable. The proxy must preserve native bearer tokens. `TRUST_PROXY=0` and no Cloudflare client-IP passthrough mean sign-in throttles may share one address budget; do not enable header trust without a separately verified proxy path.

From an unrelated disposable pod, prove direct API access on 3000 and direct web access on 8080 are denied while ingress access works. Exercise an API readiness failure in an isolated workload, not by breaking production. Save a small workout/upload, recreate the production pod in a controlled window, and verify persistence and no overlapping API writers. Exercise node-unavailability and application-deletion retention on disposable resources, not by removing production storage.

## Consistent backup and restore

Back up **all** of `/pool/config/opengym`: profiles, passkeys, per-profile state, session `secret`, generated VAPID material, audit data, uploads, and any other files. Protect backups as credentials and personal health data. Use restricted-access encrypted backup storage outside this repository and retain the image digests with each backup.

1. Schedule downtime. Prevent both the parent app-of-apps and the child Application from undoing maintenance changes. Prefer a temporary reviewed GitOps maintenance change; if using Argo CD controls, suspend the relevant parent reconciliation before disabling child auto-sync, and record the previous settings. Verify there are no active sync operations. Disabling child auto-sync alone is insufficient if its parent restores it.
2. Scale `deployment/opengym` to zero and wait for every `app=opengym` pod to terminate. Confirm no other process mounts or writes the data. Do not take a file-by-file copy while the API is writing.
3. On the verified data host, capture the entire directory with ownership and permissions. For an existing encrypted, access-controlled backup destination, an example is:

   ```sh
   # Run on the data host after the sole writer has stopped.
   read -r -p 'Existing protected backup directory: ' BACKUP_DIR
   test -d "$BACKUP_DIR" || exit 1
   sudo sh -c 'umask 077; tar --numeric-owner -czf "$1/opengym-$(date -u +%Y%m%dT%H%M%SZ).tar.gz" -C /pool/config opengym' sh "$BACKUP_DIR"
   ```

   Compression is not encryption; the destination must already provide encrypted storage or the archive must be encrypted before leaving the host. A quiesced filesystem snapshot is also suitable if its export and restoration are documented.
4. Restore one replica and verify health and a known workout. Restore the previous reconciliation settings and verify Argo CD agrees with the checked-in configuration. Remove any temporary maintenance change through GitOps. On a failed backup, still restore normal service safely and report that no valid backup was obtained.
5. Rehearse restoration into a **separate directory and isolated workload**, using the recorded image pair and no public ingress. Never bind it to the production claim. Check the archive listing, restore numeric ownership/permissions, compare stored signing/credential files without printing them, and verify expected profiles, workouts, and uploads.
6. Use a valid test origin and test credential for authentication in the rehearsal; production passkeys do not authenticate on an unrelated hostname. Disable outbound notifications in the isolated copy. Confirm production data was untouched, then remove only disposable test resources.

For a production restore, first stop the writer under the same reconciliation controls, preserve the current directory separately, and restore the complete consistent backup to the original path with its ownership. Resume with the compatible image pair and the same `RP_ID`/`ORIGIN`. Verify readiness, administrator ownership, existing data, and the intended native authentication policy before reopening access.

## Updates, rollback, and removal

Review upstream release notes and required configuration changes, obtain matching API/web/MCP release digests, and create a verified pre-upgrade backup. Update all three image references together. Expect downtime from `Recreate`; verify health, passkeys, pairing/sync, and persisted data after reconciliation. Never enable multiple replicas to hide that downtime.

Rollback all three images together. If the newer release changed stored data incompatibly, restore the matching pre-upgrade backup while the writer is stopped; an image-only downgrade is not a safe data migration. Do not expose an empty restored instance before reviewing its administrator ownership.

PV/PVC have `Prune=false,Delete=false` and the PV has `Retain`. Application removal does not authorize deleting the data. After deliberately removing the workload, verify no pod uses the claim, take a final backup, and obtain explicit operator approval before deleting retained PVC/PV or host files. Rebinding a released PV requires inspecting and deliberately clearing its old claim identity; never delete the directory merely to resolve a binding problem.
