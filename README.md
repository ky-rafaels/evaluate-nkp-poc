# How to use this repo

This repo is a set of hands-on walkthroughs for evaluating Nutanix Kubernetes
Platform (NKP). Each folder covers one task a team takes on when it adopts NKP
in production, with a step-by-step README and the manifests it applies. The
examples target **NKP v2.19.1**.

**Before you start**, have:

- Access to Prism Central, and the `nkp` CLI matching your NKP version.
- `kubectl` 1.36.x and Docker or Podman. The
  [Getting Started](./getting-started/README.md) page builds a bastion VM in
  Prism Central with all of these installed.
- An NKP management cluster with Kommander installed, or the plan to build one
  in the first walkthrough.
- A Git repository you can push to, for the GitOps steps.

**Suggested order.** Each walkthrough builds on the one before it:

0. [Getting Started: deploy a bastion host](./getting-started/README.md):
   create a Rocky Linux 9 VM in Prism Central with a cloud-init file that
   installs `nkp`, `kubectl`, `helm` and Docker, and run everything else from it.
1. [Cluster yaml manifests and CAPI](#cluster-yaml-manifests-and-capi): example of building
   a workload cluster from YAML kept in Git.
2. [Persistent Storage](#persistent-storage): see the default
   `nutanix-volume` StorageClass and mount a Nutanix volume into a Pod.
3. [Workspaces and Tenants](#workspaces-and-tenants): give a team's IdP group
   access to its clusters.
4. [Projects and Gitops](#projects-and-gitops): deploy an app to those
   clusters from Git with Flux.
5. [Ingress and Certs](#ingress-and-certs): expose that app over HTTPS using NKP traefik ingress controller.

The apps the walkthroughs deploy, such as httpbin, Keycloak and Gitea, are in
[`sample-apps/`](./sample-apps/). Names such as `nkp-workload-1` are examples:
replace them with your own.

## Workspaces and Tenants

Workspaces group clusters for one team or tenant, and access is granted per
workspace. The walkthrough in
[`workspaces-and-tenants/`](./workspaces-and-tenants/README.md) covers:

- [OIDC group with view-only access to a single workspace](./workspaces-and-tenants/README.md#oidc-group-with-view-only-access-to-a-single-workspace):
  a Dex OIDC connector, a `VirtualGroup` for an IdP group, a
  `VirtualGroupWorkspaceRoleBinding` to the workspace's built-in view role,
  and the NKP role that lets the group open the dashboard.
  The manifests are in
  [`workspaces-and-tenants/oidc-view-only/`](./workspaces-and-tenants/oidc-view-only/).


## Projects and Gitops

Projects give an application team a namespace that NKP creates on every
cluster the project targets, and the project's Continuous Deployment (CD) tab
deploys the team's apps from Git with Flux. The walkthrough in
[`projects-and-gitops/`](./projects-and-gitops/README.md) covers:

- [Creating the project](./projects-and-gitops/README.md#step-2-create-the-project)
  in the NKP UI, with the `httpbin` namespace on `nkp-workload-1`.
- [Adding a GitOps source](./projects-and-gitops/README.md#step-3-add-the-gitops-source)
  that points at
  [`sample-apps/httpbin/workload-cluster-1`](./sample-apps/httpbin/workload-cluster-1/),
  a Kustomize overlay that runs 4 replicas of httpbin.
- [Verifying the deployment](./projects-and-gitops/README.md#step-4-verify-the-deployment)
  and [proving the GitOps loop](./projects-and-gitops/README.md#step-5-prove-the-gitops-loop):
  a change in Git rolls out, and a manual change is reverted.


## Cluster yaml manifests and CAPI

NKP clusters are Cluster API (CAPI) objects, so a cluster's whole definition
can be exported as YAML, reviewed, and kept in Git instead of living in a long
`nkp create cluster` command. The walkthrough in
[`cluster-manifests/`](./cluster-manifests/README.md) covers:

- [Exporting the manifests](./cluster-manifests/README.md#step-3-run-the-create-command-with---dry-run)
  with `nkp create cluster nutanix ... --dry-run --output=yaml`, with notes on
  how the pre-provisioned clusters in this repo differ.
- [Reviewing](./cluster-manifests/README.md#step-4-review-the-manifests) and
  [sanitizing](./cluster-manifests/README.md#step-5-sanitize-the-secrets) them:
  what the CAPI objects contain, and how to keep Prism Central credentials, the
  etcd encryption key and other `Secret` objects out of Git.
- [Committing to Git](./cluster-manifests/README.md#step-6-commit-to-git),
  [creating the cluster from the committed files](./cluster-manifests/README.md#step-7-create-the-cluster-from-the-committed-files),
  and [making day-2 changes](./cluster-manifests/README.md#step-8-make-day-2-changes-through-git)
  such as scaling or upgrades through pull requests.

Management cluster add-ons, such as the Dex CA overrides, are in
[`cluster-manifests/00-mgmt-cluster/`](./cluster-manifests/00-mgmt-cluster/).

Configuration examples that change the exported `Cluster` are in
[`cluster-manifests/config-examples/`](./cluster-manifests/config-examples/):

- [External registries](./cluster-manifests/config-examples/external-registries/README.md):
  add a Harbor registry as a global image registry mirror and a private image
  registry, at create time or on a running cluster.


## Persistent Storage

On Nutanix AHV, NKP installs the Nutanix CSI driver and makes `nutanix-volume`
the default StorageClass, so stateful apps get Nutanix Volumes block storage
with no extra setup. The walkthrough in
[`storage/`](./storage/README.md) covers:

- [Inspecting the default StorageClass](./storage/README.md#step-1-inspect-the-default-storageclass):
  what each parameter does, such as the storage container, hypervisor-attached
  volumes, reclaim policy, volume expansion and the supported access modes.
- [Creating a PVC and a Pod that mounts it](./storage/README.md#step-2-create-the-pvc-and-the-pod),
  from [`storage/nutanix-volume/`](./storage/nutanix-volume/), then
  [proving the data persists](./storage/README.md#step-4-prove-the-data-persists)
  when the Pod is recreated, and
  [expanding the volume](./storage/README.md#step-5-optional-expand-the-volume).

## Ingress and Certs

[`ingress-and-certs/`](./ingress-and-certs/README.md) exposes the sample
`httpbin` app over HTTPS with NKP's Traefik and a cert-manager certificate
from the `selfsigned-issuer` ClusterIssuer, in two ways:

- [Gateway API](./ingress-and-certs/README.md#option-1-gateway-api)
  ([`gateway-api/`](./ingress-and-certs/gateway-api/)): a shared `Gateway`
  in `kube-system` plus an `HTTPRoute` for httpbin.
- [Ingress with cert-manager annotations](./ingress-and-certs/README.md#option-2-ingress-with-cert-manager-annotations)
  ([`ingress/`](./ingress-and-certs/ingress/)): a classic
  `networking.k8s.io/v1` Ingress whose `cert-manager.io/cluster-issuer`
  annotation has cert-manager issue the TLS certificate.
