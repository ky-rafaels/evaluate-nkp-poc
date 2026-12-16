# Configuration Example: Add External Image Registries

> **Configuration example.** This is an add-on to the
> [Cluster Manifests](../../README.md) walkthrough, not a walkthrough of its
> own. It shows how to add external image registries to an NKP cluster's
> `Cluster` definition. It assumes you already run Harbor or another
> registry; the examples use Harbor names.

Most production NKP clusters don't pull images straight from the internet.
They pull through a registry the team runs, such as Harbor, which caches
upstream images, avoids Docker Hub rate limits, and holds the team's own
images. This page points an NKP cluster on Nutanix at that registry in two ways:

- **Global image registry mirror** (`globalImageRegistryMirror`): every node's
  containerd tries the registry first for *every* image (docker.io, registry.k8s.io,
  quay.io, and so on), and falls back to the upstream registry if the
  mirror doesn't have it.
- **Private image registry** (`imageRegistries`): credentials and a CA
  certificate for pulling your own images from the registry by name, for example
  `harbor.example.com/apps/my-app:1.0`, with no `imagePullSecrets` in your
  Pods.

Both are fields of the `clusterConfig` topology variable on the cluster's
Cluster API `Cluster` object. They come from the
[CAPI runtime extensions for Nutanix (CAREN)](https://nutanix-cloud-native.github.io/cluster-api-runtime-extensions-nutanix/customization/generic/global-mirror/)
that NKP's ClusterClass is built on. You can set them when you create the
cluster with `nkp` CLI flags, or add them to an exported or running cluster.

| File | What it is |
| --- | --- |
| [`registry-secrets.yaml`](./registry-secrets.yaml) | Two `Secret`s with placeholder Harbor robot-account credentials and CA certificate: one for the mirror, one for the private registry |
| [`clusterconfig-registries.yaml`](./clusterconfig-registries.yaml) | The `globalImageRegistryMirror` and `imageRegistries` fields to merge into `clusterConfig` |
| [`cluster-registries-example.yaml`](./cluster-registries-example.yaml) | An excerpt of a `Cluster` showing where those fields end up |

The examples use `harbor.example.com`, a proxy-cache project called
`dockerhub-proxy`, a private project called `apps`, and a cluster
`nkp-nutanix-1` in the workspace namespace `edge-clusters`. Replace them with
your own.

> Checked against the CAREN documentation and API source (December 2026) and
> the NKP 2.19 CLI flags used elsewhere in this repo. Where this page goes
> beyond those, it says so in a **Note (inferred)** callout.

## Before you start

- Harbor or another OCI registry that is already running and that the
  cluster's node subnet can reach on 443, with a pull-only account for the
  nodes (see [Step 1](#step-1-collect-your-registry-details)).
- The [bastion host](../../../getting-started/README.md) with `nkp`, `kubectl`, and
  [`yq` v4](https://github.com/mikefarah/yq) (the Go version) and `jq` for
  the patch commands.
- A kubeconfig for the management cluster (`$MGMT_KUBECONFIG`), unless you
  are building the management cluster itself.

## Step 1: Collect your registry details

This example assumes you **already run Harbor or another OCI registry**
(Nexus, Artifactory, Quay, GitLab, a cloud registry and so on) that the
cluster's nodes can reach. You don't set up anything new in the registry:
you collect four things from it and put them in the cluster configuration.

| What | Example value | Used for |
| --- | --- | --- |
| **Mirror URL**: the registry host plus the path of the repository that caches or holds upstream images | `https://harbor.example.com/dockerhub-proxy` | `globalImageRegistryMirror.url` |
| **Private registry URL**: the host (optionally with a path) of the repository that holds your own images | `https://harbor.example.com` | `imageRegistries[].url` |
| **Pull credentials**: a user or service account with read-only pull access to both | `robot$nkp-pull` and its secret | `username`, `password` in the Secrets |
| **CA certificate** of the registry's TLS certificate, PEM. Skip it if a public CA that the node OS already trusts signed the certificate | `registry-ca.crt` | `ca.crt` in the Secrets |

Check that the bastion can reach the registry and that the credentials work
before you put them in a cluster:

```sh
export REGISTRY_USER='robot$nkp-pull'        # single quotes: $ is part of a Harbor robot name
read -rs REGISTRY_PASSWORD && export REGISTRY_PASSWORD

openssl s_client -connect harbor.example.com:443 -servername harbor.example.com -showcerts </dev/null \
  | openssl x509 -noout -subject -issuer -enddate
curl -fsS --cacert registry-ca.crt -u "$REGISTRY_USER:$REGISTRY_PASSWORD" \
  https://harbor.example.com/v2/dockerhub-proxy/library/nginx/tags/list
```

The `curl` should print a JSON tag list. A `401` means the credentials are
wrong or can't pull from that repository; a certificate error means the CA
file is wrong.

### How the mirror URL is used

CAREN writes the mirror URL into containerd's default `hosts.toml` as
`<host>/v2/<path>` with `override_path = true`. A pull of
`docker.io/library/nginx:1.27` through `https://harbor.example.com/dockerhub-proxy`
is requested as `https://harbor.example.com/v2/dockerhub-proxy/library/nginx/manifests/1.27`.
So the repository behind the mirror URL must serve images under their
upstream path without the registry host (`library/nginx`, `nutanix/...`).

The global mirror is a single default for *all* registries (docker.io,
registry.k8s.io, quay.io and so on), and containerd falls back to the
upstream registry when the mirror doesn't have an image. Typical setups:

- **Pull-through cache for Docker Hub.** Docker Hub images, including NKP
  2.19's platform images under `docker.io/nutanix`, are cached. Images from
  other registries aren't found and fall back to upstream. An image from
  another registry whose path also exists on Docker Hub would be served from
  Docker Hub, so check the images your clusters use.
- **Air-gapped, images pushed in.** A repository that you load with
  `nkp push bundle ... --to-registry harbor.example.com/nkp`, then point the
  mirror at `https://harbor.example.com/nkp`. See *Pushing the bundles to
  your registry* in the NKP air-gapped documentation for the exact command
  for your release.

### Where to find these in your registry

- **Harbor:** the mirror is a project with **Proxy Cache** turned on (for
  example `dockerhub-proxy`) or a normal project you push the NKP bundles
  into; the private registry is any other project (`apps`). Use a robot
  account with **Pull Repository** on both projects (under
  **Administration > Robot Accounts**, Harbor 2.2 and later). Download the
  CA from a project's **Repositories** tab with **Registry Certificate**, or
  from `https://harbor.example.com/api/v2.0/systeminfo/getcert`.
- **Nexus, Artifactory, Quay and others:** the mirror is a proxy (remote)
  repository or group for Docker Hub, or a hosted repository you push the
  NKP bundles into. Use its Docker endpoint as the mirror URL, including the
  path if the repository is served under one. Repositories that are served
  on their own port or host name instead of a path work too: use that host
  with no path.

> **Note (inferred):** The URL rules above come from CAREN's source
> (`hosts.toml` template with `override_path`). Registries that expose Docker
> repositories only under a subdomain or port, such as some Nexus and
> Artifactory setups, haven't been tested with this example.

## Step 2: Choose how to apply it

| When | How |
| --- | --- |
| You are creating the cluster with the CLI | [Option A](#option-a-set-it-at-create-time-with-nkp-flags): `--registry-mirror-*` and `--registry-*` flags |
| You keep the cluster as YAML in Git ([Cluster Manifests](../../README.md)) | [Option B](#option-b-add-it-to-an-exported-cluster-manifest): merge the fields into the exported `Cluster` |
| The cluster is already running | [Option C](#option-c-patch-a-running-cluster): patch the live `Cluster` |

### Option A: Set it at create time with nkp flags

Add the registry flags to the `nkp create cluster nutanix` command you would
otherwise run (see [Cluster Manifests, Step 3](../../README.md#step-3-run-the-create-command-with---dry-run)).
It uses the `REGISTRY_USER`, `REGISTRY_PASSWORD` and `registry-ca.crt` from
[Step 1](#step-1-collect-your-registry-details):

```sh
nkp create cluster nutanix \
  --cluster-name "$CLUSTER_NAME" \
  ...your other flags... \
  --registry-mirror-url https://harbor.example.com/dockerhub-proxy \
  --registry-mirror-username "$REGISTRY_USER" \
  --registry-mirror-password "$REGISTRY_PASSWORD" \
  --registry-mirror-cacert registry-ca.crt \
  --registry-url https://harbor.example.com \
  --registry-username "$REGISTRY_USER" \
  --registry-password "$REGISTRY_PASSWORD" \
  --registry-cacert registry-ca.crt
```

With a mirror configured, the `--nutanix-registry-username` and
`--nutanix-registry-password` flags (Nutanix Docker Hub credentials) are
optional when your mirror's Docker Hub proxy authenticates to Docker Hub itself.

Add `--dry-run --output=yaml` first and check what the CLI generated:

```sh
yq 'select(.kind == "Cluster") | .spec.topology.variables[] | select(.name == "clusterConfig")
    | .value | pick(["globalImageRegistryMirror", "imageRegistries"])' "$OUT_DIR/$CLUSTER_NAME.raw.yaml"
yq 'select(.kind == "Secret") | .metadata.name' "$OUT_DIR/$CLUSTER_NAME.raw.yaml"
```

> **Note (inferred):** These flag names are the ones this repo documents for
> NKP 2.19; confirm them with `nkp create cluster nutanix --help` for your
> exact version. The NKP docs don't say what the CLI names the registry
> Secrets it generates, which is why the commands above print them. Whether
> `--registry-url` can be repeated for more than one registry is also not
> documented; use Option B or C to add more.

### Option B: Add it to an exported Cluster manifest

Use this with the [Cluster Manifests](../../README.md)
walkthrough, after the dry run (Step 3) and before you commit (Step 6).

1. Fill in a copy of the Secrets outside Git. Use the `secrets/` folder that
   the Cluster Manifests `.gitignore` excludes, and set `metadata.namespace`
   to the cluster's namespace:

   ```sh
   mkdir -p "$OUT_DIR/secrets"
   cp cluster-manifests/config-examples/external-registries/registry-secrets.yaml "$OUT_DIR/secrets/harbor-registry-secrets.yaml"
   # edit: password, ca.crt (paste the contents of registry-ca.crt), namespace
   ```

   Or create them directly, which avoids hand-editing PEM indentation:

   ```sh
   for s in harbor-mirror-credentials harbor-registry-credentials; do
     kubectl create secret generic "$s" -n "$CLUSTER_NAMESPACE" \
       --from-literal=username="$REGISTRY_USER" \
       --from-literal=password="$REGISTRY_PASSWORD" \
       --from-file=ca.crt=registry-ca.crt \
       --dry-run=client -o yaml \
     | yq '.metadata.labels."clusterctl.cluster.x-k8s.io/move" = ""' \
     > "$OUT_DIR/secrets/$s.yaml"
   done
   ```

2. Merge the two fields into the `Cluster`'s `clusterConfig`:

   ```sh
   export FRAGMENT=cluster-manifests/config-examples/external-registries/clusterconfig-registries.yaml
   yq -i '(select(.kind == "Cluster") | .spec.topology.variables[]
           | select(.name == "clusterConfig") | .value)
          *= (load(strenv(FRAGMENT)) | ... comments = "")' \
     "$OUT_DIR/$CLUSTER_NAME.yaml"

   yq 'select(.kind == "Cluster") | .spec.topology.variables[]
       | select(.name == "clusterConfig") | .value.globalImageRegistryMirror' "$OUT_DIR/$CLUSTER_NAME.yaml"
   ```

   The result looks like
   [`cluster-registries-example.yaml`](./cluster-registries-example.yaml).

3. Commit the `Cluster` change and create the cluster as in
   [Step 7](../../README.md#step-7-create-the-cluster-from-the-committed-files):
   apply the Secrets first, then the cluster objects.

### Option C: Patch a running cluster

1. Create the Secrets on the management cluster, in the cluster's namespace:

   ```sh
   for s in harbor-mirror-credentials harbor-registry-credentials; do
     kubectl --kubeconfig "$MGMT_KUBECONFIG" create secret generic "$s" -n "$CLUSTER_NAMESPACE" \
       --from-literal=username="$REGISTRY_USER" \
       --from-literal=password="$REGISTRY_PASSWORD" \
       --from-file=ca.crt=registry-ca.crt
     kubectl --kubeconfig "$MGMT_KUBECONFIG" label secret "$s" -n "$CLUSTER_NAMESPACE" \
       clusterctl.cluster.x-k8s.io/move=
   done
   ```

2. Find the position of `clusterConfig` in the variables list, then add both
   fields with a JSON patch built from the fragment file:

   ```sh
   export IDX=$(kubectl --kubeconfig "$MGMT_KUBECONFIG" get cluster "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" -o json \
     | jq '.spec.topology.variables | map(.name) | index("clusterConfig")')
   echo "$IDX"     # a number; stop if it prints null

   PATCH=$(yq -o json -I0 '[
     {"op": "add", "path": "/spec/topology/variables/" + strenv(IDX) + "/value/globalImageRegistryMirror", "value": .globalImageRegistryMirror},
     {"op": "add", "path": "/spec/topology/variables/" + strenv(IDX) + "/value/imageRegistries", "value": .imageRegistries}
   ]' cluster-manifests/config-examples/external-registries/clusterconfig-registries.yaml)

   kubectl --kubeconfig "$MGMT_KUBECONFIG" patch cluster "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
     --type=json -p "$PATCH" --dry-run=server
   # if that succeeds, run it again without --dry-run=server
   ```

   `add` replaces the field if it already exists. A JSON patch is used
   because `spec.topology.variables` is a list: a merge patch would replace
   the whole list and drop the other variables.

**This rolls every node.** The settings are written into the kubeadm
bootstrap files, so Cluster API replaces the control plane and worker
machines one by one with new ones that have the registry configuration. Do it
in a maintenance window and watch the rollout:

```sh
nkp describe cluster -c "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" --kubeconfig "$MGMT_KUBECONFIG"
kubectl --kubeconfig "$MGMT_KUBECONFIG" get machines -n "$CLUSTER_NAMESPACE" -w
```

If you keep the cluster in Git, make the same change there (Option B) so
`kubectl diff` stays clean.

## Step 3: Verify

**On a node**, the containerd configuration CAREN wrote (SSH in with the
user and key you set at create time):

```sh
sudo cat /etc/containerd/certs.d/_default/hosts.toml
```

```toml
[host."https://harbor.example.com/v2/dockerhub-proxy"]
  capabilities = ["pull", "resolve"]
  ca = "/etc/containerd/certs.d/harbor.example.com/ca.crt"
  # don't rely on Containerd to add the v2/ suffix
  # there is a bug where it is added incorrectly for mirrors with a path
  override_path = true
```

The CA file is at `/etc/containerd/certs.d/harbor.example.com/ca.crt`, and
the kubelet image credential provider configuration is under
`/etc/kubernetes/image-credential-provider/`.

**Through the mirror.** Run an image from Docker Hub, then look for it in
the mirror repository (in Harbor, **Projects > dockerhub-proxy > Repositories**):

```sh
export KUBECONFIG=~/.kube/$CLUSTER_NAME.conf
kubectl run mirror-test --image=docker.io/library/nginx:1.27 --restart=Never
kubectl wait --for=condition=Ready pod/mirror-test --timeout=2m
kubectl delete pod mirror-test
```

**From the private project**, with no `imagePullSecrets`:

```sh
kubectl run apps-test --image=harbor.example.com/apps/my-app:1.0 --restart=Never
kubectl get pod apps-test
```

If a pull fails, `kubectl describe pod` shows the error. `x509: certificate
signed by unknown authority` means the `ca.crt` is wrong or missing;
`401 Unauthorized` means the robot account name or secret is wrong or lacks
pull access to the project.

## Things to know

- **Namespace and ownership.** The Secrets must be in the same namespace as
  the `Cluster`. CAREN adds an owner reference from the `Cluster` to them, so
  they move with the cluster (`nkp move capi-resources`) and are deleted with
  it. The `clusterctl.cluster.x-k8s.io/move` label makes sure they move even
  before that owner reference is set.
- **One CA per host.** Both Secrets point at `harbor.example.com`, so their
  `ca.crt` values must be identical. CAREN writes one CA file per registry
  host and fails the cluster's topology reconcile if two Secrets give
  different CAs for the same host.
- **No insecure registries.** CAREN doesn't configure `skip_verify`. The registry
  must serve a certificate that's trusted by the node OS or given in `ca.crt`,
  and plain `http://` mirrors aren't a good idea outside a throwaway lab.
- **Credentials precedence.** For images redirected to the mirror, nodes use
  the mirror credentials first (CAREN configures the dynamic credential
  provider with `MirrorCredentialsFirst`).
- **Robot account expiry.** When the robot secret expires or is rotated,
  pulls of images not already on the node fail. Update the `password` in both
  Secrets on the management cluster and check that new nodes pull correctly.

  > **Note (inferred):** CAREN's source shows it builds a combined
  > credentials Secret on the management cluster from these Secrets, and
  > nodes receive it as a bootstrap file. The docs don't say whether an
  > update to your Secret reaches nodes that are already running without a
  > rollout. Test a rotation in the evaluation before relying on it.

## References

- CAREN: [Global Image Registry Mirror](https://nutanix-cloud-native.github.io/cluster-api-runtime-extensions-nutanix/customization/generic/global-mirror/)
  and [Image registries](https://nutanix-cloud-native.github.io/cluster-api-runtime-extensions-nutanix/customization/generic/image-registries/).
- [containerd registry host configuration](https://github.com/containerd/containerd/blob/main/docs/hosts.md),
  including the `_default` mirror for all registries.
- Harbor: [Configure Proxy Cache](https://goharbor.io/docs/main/administration/configure-proxy-cache/)
  and [Create Robot Accounts](https://goharbor.io/docs/main/administration/robot-accounts/).
- NKP 2.19: [Creating Advanced CLI Clusters](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-create-dvanced-cli-clusters-t.html)
  for the registry flags.
