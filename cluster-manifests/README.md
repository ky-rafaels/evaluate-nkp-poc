# Cluster Manifests: Export NKP Cluster YAML with a Dry Run and Keep It in Git

`nkp create cluster nutanix` can do two things: build a cluster on Nutanix
AHV through Prism Central, or print the Cluster API (CAPI) objects it *would*
create. This walkthrough uses the second mode. You run the create command with
`--dry-run --output=yaml`, review the manifests, take the secrets out, commit
the result to Git, and then create the cluster from the committed files.

This is how most teams run NKP in production. The cluster definition becomes a
reviewed, versioned file instead of a long command line in someone's shell
history, and day-2 changes (scaling, upgrades, new node pools) become pull
requests against that file.

> Written against **NKP 2.17**. The core flags (`--dry-run`, `--output=yaml`,
> `--output-directory`) have been stable across DKP/NKP 2.x and work the same
> way for every provider. Run `nkp create cluster nutanix --help` on your own
> CLI to confirm flag names for your version. Where this guide goes beyond the
> Nutanix docs, it says so in a **Note (inferred)** callout.

## What is in this folder

The files here were captured from the lab that the other walkthroughs in this
repo run against. That lab uses **pre-provisioned** hosts rather than Nutanix
VMs, so the cluster files are a reference for what raw dry-run output looks
like and how the folder is laid out. The process in this guide is the same for
both providers; only the create flags and some object kinds differ (see
[Pre-provisioned clusters](#pre-provisioned-clusters)).

| Path | What it is |
| --- | --- |
| [`00-common/coredns.yaml`](./00-common/coredns.yaml) | CoreDNS `Corefile` with static `hosts` entries for the lab registry, Gitea and Keycloak. Applied to both clusters. |
| [`01-mgmt-cluster/nkp-2-17.yaml`](./01-mgmt-cluster/nkp-2-17.yaml) | Dry-run output for the self-managed **management cluster** `nkp-2-17` (namespace `default`). |
| [`01-mgmt-cluster/mgmt-preprovisioned_inventory.yaml`](./01-mgmt-cluster/mgmt-preprovisioned_inventory.yaml) | Host inventory for the management cluster (pre-provisioned only). |
| [`01-mgmt-cluster/kommander-install.conf`](./01-mgmt-cluster/kommander-install.conf) | Kommander `Installation` config: which platform apps are enabled on the management cluster. |
| [`01-mgmt-cluster/metallb.yaml`](./01-mgmt-cluster/metallb.yaml) | MetalLB `IPAddressPool` (`192.168.1.30-40`) and `L2Advertisement`. |
| [`01-mgmt-cluster/bootstrap-config.conf`](./01-mgmt-cluster/bootstrap-config.conf) | Kubeconfig for the temporary KIND bootstrap cluster. See [Secrets already in this folder](#secrets-already-in-this-folder). |
| `01-mgmt-cluster/{auth,dex,gitea,image-registry}/` | Platform add-ons applied after the cluster is up (Dex connector, CA overrides, Gitea, in-cluster registry). |
| [`02-sn-cluster-1/workload-nkp-2-17.yaml`](./02-sn-cluster-1/workload-nkp-2-17.yaml) | Dry-run output for the **workload cluster** `nkp-workload-1`, created in the `edge-clusters` workspace namespace and using a registry mirror. |
| [`02-sn-cluster-1/worker-preprovisioned-inventory.yaml`](./02-sn-cluster-1/worker-preprovisioned-inventory.yaml) | Host inventory for `nkp-workload-1` (pre-provisioned only). |
| [`02-sn-cluster-1/metallb.yaml`](./02-sn-cluster-1/metallb.yaml) | MetalLB pool (`192.168.1.19-29`) for the workload cluster. |

A Nutanix cluster you export with this guide goes in a new folder next to
these, for example `cluster-manifests/03-nutanix-cluster/`.

### What a Nutanix dry run produces

The output is a multi-document YAML stream. For the Nutanix provider expect:

| Kind | Purpose |
| --- | --- |
| `Cluster` | The CAPI cluster. In recent NKP releases it points at an NKP `ClusterClass`, and almost every setting (Prism Central endpoint, control plane VIP, VM sizes, subnets, images, CSI storage container, registry mirror) is a variable under `spec.topology`. Control plane and worker replica counts are under `spec.topology.controlPlane` and `spec.topology.workers.machineDeployments`. |
| `Secret` | Prism Central credentials, the etcd encryption key, and registry credentials if you passed them. |
| `ConfigMap`, `ClusterResourceSet` (some releases) | Add-ons installed into the new cluster at boot. |

> **Note (inferred):** The exact object list depends on the NKP release. Older
> releases emitted separate `NutanixCluster`, `NutanixMachineTemplate`,
> `KubeadmControlPlane` and `MachineDeployment` objects instead of a
> topology-based `Cluster`. Run the `yq ea '.kind'` command in
> [Step 4](#step-4-review-the-manifests) to see what your CLI produced.

Everything except the `Secret` objects is safe to keep in Git.

## Prerequisites

- The `nkp` CLI matching your NKP version, and `kubectl`.
- [`yq` v4](https://github.com/mikefarah/yq) (the Go version by mikefarah) for
  the sanitizing steps. The Python `yq` wrapper has a different syntax and will
  not run these commands.
- A Git repository you can push to. This guide uses this repo.
- Prism Central details: endpoint, a user that can create VMs, the Prism
  Element cluster name, a subnet, a storage container for CSI, and an NKP node
  OS image uploaded to Prism Central (for example one built with
  `nkp create image nutanix`).
- Free IPs on that subnet: one for the control plane VIP and a range for
  `LoadBalancer` Services.
- An SSH **public** key to put on the nodes. The Nutanix provider only needs
  the public key, so no private key ends up in the manifests.
- For a **workload cluster**: a kubeconfig for the management cluster, and the
  workspace namespace you want the cluster to land in.

  ```sh
  export MGMT_KUBECONFIG=~/.kube/mgmt.conf
  kubectl --kubeconfig "$MGMT_KUBECONFIG" get workspaces
  ```

## Step 1: Choose a folder layout

Keep one folder per cluster, numbered in the order they are built. This repo
uses:

```
cluster-manifests/
├── 00-common/            # config applied to every cluster
├── 01-mgmt-cluster/      # management cluster + its platform add-ons
├── 02-sn-cluster-1/      # first workload cluster
└── 03-nutanix-cluster/   # the cluster you export with this guide
```

Add a `.gitignore` in your repo so raw, unsanitized output can never be
committed by accident. Write the raw dry run to a `*.raw.yaml` file, and keep
secret material in a `secrets/` folder:

```gitignore
# .gitignore
*.raw.yaml
**/secrets/
*.conf.local
```

## Step 2: Set variables for the cluster

Use environment variables so the command is easy to re-run and nothing
sensitive ends up in your shell history or in the repo.

```sh
export CLUSTER_NAME=nkp-nutanix-1
export CLUSTER_NAMESPACE=edge-clusters            # workspace namespace; omit for the mgmt cluster
export OUT_DIR=cluster-manifests/03-nutanix-cluster
mkdir -p "$OUT_DIR"

# Prism Central
export NUTANIX_USER=admin                         # never commit
export NUTANIX_PASSWORD='...'                     # keep in single quotes; never commit
export NUTANIX_ENDPOINT=pc.example.com
export NUTANIX_PORT=9440
export NUTANIX_PE_CLUSTER=pe-cluster-1            # Prism Element cluster name
export NUTANIX_SUBNET=vm-subnet-1
export NUTANIX_STORAGE_CONTAINER=default-container
export NKP_IMAGE=nkp-rocky-9.x-release-1.xx.x     # image name in Prism Central

# Networking
export CONTROL_PLANE_VIP=10.0.0.50
export LB_IP_RANGE=10.0.0.60-10.0.0.70

export SSH_PUBLIC_KEY_FILE=~/.ssh/nkp-lab.pub
```

## Step 3: Run the create command with `--dry-run`

Take the exact command you would use to build the cluster and add
`--dry-run --output=yaml`. Redirect stdout to a `*.raw.yaml` file that your
`.gitignore` excludes.

```sh
nkp create cluster nutanix \
  --cluster-name "$CLUSTER_NAME" \
  --namespace "$CLUSTER_NAMESPACE" \
  --endpoint "https://$NUTANIX_ENDPOINT:$NUTANIX_PORT" \
  --control-plane-endpoint-ip "$CONTROL_PLANE_VIP" \
  --control-plane-prism-element-cluster "$NUTANIX_PE_CLUSTER" \
  --control-plane-subnets "$NUTANIX_SUBNET" \
  --control-plane-vm-image "$NKP_IMAGE" \
  --worker-prism-element-cluster "$NUTANIX_PE_CLUSTER" \
  --worker-subnets "$NUTANIX_SUBNET" \
  --worker-vm-image "$NKP_IMAGE" \
  --csi-storage-container "$NUTANIX_STORAGE_CONTAINER" \
  --kubernetes-service-load-balancer-ip-range "$LB_IP_RANGE" \
  --ssh-public-key-file "$SSH_PUBLIC_KEY_FILE" \
  --kubeconfig "$MGMT_KUBECONFIG" \
  --dry-run \
  --output=yaml \
  > "$OUT_DIR/$CLUSTER_NAME.raw.yaml"
```

The CLI reads `NUTANIX_USER` and `NUTANIX_PASSWORD` from the environment and
writes them into a credentials `Secret` in the output. That is why the output
goes to a `*.raw.yaml` file first.

Common additions:

| Need | Flags |
| --- | --- |
| Pull images through a registry mirror (as `02-sn-cluster-1` does) | `--registry-mirror-url`, plus `--registry-mirror-username` / `--registry-mirror-password` if it needs a login |
| Self-signed Prism Central certificate (lab only) | `--insecure` |
| Node counts and sizes | `--control-plane-replicas`, `--worker-replicas`, and the `--control-plane-*` / `--worker-*` vCPU, memory and disk flags |
| The **management cluster** | Drop `--kubeconfig` and `--namespace`. When you build it for real, add `--self-managed`, which moves the CAPI objects into the new cluster after it is up. |

> **Note (inferred):** These flag names come from the NKP 2.x
> `nkp create cluster nutanix` CLI reference and public NKP walkthroughs, not
> from a run against NKP 2.17 for this guide. Some names (subnets, images,
> sizing) have changed between releases. Confirm them with
> `nkp create cluster nutanix --help` before you run the command.

### Optional: one file per object

Add `--output-directory` to have the CLI write each object to its own file
instead of one long stream:

```sh
nkp create cluster nutanix ... --dry-run --output=yaml --output-directory="$OUT_DIR/raw"
```

Separate files make pull request diffs easier to read and let you leave the
`Secret` files out by name. If you already have a single file, `yq` can split
it the same way:

```sh
mkdir -p "$OUT_DIR/split" && cd "$OUT_DIR/split"
yq -s '(.kind | downcase) + "-" + .metadata.name' "../$CLUSTER_NAME.raw.yaml"
# -> cluster-nkp-nutanix-1.yml, secret-nkp-nutanix-1-pc-credentials.yml, ...
```

> **Note (inferred):** The exact file names `--output-directory` produces are
> not documented. Check the directory before writing `.gitignore` rules that
> depend on them.

## Step 4: Review the manifests

Before anything is committed, read the output. Count what you got:

```sh
yq ea '.kind' "$OUT_DIR/$CLUSTER_NAME.raw.yaml" | grep -v '^---' | sort | uniq -c
```

Then look at the cluster definition. With a topology-based `Cluster`, one
command shows nearly every setting:

```sh
yq 'select(.kind == "Cluster") | .spec' "$OUT_DIR/$CLUSTER_NAME.raw.yaml"
```

Check the values that are easy to get wrong and hard to change later:

| Check | Where to look |
| --- | --- |
| Pod and service CIDRs don't overlap your network | `spec.clusterNetwork` |
| Kubernetes version | `spec.topology.version` |
| Control plane replica count | `spec.topology.controlPlane.replicas` |
| Worker pools and replica counts | `spec.topology.workers.machineDeployments` |
| Prism Central URL, control plane VIP | `spec.topology.variables` → `clusterConfig` (`nutanix.prismCentralEndpoint`, `nutanix.controlPlaneEndpoint`) |
| Prism Element cluster, subnet, image, VM size | the `nutanix.machineDetails` blocks for the control plane and each worker pool |
| Namespace matches the target workspace | `yq '.metadata.namespace' FILE \| grep -v '^---' \| sort -u` |

> **Note (inferred):** The variable paths follow the open source
> [CAPI runtime extensions for Nutanix](https://nutanix-cloud-native.github.io/cluster-api-runtime-extensions-nutanix/customization/nutanix/)
> that NKP's ClusterClass is built on. NKP may nest them slightly
> differently; the `yq ... | .spec` command above shows the real structure.

This is also the moment to make changes the CLI has no flag for, such as
extra API server arguments, node labels or a second worker pool. Edit the YAML
directly; that edit is now part of the reviewed record.

## Step 5: Sanitize the secrets

List every `Secret` in the output and what keys it holds:

```sh
yq 'select(.kind == "Secret") | .metadata.name + " -> " + ((.data // .stringData) | keys | join(","))' \
  "$OUT_DIR/$CLUSTER_NAME.raw.yaml" | grep -v '^---'
```

Expect secrets like these:

| Secret | Contains | Why it matters |
| --- | --- | --- |
| `<cluster>-pc-credentials` | Prism Central user and password used by CAPI | Infrastructure admin access to your Nutanix environment. |
| `<cluster>-pc-credentials-for-csi` | Prism credentials used by the Nutanix CSI driver | Same as above. |
| `<cluster>-etcd-encryption-config` | The AES key that encrypts Secrets at rest in etcd | Anyone with it can read the cluster's Secrets from an etcd backup. |
| Registry credential secrets | Registry mirror user and password | Only present if you passed `--registry-mirror-username/password`. |

> **Note (inferred):** Secret names vary by release. Trust the `yq` listing
> above over this table.

`data:` values are only base64-encoded, not encrypted. Treat them as plain text.

Split the file into a non-secret part for Git and a secret part kept outside it:

```sh
RAW="$OUT_DIR/$CLUSTER_NAME.raw.yaml"
mkdir -p "$OUT_DIR/secrets"

yq ea 'select(.kind != "Secret")' "$RAW" > "$OUT_DIR/$CLUSTER_NAME.yaml"
yq ea 'select(.kind == "Secret")' "$RAW" > "$OUT_DIR/secrets/$CLUSTER_NAME-secrets.yaml"

grep -c '^kind: Secret' "$OUT_DIR/$CLUSTER_NAME.yaml"   # expect 0
```

The `Cluster` still refers to the secrets by name (for example the
Prism Central credentials `secretRef`), so the names must stay the same when
you recreate them.

Pick one way to keep the secret part:

1. **Don't store it; recreate it at apply time.** Simplest for an evaluation.
   Keep the `secrets/` file locally (it is git-ignored) and apply it just
   before the cluster objects in Step 7. Keep a copy of the etcd encryption
   key somewhere safe (a password manager or vault) once the cluster exists.
   Re-running the dry run generates a *new* key, so the file from this run is
   the only copy that matches the cluster.

2. **Encrypt it with SOPS and commit the encrypted file.** The management
   cluster in this repo already has SOPS support configured
   (`ageEncryptionSecretName: sops-age` in
   [`kommander-install.conf`](./01-mgmt-cluster/kommander-install.conf)), so
   Flux can decrypt it if you later deliver these manifests with GitOps:

   ```sh
   sops --encrypt --age "$AGE_PUBLIC_KEY" \
     --encrypted-regex '^(data|stringData)$' \
     "$OUT_DIR/secrets/$CLUSTER_NAME-secrets.yaml" \
     > "$OUT_DIR/$CLUSTER_NAME-secrets.enc.yaml"
   ```

3. **Store it in an external vault** and sync it with External Secrets
   Operator, which is also enabled in `kommander-install.conf`
   (`external-secrets: enabled: true`). Commit only the `ExternalSecret`
   objects. This is the best fit for Prism Central credentials, which are
   usually rotated on a schedule.

Finally, take out environment-specific values you don't want published, such
as real IPs or internal hostnames, if this repo is shared outside your team.

## Step 6: Commit to Git

Check that nothing sensitive is staged, then commit. A secret scanner such as
[gitleaks](https://github.com/gitleaks/gitleaks) catches what a `grep` misses.

```sh
git checkout -b clusters/$CLUSTER_NAME
git add "$OUT_DIR/$CLUSTER_NAME.yaml"
git status --short                                   # no *.raw.yaml, no secrets/

git diff --cached | grep -nE 'kind: Secret|PRIVATE KEY|password' || echo "clean"
gitleaks git --staged --no-banner                    # optional, recommended

git commit -m "Add $CLUSTER_NAME cluster manifests (NKP 2.17 dry run)"
git push -u origin clusters/$CLUSTER_NAME
```

Open a pull request so a second person reviews the cluster definition before
it is built. Note the NKP CLI version in the commit message or PR: manifests
from one release are not guaranteed to apply cleanly with another.

## Step 7: Create the cluster from the committed files

Once the PR is merged, build the cluster from Git rather than re-running the
CLI with flags.

**Workload cluster**, against the management cluster:

```sh
git pull
# 1. secrets first (option 1 above, or decrypt option 2)
kubectl --kubeconfig "$MGMT_KUBECONFIG" -n "$CLUSTER_NAMESPACE" apply -f "$OUT_DIR/secrets/$CLUSTER_NAME-secrets.yaml"
# 2. then the cluster objects
kubectl --kubeconfig "$MGMT_KUBECONFIG" create -f "$OUT_DIR/$CLUSTER_NAME.yaml"

# watch it come up: VMs appear in Prism Central within a few minutes
nkp describe cluster -c "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" --kubeconfig "$MGMT_KUBECONFIG"
kubectl --kubeconfig "$MGMT_KUBECONFIG" -n "$CLUSTER_NAMESPACE" wait \
  --for=condition=ControlPlaneReady "clusters/$CLUSTER_NAME" --timeout=30m
```

Because it was created in a workspace namespace, NKP attaches the cluster to
that workspace automatically, and it shows up in the NKP UI.

Get its kubeconfig:

```sh
nkp get kubeconfig -c "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
  --kubeconfig "$MGMT_KUBECONFIG" > ~/.kube/$CLUSTER_NAME.conf
kubectl --kubeconfig ~/.kube/$CLUSTER_NAME.conf get nodes
```

The Nutanix provider configures the `LoadBalancer` IP range and the Nutanix
CSI storage class from the flags you passed, so there is no separate MetalLB
file to apply as there is for the pre-provisioned clusters in this folder.

**Management cluster:** the CLI creates a temporary KIND bootstrap cluster,
creates the cluster there, then moves the CAPI objects into the new cluster
(`--self-managed`). To build it from committed files, create the bootstrap
cluster yourself and apply the files to it:

```sh
nkp create bootstrap
kubectl apply -f "$OUT_DIR/secrets/$CLUSTER_NAME-secrets.yaml"
kubectl create -f "$OUT_DIR/$CLUSTER_NAME.yaml"
# wait for the cluster, then:
nkp get kubeconfig -c "$CLUSTER_NAME" > ~/.kube/mgmt.conf
nkp move capi-resources --to-kubeconfig ~/.kube/mgmt.conf
nkp delete bootstrap
nkp install kommander --installer-config cluster-manifests/01-mgmt-cluster/kommander-install.conf \
  --kubeconfig ~/.kube/mgmt.conf
```

> **Note (inferred):** The manual bootstrap and `move` sequence follows the
> documented DKP/NKP flow; confirm subcommand names with `nkp --help` for your
> release. For an evaluation, running `nkp create cluster nutanix ...
> --self-managed` with the same flags you used for the dry run is simpler and
> gives the same result. The committed file is then your record of what was
> built.

## Step 8: Make day-2 changes through Git

From now on, the committed YAML is the source of truth.

1. Edit the manifest in a branch, for example raise a worker pool's
   `replicas` under `spec.topology.workers.machineDeployments`, or change
   `spec.topology.version` for a Kubernetes upgrade.
2. Open a PR and review the diff.
3. After merge, apply the change to the management cluster:

   ```sh
   kubectl --kubeconfig "$MGMT_KUBECONFIG" apply -f "$OUT_DIR/$CLUSTER_NAME.yaml"
   ```

To check whether the live cluster has drifted from Git:

```sh
kubectl --kubeconfig "$MGMT_KUBECONFIG" diff -f "$OUT_DIR/$CLUSTER_NAME.yaml"
```

The next step is to let Flux apply this folder to the management cluster for
you, the same way [Projects and GitOps](../projects-and-gitops/README.md)
delivers apps.

## Pre-provisioned clusters

The clusters already in this folder were built on pre-provisioned hosts. The
process is the same; only these parts differ:

- **Create command:** `nkp create cluster preprovisioned` with
  `--control-plane-endpoint-host`, `--pre-provisioned-inventory-file` (for
  example [`02-sn-cluster-1/worker-preprovisioned-inventory.yaml`](./02-sn-cluster-1/worker-preprovisioned-inventory.yaml))
  and `--ssh-private-key-file`, plus the same `--dry-run --output=yaml`.
- **Objects:** separate `KubeadmControlPlane`, `MachineDeployment`,
  `PreprovisionedCluster`, `PreprovisionedMachineTemplate` and
  `PreprovisionedInventory` objects instead of a topology-based `Cluster`.
- **Secrets:** a `<cluster>-ssh-key` Secret holding the nodes' SSH
  **private** key, and `containerd-configuration` Secrets for the registry
  mirror, instead of Prism Central credentials.
- **Add-ons:** MetalLB pools (`metallb.yaml`) are applied after the cluster is
  up.

## Secrets already in this folder

The two pre-provisioned dry-run files in this folder were committed
**before** sanitizing, so they still include their `Secret` objects: the etcd
encryption keys and the SSH private key for the lab nodes.
`01-mgmt-cluster/bootstrap-config.conf` is a kubeconfig with a client
certificate and key for the KIND bootstrap cluster, which is deleted after the
management cluster is built.

They are kept so you can see exactly what raw dry-run output looks like. They
belong to a disposable lab. **Do not reuse these keys, and do not commit files
like these for any cluster you keep.** Removing a secret in a later commit
does not remove it from Git history, so if you commit one by mistake, rotate it
(new credentials, new keys) rather than relying on deleting the file.

## References

- NKP documentation on the Nutanix portal: *Creating a Nutanix cluster* and the
  `nkp create cluster nutanix` CLI reference (requires a portal login).
- [CAPI runtime extensions for Nutanix: cluster customization](https://nutanix-cloud-native.github.io/cluster-api-runtime-extensions-nutanix/customization/nutanix/):
  the topology variables a Nutanix `Cluster` uses.
- [Cluster API concepts](https://cluster-api.sigs.k8s.io/user/concepts) and
  [ClusterClass](https://cluster-api.sigs.k8s.io/tasks/experimental-features/cluster-class/).
- [yq v4](https://mikefarah.gitbook.io/yq/) and
  [SOPS](https://github.com/getsops/sops).
