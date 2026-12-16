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

> Checked against the **NKP 2.19** documentation (*Creating the NKP
> Management Cluster using CLI*, *Creating Advanced CLI Clusters*,
> *Pre-provisioned: Output Directory YAML*, *Making the New Cluster
> Self-Managed*). NKP 2.19 installs Kubernetes 1.36 by default and uses
> Cilium as the default CNI. Run `nkp create cluster nutanix --help` on your
> own CLI to confirm flag names for your exact version. Where this guide goes
> beyond the Nutanix docs, it says so in a **Note (inferred)** callout.

## What is in this folder

| Path | What it is |
| --- | --- |
| [`00-mgmt-cluster/dex/ca-overrides.yaml`](./00-mgmt-cluster/dex/ca-overrides.yaml) | A Dex overrides `ConfigMap` for the management cluster that mounts the lab Keycloak CA, so Dex trusts a Keycloak IdP with a self-signed certificate. |
| [`config-examples/external-registries/`](./config-examples/external-registries/README.md) | **Configuration example: external registries.** Adds a Harbor registry to a cluster as a global image registry mirror (`globalImageRegistryMirror`) and a private image registry (`imageRegistries`), with placeholder credential and CA `Secret`s. Set it with `nkp` flags at create time, merge it into the exported `Cluster` in [Step 4](#step-4-review-the-manifests), or patch a running cluster. |

The cluster you export with this guide goes in a folder next to it, for
example `cluster-manifests/01-nutanix-cluster/`.

### What a Nutanix dry run produces

The output is a multi-document YAML stream. For the Nutanix provider expect:

| Kind | Purpose |
| --- | --- |
| `Cluster` | The CAPI cluster. On Nutanix it points at an NKP `ClusterClass`, and almost every setting (Prism Central endpoint, control plane VIP, VM sizes, subnets, images, CSI storage container, registry mirror) is a variable under `spec.topology`. Control plane and worker replica counts are under `spec.topology.controlPlane` and `spec.topology.workers.machineDeployments`. |
| `Secret` | Prism Central credentials (for CAPI, CSI and the Prism Central onboarding agent), the etcd encryption key, and registry credentials if you passed them. |
| `ConfigMap`, `ClusterResourceSet` (some releases) | Add-ons installed into the new cluster at boot. |

NKP 2.19 calls Nutanix (and EKS) clusters *ClusterClass-based clusters*: they
are the ones that get per-cluster upgrades from the UI. Run the
`yq ea '.kind'` command in [Step 4](#step-4-review-the-manifests) to see
exactly what your CLI produced.

Everything except the `Secret` objects is safe to keep in Git.

## Prerequisites

- The `nkp` CLI matching your NKP version (`nkp version`), `kubectl` 1.36.x
  for NKP 2.19, and Docker or Podman for the bootstrap cluster.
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
- An SSH **public** key and a user name to put on the nodes (optional). The
  Nutanix provider only needs the public key, so no private key ends up in the
  manifests.
- For a connected cluster that doesn't use a registry mirror: a Nutanix
  Docker Hub user name and access token. NKP 2.19 pulls its platform images
  from `docker.io/nutanix` with them (see *Generating a Docker Hub Access
  Token* in the NKP docs).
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
├── 00-mgmt-cluster/      # management cluster + its platform add-ons
├── 01-nutanix-cluster/   # the workload cluster you export with this guide
└── config-examples/      # settings to merge into an exported Cluster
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
export OUT_DIR=cluster-manifests/01-nutanix-cluster
mkdir -p "$OUT_DIR"

# Prism Central
export NUTANIX_USER=admin                         # never commit
export NUTANIX_PASSWORD='...'                     # keep in single quotes; never commit
export NUTANIX_ENDPOINT=https://pc.example.com:9440   # host, host:port, or URL
export NUTANIX_PE_CLUSTER=pe-cluster-1            # Prism Element cluster name
export NUTANIX_SUBNET=vm-subnet-1
export NUTANIX_STORAGE_CONTAINER=default-container  # must be on that PE cluster
export NKP_IMAGE=nkp-rocky-9.8-release-1.36.x     # image name in Prism Central

# Networking
export CONTROL_PLANE_VIP=10.0.0.50                # static, outside DHCP/IPAM
export LB_IP_RANGE=10.0.0.60-10.0.0.70            # the NKP UI uses the first IP
export POD_CIDR=192.168.0.0/16                    # NKP default; can't change later
export SERVICE_CIDR=10.96.0.0/12                  # NKP default; can't change later

export SSH_USERNAME=nutanix
export SSH_PUBLIC_KEY_FILE=~/.ssh/nkp-lab.pub

# Nutanix Docker Hub credentials (connected clusters without a mirror)
export NUTANIX_REGISTRY_USERNAME=...              # never commit
export NUTANIX_REGISTRY_PASSWORD='...'            # access token; never commit
```

## Step 3: Run the create command with `--dry-run`

Take the exact command you would use to build the cluster and add
`--dry-run --output=yaml`. Redirect stdout to a `*.raw.yaml` file that your
`.gitignore` excludes.

```sh
nkp create cluster nutanix \
  --cluster-name "$CLUSTER_NAME" \
  --namespace "$CLUSTER_NAMESPACE" \
  --endpoint "$NUTANIX_ENDPOINT" \
  --control-plane-endpoint-ip "$CONTROL_PLANE_VIP" \
  --control-plane-prism-element-cluster "$NUTANIX_PE_CLUSTER" \
  --control-plane-subnets "$NUTANIX_SUBNET" \
  --control-plane-vm-image "$NKP_IMAGE" \
  --worker-prism-element-cluster "$NUTANIX_PE_CLUSTER" \
  --worker-subnets "$NUTANIX_SUBNET" \
  --worker-vm-image "$NKP_IMAGE" \
  --csi-storage-container "$NUTANIX_STORAGE_CONTAINER" \
  --kubernetes-service-load-balancer-ip-range "$LB_IP_RANGE" \
  --kubernetes-pod-network-cidr "$POD_CIDR" \
  --kubernetes-service-cidr "$SERVICE_CIDR" \
  --ssh-username "$SSH_USERNAME" \
  --ssh-public-key-file "$SSH_PUBLIC_KEY_FILE" \
  --nutanix-registry-username "$NUTANIX_REGISTRY_USERNAME" \
  --nutanix-registry-password "$NUTANIX_REGISTRY_PASSWORD" \
  --kubeconfig "$MGMT_KUBECONFIG" \
  --dry-run \
  --output=yaml \
  > "$OUT_DIR/$CLUSTER_NAME.raw.yaml"
```

The CLI reads `NUTANIX_USER` and `NUTANIX_PASSWORD` from the environment and
writes them into credentials `Secret`s in the output, along with any registry
credentials you passed. That is why the output goes to a `*.raw.yaml` file
first. `--namespace` must be the workspace namespace the cluster belongs to.

Common additions:

| Need | Flags |
| --- | --- |
| Pull images through a registry mirror | `--registry-mirror-url`, plus `--registry-mirror-username` / `--registry-mirror-password` / `--registry-mirror-cacert` as needed. With a mirror, the `--nutanix-registry-*` flags are optional. For a worked Harbor example, see the [external registries configuration example](./config-examples/external-registries/README.md). |
| Air-gapped | `--airgapped` and either `--bundle <image bundles>` or the registry mirror flags (not both); leave out `--nutanix-registry-*` |
| Authenticate to another registry, or raise Docker Hub pull limits | `--registry-url`, `--registry-username`, `--registry-password`, `--registry-cacert` |
| Prism Central with a self-signed certificate | `--additional-trust-bundle <base64 CA cert>` (preferred), or `--insecure` for a lab |
| Reach the API server from outside the node subnet (for example a floating IP) | `--control-plane-external-endpoint <IP or DNS name>` |
| Custom NTP servers (required air-gapped) | `--ntp-servers=ntp1.example.com,ntp2.example.com` |
| Don't register the cluster in Prism Central | `--onboard-to-prism-central=false` |
| GPU or special-hardware workers | `--worker-vm-profile <Prism Central VM profile>` |
| HTTP proxy | `--http-proxy`, `--https-proxy`, `--no-proxy` |
| FIPS | `--fips` (the VM image must be built with FIPS) |
| Node counts and sizes | `--control-plane-replicas`, `--worker-replicas`, and the `--control-plane-*` / `--worker-*` vCPU, memory and disk flags |
| The **management cluster** | Drop `--kubeconfig` and `--namespace`, and add `--self-managed`, which moves the CAPI objects into the new cluster after it is up. |

> **Note (inferred):** The NKP 2.19 docs show these flags for creating a
> management cluster. The replica and sizing flags aren't in that example;
> confirm their names with `nkp create cluster nutanix --help`.

`nkp create cluster` runs preflight checks against Prism Central (for example
that the VM image exists). Skip one only when the check itself is wrong, with
`--skip-preflight-checks=<CheckName>`.

### Optional: one file per object

Add `--output-directory` to have the CLI write each object to its own file
instead of one long stream:

```sh
mkdir -p "$OUT_DIR/raw"     # the directory must already exist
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

The NKP 2.19 docs confirm the shape: settings live in
`spec.topology.variables`, in the variable named `clusterConfig` (for example
`clusterConfig.addons.cni` for the Cilium CNI in *Creating a Nutanix Cluster
With Custom Cilium Configuration*).

> **Note (inferred):** The field names inside `clusterConfig` follow the open
> source [CAPI runtime extensions for Nutanix](https://nutanix-cloud-native.github.io/cluster-api-runtime-extensions-nutanix/customization/nutanix/)
> that NKP's ClusterClass is built on. The `yq ... | .spec` command above
> shows the real structure.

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
| `<cluster>-pc-credentials-for-konnector-agent` | Prism credentials for the agent that onboards the cluster to Prism Central | Same as above. |
| `<cluster>-etcd-encryption-config` | The AES key that encrypts Secrets at rest in etcd | Anyone with it can read the cluster's Secrets from an etcd backup. |
| Registry credential secrets | Registry mirror, registry or Nutanix Docker Hub user and password | Only present if you passed those flags. |

The three `pc-credentials` names are the ones the NKP 2.19 *Updating Prism
Central Credentials* page uses. The `konnector-agent` Secret is documented for
management clusters; trust the `yq` listing above for the rest.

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

2. **Encrypt it with SOPS and commit the encrypted file.** Flux can decrypt
   SOPS files with an age key if you later deliver these manifests with
   GitOps:

   ```sh
   sops --encrypt --age "$AGE_PUBLIC_KEY" \
     --encrypted-regex '^(data|stringData)$' \
     "$OUT_DIR/secrets/$CLUSTER_NAME-secrets.yaml" \
     > "$OUT_DIR/$CLUSTER_NAME-secrets.enc.yaml"
   ```

3. **Store it in an external vault** and sync it with External Secrets
   Operator. Commit only the `ExternalSecret` objects. This is the best fit
   for Prism Central credentials, which are usually rotated on a schedule.

   > **Note (inferred):** Neither SOPS decryption for NKP's Flux nor External
   > Secrets Operator appears in the NKP 2.19 platform application tables, so
   > check what your installation offers (`nkp install kommander --init`
   > shows the configurable applications) before relying on either.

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

git commit -m "Add $CLUSTER_NAME cluster manifests (NKP 2.19 dry run)"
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
  --for=condition=Available=True "clusters/$CLUSTER_NAME" --timeout=30m
```

If you used `--output-directory`, apply the folder instead:
`kubectl create -f "$OUT_DIR/raw/"` (after moving the Secret files out of it).

You can also do this step in the NKP UI: in the workspace, choose **Actions >
Add Cluster > Upload YAML to Create a Cluster** and paste the committed file.
Apply the secrets with `kubectl` first.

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
file to apply as there is for pre-provisioned clusters.

**Management cluster:** the CLI creates a temporary KIND bootstrap cluster,
creates the cluster there, then moves the CAPI objects into the new cluster
(`--self-managed`). To build it from committed files, create the bootstrap
cluster yourself and apply the files to it:

```sh
nkp create bootstrap --kubeconfig $HOME/.kube/config
kubectl apply -f "$OUT_DIR/secrets/$CLUSTER_NAME-secrets.yaml"
kubectl create -f "$OUT_DIR/$CLUSTER_NAME.yaml"
kubectl wait --for=condition=Available=True "clusters/$CLUSTER_NAME" --timeout=30m

# pivot: run the CAPI controllers in the new cluster and move the objects there
nkp get kubeconfig -c "$CLUSTER_NAME" > ~/.kube/mgmt.conf
nkp create capi-components --kubeconfig ~/.kube/mgmt.conf
nkp move capi-resources --to-kubeconfig ~/.kube/mgmt.conf
nkp delete bootstrap --kubeconfig $HOME/.kube/config

# install the platform (Kommander) from a reviewed config file
nkp install kommander --init > kommander.yaml        # then edit and commit it
nkp install kommander --installer-config kommander.yaml --kubeconfig ~/.kube/mgmt.conf
```

This is the documented NKP 2.19 sequence for making a cluster self-managed
(shown in the docs for pre-provisioned clusters; the commands are the same for
every provider). For an evaluation, running `nkp create cluster nutanix ...
--self-managed` with the same flags you used for the dry run is simpler and
gives the same result. The committed file is then your record of what was
built.

## Step 8: Make day-2 changes through Git

From now on, the committed YAML is the source of truth.

1. Edit the manifest in a branch, for example raise a worker pool's
   `replicas` under `spec.topology.workers.machineDeployments`, or add a
   worker pool.
2. Open a PR and review the diff.
3. After merge, apply the change to the management cluster:

   ```sh
   kubectl --kubeconfig "$MGMT_KUBECONFIG" apply -f "$OUT_DIR/$CLUSTER_NAME.yaml"
   ```

For **NKP version upgrades**, use the NKP upgrade workflow (the UI or the
CLI) instead of editing `spec.topology.version` by hand. In NKP 2.19 it
upgrades the cluster's platform applications first, then Kubernetes and the
cluster infrastructure, and the management cluster must be upgraded first.
Re-export the manifest afterwards and commit it, so Git matches the cluster
again.

To check whether the live cluster has drifted from Git:

```sh
kubectl --kubeconfig "$MGMT_KUBECONFIG" diff -f "$OUT_DIR/$CLUSTER_NAME.yaml"
```

The next step is to let Flux apply this folder to the management cluster for
you, the same way [Projects and GitOps](../projects-and-gitops/README.md)
delivers apps.

## Pre-provisioned clusters

The process is the same for clusters built on pre-provisioned hosts; only
these parts differ:

- **Create command:** `nkp create cluster preprovisioned` with
  `--control-plane-endpoint-host` (and `--virtual-ip-interface` for a
  kube-vip VIP), `--override-secret-name` if you use overrides, and the same
  `--dry-run --output=yaml`. The hosts are defined beforehand in
  `PreprovisionedInventory` objects whose names match the cluster name.
- **Objects:** separate `KubeadmControlPlane`, `MachineDeployment`,
  `PreprovisionedCluster` and `PreprovisionedMachineTemplate` objects instead
  of a topology-based `Cluster`.
- **Secrets:** a `<cluster>-ssh-key` Secret holding the nodes' SSH
  **private** key, and registry mirror credentials, instead of Prism Central
  credentials.
- **Add-ons:** MetalLB pools are applied after the cluster is up, and the
  default `localvolumeprovisioner` storage is not meant for production.

## Secrets in this repository's history

Earlier commits of this repository held raw pre-provisioned dry-run output
from the lab (an NKP 2.17 management and workload cluster), including etcd
encryption keys, an SSH private key and a bootstrap kubeconfig with a client
key. Those files have been removed, but they are still in Git history. They
belonged to a disposable lab: **do not reuse them**, and treat anything
committed by mistake the same way: rotate it (new credentials, new keys)
rather than relying on deleting the file.

## References

- NKP 2.19 documentation on the Nutanix portal:
  [Creating the NKP Management Cluster using CLI](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-nutanix-custom-create-mgmtcluster-t.html),
  [Creating Advanced CLI Clusters](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-create-dvanced-cli-clusters-t.html),
  [Making the New Cluster Self-Managed](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-preprov-make-cluster-self-managed-t.html),
  [Creating a Nutanix Cluster With Custom Cilium Configuration](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-create-cluster-custom-cilium-configuration-t.html) and
  [Updating Prism Central Credentials on Deployed NKP Clusters](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-update-pc-credentials-on-deployed-nkp-clusters-t.html).
- [CAPI runtime extensions for Nutanix: cluster customization](https://nutanix-cloud-native.github.io/cluster-api-runtime-extensions-nutanix/customization/nutanix/):
  the topology variables a Nutanix `Cluster` uses.
- [Cluster API concepts](https://cluster-api.sigs.k8s.io/user/concepts) and
  [ClusterClass](https://cluster-api.sigs.k8s.io/tasks/experimental-features/cluster-class/).
- [yq v4](https://mikefarah.gitbook.io/yq/) and
  [SOPS](https://github.com/getsops/sops).
