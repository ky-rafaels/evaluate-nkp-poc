# POC Test Cases

The walkthroughs and manifests in this repository are checked against the
**NKP 2.19** documentation, the docs for the NKP 2.19.1 release used in this
evaluation. Each walkthrough marks anything the docs don't cover with a
**Note (inferred)** callout.

- Workspaces and Tenants
    - OIDC groups and aligning RBAC to Workspaces
- Projects and Gitops
    - Deploying httpbin from Git with a Project GitOps source
- Working with Cluster yaml Manifests and CAPI
- Sample app (httpbin) with ingress and cert-manager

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
