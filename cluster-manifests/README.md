# Cluster Manifests: Export NKP Cluster YAML with a Dry Run and Keep It in Git

`nkp create cluster` can do two things: build a cluster, or print the
Cluster API (CAPI) objects it *would* create. This walkthrough uses the second
mode. You run the create command with `--dry-run --output=yaml`, review the
manifests, take the secrets out, commit the result to Git, and then create the
cluster from the committed files.

This is how most teams run NKP in production. The cluster definition becomes a
reviewed, versioned file instead of a long command line in someone's shell
history, and day-2 changes (scaling, upgrades, new node pools) become pull
requests against that file.

> Written against **NKP 2.17**, the version used for the files in this folder.
> The core flags (`--dry-run`, `--output=yaml`, `--output-directory`) have been
> stable across DKP/NKP 2.x. Run `nkp create cluster <provider> --help` on
> your own CLI to confirm flag names for your version. Where this guide goes
> beyond the Nutanix docs, it says so in a **Note (inferred)** callout.

## What is in this folder

These files were captured from the lab that the other walkthroughs in this repo
run against. They are pre-provisioned (bare metal or existing VM) clusters with
MetalLB, Calico and the local volume provisioner.

| Path | What it is |
| --- | --- |
| [`00-common/coredns.yaml`](./00-common/coredns.yaml) | CoreDNS `Corefile` with static `hosts` entries for the lab registry, Gitea and Keycloak. Applied to both clusters. |
| [`01-mgmt-cluster/nkp-2-17.yaml`](./01-mgmt-cluster/nkp-2-17.yaml) | Dry-run output for the self-managed **management cluster** `nkp-2-17` (namespace `default`). |
| [`01-mgmt-cluster/mgmt-preprovisioned_inventory.yaml`](./01-mgmt-cluster/mgmt-preprovisioned_inventory.yaml) | `PreprovisionedInventory` objects listing the hosts for the control plane and the `md-0` worker pool. Input to the create command. |
| [`01-mgmt-cluster/kommander-install.conf`](./01-mgmt-cluster/kommander-install.conf) | Kommander `Installation` config: which platform apps are enabled on the management cluster. |
| [`01-mgmt-cluster/metallb.yaml`](./01-mgmt-cluster/metallb.yaml) | MetalLB `IPAddressPool` (`192.168.1.30-40`) and `L2Advertisement`. |
| [`01-mgmt-cluster/bootstrap-config.conf`](./01-mgmt-cluster/bootstrap-config.conf) | Kubeconfig for the temporary KIND bootstrap cluster. See [Secrets already in this folder](#secrets-already-in-this-folder). |
| `01-mgmt-cluster/{auth,dex,gitea,image-registry}/` | Platform add-ons applied after the cluster is up (Dex connector, CA overrides, Gitea, in-cluster registry). |
| [`02-sn-cluster-1/workload-nkp-2-17.yaml`](./02-sn-cluster-1/workload-nkp-2-17.yaml) | Dry-run output for the **workload cluster** `nkp-workload-1`, created in the `edge-clusters` workspace namespace and using a registry mirror. |
| [`02-sn-cluster-1/worker-preprovisioned-inventory.yaml`](./02-sn-cluster-1/worker-preprovisioned-inventory.yaml) | Host inventory for `nkp-workload-1`. |
| [`02-sn-cluster-1/metallb.yaml`](./02-sn-cluster-1/metallb.yaml) | MetalLB pool (`192.168.1.19-29`) for the workload cluster. |

### What a dry run produces

A single dry-run file holds every object the CLI would have applied. For
`02-sn-cluster-1/workload-nkp-2-17.yaml` that is:

| Kind | Count | Purpose |
| --- | --- | --- |
| `Cluster` | 1 | The CAPI cluster: pod and service CIDRs, control plane endpoint. |
| `KubeadmControlPlane` | 1 | Control plane replicas, Kubernetes version, API server flags (audit logging, encryption at rest). |
| `PreprovisionedCluster`, `PreprovisionedMachineTemplate` | 1, 2 | Provider-specific infrastructure for the control plane and the `md-0` pool. |
| `MachineDeployment`, `KubeadmConfigTemplate` | 1, 1 | The worker node pool and its kubeadm join config. |
| `PreprovisionedInventory` | 2 | The hosts to use (copied in from your inventory file). |
| `ClusterResourceSet` + `ConfigMap` | 5 + 6 | Add-ons installed into the new cluster at boot: Calico, MetalLB, local volume provisioner, COSI controller, Node Feature Discovery. |
| `Secret` | 4 | etcd encryption key, SSH private key, and containerd registry mirror config for the control plane and worker pool. |

Everything except the `Secret` objects is safe to keep in Git.

## Prerequisites

- The `nkp` CLI matching your NKP version, and `kubectl`.
- [`yq` v4](https://github.com/mikefarah/yq) (the Go version by mikefarah) for
  the sanitizing steps. The Python `yq` wrapper has a different syntax and will
  not run these commands.
- A Git repository you can push to. This guide uses this repo.
- For a **management cluster**: the inputs for `nkp create cluster`, such as
  the host inventory (pre-provisioned) or Prism Central details (Nutanix).
  The dry run itself does not create a bootstrap cluster or contact your hosts.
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
└── 02-sn-cluster-1/      # first workload cluster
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

**Pre-provisioned** (what this repo uses):

```sh
export CLUSTER_NAME=nkp-workload-1
export CLUSTER_NAMESPACE=edge-clusters            # workspace namespace; "default" for the mgmt cluster
export CONTROL_PLANE_ENDPOINT=192.168.1.48
export SSH_PRIVATE_KEY_FILE=~/.ssh/nkp-lab
export INVENTORY_FILE=cluster-manifests/02-sn-cluster-1/worker-preprovisioned-inventory.yaml
export OUT_DIR=cluster-manifests/02-sn-cluster-1
```

**Nutanix (Prism Central)**: the provider most NKP customers use:

```sh
export CLUSTER_NAME=nkp-workload-2
export CLUSTER_NAMESPACE=edge-clusters
export NUTANIX_USER=admin                 # Prism Central user
export NUTANIX_PASSWORD='...'             # keep in single quotes; never commit
export NUTANIX_ENDPOINT=pc.example.com
export OUT_DIR=cluster-manifests/03-nutanix-cluster
```

## Step 3: Run the create command with `--dry-run`

Take the exact command you would use to build the cluster and add
`--dry-run --output=yaml`. Redirect stdout to a `*.raw.yaml` file that your
`.gitignore` excludes.

**Pre-provisioned workload cluster** (how
`02-sn-cluster-1/workload-nkp-2-17.yaml` was produced):

```sh
kubectl --kubeconfig "$MGMT_KUBECONFIG" create namespace "$CLUSTER_NAMESPACE" --dry-run=client -o yaml \
  | kubectl --kubeconfig "$MGMT_KUBECONFIG" apply -f -   # skip if the workspace already exists

nkp create cluster preprovisioned \
  --cluster-name "$CLUSTER_NAME" \
  --namespace "$CLUSTER_NAMESPACE" \
  --control-plane-endpoint-host "$CONTROL_PLANE_ENDPOINT" \
  --pre-provisioned-inventory-file "$INVENTORY_FILE" \
  --ssh-private-key-file "$SSH_PRIVATE_KEY_FILE" \
  --registry-mirror-url https://registry.internal.example.com \
  --kubeconfig "$MGMT_KUBECONFIG" \
  --dry-run \
  --output=yaml \
  > "$OUT_DIR/$CLUSTER_NAME.raw.yaml"
```

For the **management cluster** (`01-mgmt-cluster/nkp-2-17.yaml`), drop
`--kubeconfig` and `--namespace`, and use the management inventory file. When
you build it for real you add `--self-managed`, which tells the CLI to move
the CAPI objects into the new cluster after it is up.

> **Note (inferred):** These pre-provisioned flag names are taken from the
> DKP/NKP 2.x CLI reference, not re-run for this guide. The SSH user comes from
> `sshConfig.user` in the inventory file, not from a flag. Check `nkp create cluster preprovisioned --help` for extra flags your
> environment needs, such as `--virtual-ip-interface` (kube-vip) or the
> `--registry-mirror-*` credentials.

**Nutanix provider** (same pattern):

```sh
nkp create cluster nutanix \
  --cluster-name "$CLUSTER_NAME" \
  --namespace "$CLUSTER_NAMESPACE" \
  --endpoint "https://$NUTANIX_ENDPOINT:9440" \
  --control-plane-endpoint-ip 10.0.0.50 \
  --control-plane-prism-element-cluster pe-cluster-1 \
  --control-plane-subnets subnet-1 \
  --control-plane-vm-image nkp-rocky-9.x-release-1.xx.x \
  --worker-prism-element-cluster pe-cluster-1 \
  --worker-subnets subnet-1 \
  --worker-vm-image nkp-rocky-9.x-release-1.xx.x \
  --csi-storage-container default-container \
  --kubernetes-service-load-balancer-ip-range 10.0.0.60-10.0.0.70 \
  --kubeconfig "$MGMT_KUBECONFIG" \
  --dry-run \
  --output=yaml \
  > "$OUT_DIR/$CLUSTER_NAME.raw.yaml"
```

> **Note (inferred):** Nutanix flag names vary slightly between NKP releases
> (for example, how subnets and images are named). Confirm them with
> `nkp create cluster nutanix --help`. The CLI reads `NUTANIX_USER` and
> `NUTANIX_PASSWORD` from the environment and writes them into a credentials
> `Secret` in the output, which is one more reason to sanitize before
> committing.

### Optional: one file per object

Add `--output-directory` to have the CLI write each object to its own file
instead of one long stream:

```sh
nkp create cluster preprovisioned ... --dry-run --output=yaml --output-directory="$OUT_DIR/raw"
```

Separate files make pull request diffs easier to read and let you leave the
`Secret` files out by name. If you already have a single file, `yq` can split
it the same way:

```sh
mkdir -p "$OUT_DIR/split" && cd "$OUT_DIR/split"
yq -s '(.kind | downcase) + "-" + .metadata.name' "../$CLUSTER_NAME.raw.yaml"
# -> cluster-nkp-workload-1.yml, kubeadmcontrolplane-nkp-workload-1-control-plane.yml,
#    secret-nkp-workload-1-ssh-key.yml, ...
```

> **Note (inferred):** The exact file names `--output-directory` produces are
> not documented. Check the directory before writing `.gitignore` rules that
> depend on them.

## Step 4: Review the manifests

Before anything is committed, read the output. Count what you got:

```sh
yq ea '.kind' "$OUT_DIR/$CLUSTER_NAME.raw.yaml" | grep -v '^---' | sort | uniq -c
```

Then check the fields that are easy to get wrong and hard to change later:

| Check | Where | Command |
| --- | --- | --- |
| Pod and service CIDRs don't overlap your network | `Cluster.spec.clusterNetwork` | `yq ea 'select(.kind=="Cluster") \| .spec.clusterNetwork' FILE` |
| Control plane endpoint is the right VIP/host | `Cluster.spec.controlPlaneEndpoint` | `yq ea 'select(.kind=="Cluster") \| .spec.controlPlaneEndpoint' FILE` |
| Kubernetes version | `KubeadmControlPlane.spec.version` | `yq ea 'select(.kind=="KubeadmControlPlane") \| .spec.version' FILE` |
| Control plane and worker replica counts | `KubeadmControlPlane.spec.replicas`, `MachineDeployment.spec.replicas` | `yq ea 'select(.kind=="MachineDeployment") \| .spec.replicas' FILE` |
| Namespace matches the target workspace | every object's `metadata.namespace` | `yq '.metadata.namespace' FILE \| grep -v '^---' \| sort -u` |
| Calico IP pool matches the pod CIDR | `calico-cni-installation-*` ConfigMap | `grep -n cidr: FILE` |

This is also the moment to make changes the CLI has no flag for, such as
extra API server arguments, kubelet settings or node labels. Edit the YAML
directly; that edit is now part of the reviewed record.

## Step 5: Sanitize the secrets

List every `Secret` in the output and what keys it holds:

```sh
yq 'select(.kind == "Secret") | .metadata.name + " -> " + (.data | keys | join(","))' \
  "$OUT_DIR/$CLUSTER_NAME.raw.yaml" | grep -v '^---'
```

For `nkp-workload-1` this returns:

```
nkp-workload-1-etcd-encryption-config -> value
nkp-workload-1-ssh-key -> ssh-privatekey
nkp-workload-1-control-plane-containerd-configuration -> mirror
nkp-workload-1-md-0-containerd-configuration -> mirror
```

| Secret | Contains | Why it matters |
| --- | --- | --- |
| `<cluster>-etcd-encryption-config` | The AES key that encrypts Secrets at rest in etcd | Anyone with it can read the cluster's Secrets from an etcd backup. |
| `<cluster>-ssh-key` | The SSH private key for every node | Root-equivalent access to the hosts. |
| `<cluster>-*-containerd-configuration` | Registry mirror config | Contains registry credentials if you passed `--registry-mirror-username/password`. |
| `<cluster>-pc-credentials` (Nutanix provider) | Prism Central user and password | Infrastructure admin access. **Note (inferred):** name may differ by release. |

`data:` values are only base64-encoded, not encrypted. Treat them as plain text.

Split the file into a non-secret part for Git and a secret part kept outside it:

```sh
RAW="$OUT_DIR/$CLUSTER_NAME.raw.yaml"
mkdir -p "$OUT_DIR/secrets"

yq ea 'select(.kind != "Secret")' "$RAW" > "$OUT_DIR/$CLUSTER_NAME.yaml"
yq ea 'select(.kind == "Secret")' "$RAW" > "$OUT_DIR/secrets/$CLUSTER_NAME-secrets.yaml"

grep -c '^kind: Secret' "$OUT_DIR/$CLUSTER_NAME.yaml"   # expect 0
```

The objects in `$CLUSTER_NAME.yaml` still refer to the secrets by name (for
example `privateKeyRef: nkp-workload-1-ssh-key`), so the names must stay the
same when you recreate them.

Pick one way to keep the secret part:

1. **Don't store it; recreate it at apply time.** Simplest for an evaluation.
   Create the SSH key secret from the key file and let the dry run regenerate
   the others:

   ```sh
   kubectl --kubeconfig "$MGMT_KUBECONFIG" -n "$CLUSTER_NAMESPACE" \
     create secret generic "$CLUSTER_NAME-ssh-key" \
     --from-file=ssh-privatekey="$SSH_PRIVATE_KEY_FILE"
   kubectl --kubeconfig "$MGMT_KUBECONFIG" -n "$CLUSTER_NAMESPACE" \
     label secret "$CLUSTER_NAME-ssh-key" clusterctl.cluster.x-k8s.io/move=""
   ```

   Keep the etcd encryption key somewhere safe (a password manager or vault)
   once the cluster exists. Re-running the dry run generates a *new* key, so
   the file from this run is the only copy that matches the cluster.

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
   objects.

Finally, take out environment-specific values you don't want published, such
as real host IPs or internal hostnames, if this repo is shared outside your
team.

## Step 6: Commit to Git

Check that nothing sensitive is staged, then commit. A secret scanner such as
[gitleaks](https://github.com/gitleaks/gitleaks) catches what a `grep` misses.

```sh
git checkout -b clusters/$CLUSTER_NAME
git add "$OUT_DIR/$CLUSTER_NAME.yaml" "$OUT_DIR"/*inventory*.yaml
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

# watch it come up
nkp describe cluster -c "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" --kubeconfig "$MGMT_KUBECONFIG"
kubectl --kubeconfig "$MGMT_KUBECONFIG" -n "$CLUSTER_NAMESPACE" wait \
  --for=condition=ControlPlaneReady "clusters/$CLUSTER_NAME" --timeout=30m
```

Because it was created in a workspace namespace, NKP attaches the cluster to
that workspace automatically, and it shows up in the NKP UI.

Get its kubeconfig and apply the per-cluster add-ons from this folder:

```sh
nkp get kubeconfig -c "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
  --kubeconfig "$MGMT_KUBECONFIG" > ~/.kube/$CLUSTER_NAME.conf
kubectl --kubeconfig ~/.kube/$CLUSTER_NAME.conf apply -f "$OUT_DIR/metallb.yaml"
```

**Management cluster:** the CLI creates a temporary KIND bootstrap cluster,
creates the cluster there, then moves the CAPI objects into the new cluster
(`--self-managed`). To build it from committed files, create the bootstrap
cluster yourself and apply the files to it:

```sh
nkp create bootstrap
kubectl create -f cluster-manifests/01-mgmt-cluster/nkp-2-17.yaml
# wait for the cluster, then:
nkp get kubeconfig -c nkp-2-17 > ~/.kube/mgmt.conf
nkp move capi-resources --to-kubeconfig ~/.kube/mgmt.conf
nkp delete bootstrap
nkp install kommander --installer-config cluster-manifests/01-mgmt-cluster/kommander-install.conf \
  --kubeconfig ~/.kube/mgmt.conf
```

> **Note (inferred):** The manual bootstrap and `move` sequence follows the
> documented DKP/NKP pre-provisioned flow; confirm subcommand names with
> `nkp --help` for your release. For an evaluation, running
> `nkp create cluster ... --self-managed` with the same flags you used for the
> dry run is simpler and gives the same result. The committed file is then
> your record of what was built.

## Step 8: Make day-2 changes through Git

From now on, the committed YAML is the source of truth.

1. Edit the manifest in a branch, for example raise
   `MachineDeployment.spec.replicas` from 1 to 3, or change
   `KubeadmControlPlane.spec.version` for an upgrade.
2. Open a PR and review the diff.
3. After merge, apply the changed object to the management cluster:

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

## Secrets already in this folder

The two dry-run files in this folder were committed **before** sanitizing, so
they still include the `Secret` objects described in Step 5: the etcd
encryption keys and the SSH private key for the lab nodes.
`01-mgmt-cluster/bootstrap-config.conf` is a kubeconfig with a client
certificate and key for the KIND bootstrap cluster, which is deleted after the
management cluster is built.

They are kept so you can see exactly what raw dry-run output looks like. They
belong to a disposable lab. **Do not reuse these keys, and do not commit files
like these for any cluster you keep.** Removing a secret in a later commit
does not remove it from Git history, so if you commit one by mistake, rotate it
(new SSH key, new etcd encryption key) rather than relying on deleting the file.

## References

- NKP documentation on the Nutanix portal: *Creating a cluster* for your
  provider, and the `nkp create cluster` CLI reference (requires a portal
  login).
- [Cluster API concepts](https://cluster-api.sigs.k8s.io/user/concepts):
  the objects listed in [What a dry run produces](#what-a-dry-run-produces).
- [yq v4](https://mikefarah.gitbook.io/yq/) and
  [SOPS](https://github.com/getsops/sops).
