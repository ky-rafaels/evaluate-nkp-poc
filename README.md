# POC Test Cases

- Workspaces and Tenants
    - OIDC groups and aligning RBAC to Workspaces
- Projects and Gitops
- Working with Cluster yaml Manifests and CAPI
- Sample app (httpbin) with ingress and cert-manager

## Workspaces and Tenants

Workspaces group clusters for one team or tenant, and access is granted per
workspace. The walkthrough in
[`workspaces-and-tenants/`](./workspaces-and-tenants/README.md) covers:

- [OIDC group with view-only access to a single workspace](./workspaces-and-tenants/README.md#oidc-group-with-view-only-access-to-a-single-workspace):
  a Dex OIDC connector, a `VirtualGroup` for an IdP group, and a
  `VirtualGroupWorkspaceRoleBinding` to the workspace's built-in view role.
  The manifests are in
  [`workspaces-and-tenants/oidc-view-only/`](./workspaces-and-tenants/oidc-view-only/).


## Projects and Gitops


## Cluster yaml manifests and CAPI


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
