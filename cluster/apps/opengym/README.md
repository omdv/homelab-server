# openGym

Workout and body-weight tracking at **https://gym.kblb.io**. Argo CD deploys one configuration directly from this directory. The ingress is public: no Google allowlist or oauth2-proxy login. Users register and authenticate through openGym itself.

## Release and runtime

[Upstream release v1.4.5](https://github.com/DuarteSantos8/openGym/releases/tag/v1.4.5), source revision `2d70e026effc6602f513555166a97443520f0572`. These immutable OCI index digests include Linux amd64 and arm64 images:

| Image | Index digest |
| --- | --- |
| `ghcr.io/duartesantos8/opengym-api:1.4.5` | `sha256:397c83e9ac33a413bc8f21e66b2e55038100fc7f9da900d80be28b30fbb12ea8` |
| `ghcr.io/duartesantos8/opengym-web:1.4.5` | `sha256:e621677554302a0e1745e3b8c90acddc7d7149e118c4d683d51c13aa88f47d27` |

Both images move together. The API runs as upstream's root-default user and writes `/data`; nginx runs as UID 101 on port 8080. The Service exposes only nginx. The two containers share loopback, with API on 3000. One replica and `Recreate` prevent overlapping API writers during deployment updates. Do not scale this file-backed workload above one replica or create a second workload against the claim.

API resources: CPU request 100m / limit 1000m, memory 128Mi / 512Mi. Web: CPU 20m / 200m, memory 32Mi / 128Mi. Startup allows 150 seconds; readiness and liveness check both containers. Failed API readiness makes the whole pod unready. API `/api/health` also reports an unwritable data directory as unhealthy.

The complete data directory is on a 10Gi local PV at `/pool/config/opengym`. **The PV capacity is not a disk quota.** Uploads are limited to 200MiB per profile and 100MiB per video, with a 512MiB minimum-free threshold; nginx accepts media requests up to 112MiB. Monitor host free space, data growth, restarts, and readiness. No database, media downloader, AI Coach, MCP service, or provider credential is required.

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
openspec validate add-opengym --strict
```

All manifests are in this directory; there are no enrollment overlays or alternate source paths. The HTTPS route has no authentication or CORS middleware. The separate HTTP route only redirects to HTTPS.

## Accounts and public access

The API uses `INVITE_ONLY=0` and `FIRST_USER_ADMIN=1`. Registration requires no invitation; the first successfully registered profile on an empty instance becomes administrator. Subsequent registrations create ordinary profiles. This is the operator-selected public enrollment policy: anyone reaching the site can register, and whoever registers first can claim administrator access.

After Argo CD syncs the configuration, open **https://gym.kblb.io**, choose **Create new profile**, and register with a password or passkey. Verify the Admin dashboard for the first profile. There is no Google sign-in step. Keep this hostname stable: passkeys registered at localhost or another domain will not authenticate here.

`PASSWORD_LOGIN=1` enables password-based profile creation and **Sign in with password** using the profile name. Passkeys remain available; guest mode stays disabled. Open signup does not permit unauthenticated access to another user's data; protected API requests still require a valid native session or bearer token. Existing profiles and administrator assignments survive the removal of the external login gate.

An empty restored volume, or deletion of every profile, makes first-profile administrator assignment available again. Preserve and restore the account database instead of exposing an empty instance unintentionally. Do not change to invite-only mode before an administrator exists.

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

Review upstream release notes and required configuration changes, obtain matching API/web release digests, and create a verified pre-upgrade backup. Update both image references together. Expect downtime from `Recreate`; verify health, passkeys, pairing/sync, and persisted data after reconciliation. Never enable multiple replicas to hide that downtime.

Rollback both images together. If the newer release changed stored data incompatibly, restore the matching pre-upgrade backup while the writer is stopped; an image-only downgrade is not a safe data migration. Do not expose an empty restored instance before reviewing its administrator ownership.

PV/PVC have `Prune=false,Delete=false` and the PV has `Retain`. Application removal does not authorize deleting the data. After deliberately removing the workload, verify no pod uses the claim, take a final backup, and obtain explicit operator approval before deleting retained PVC/PV or host files. Rebinding a released PV requires inspecting and deliberately clearing its old claim identity; never delete the directory merely to resolve a binding problem.
