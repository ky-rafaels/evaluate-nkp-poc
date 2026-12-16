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

The manifests in [`ingress-and-certs/`](./ingress-and-certs/) use the Kubernetes
Gateway API:

- [`base/gateway.yaml`](./ingress-and-certs/base/gateway.yaml) defines the
  `ingress-gw` Gateway in `kube-system`. It uses the `kommander-traefik`
  GatewayClass, listens for HTTPS on port 443, and terminates TLS at the
  Gateway.
- The same file defines an HTTPRoute for `httpbin`. It sends requests for
  `httpbin.nip.io` on `/` to the `httpbin` Service on port 8000.
- The Gateway's route policy accepts routes only from namespaces labeled
  `expose: "true"`. Because the HTTPRoute is in the `httpbin` namespace, that
  namespace must have the label, and the `httpbin` Service must be in that
  namespace too.
- The listener references the `wildcard-tls` Secret and is annotated to use
  cert-manager's `selfsigned-issuer`. This is a self-signed certificate, so a
  browser may warn that it is not publicly trusted. The Gateway API controller,
  cert-manager, and that ClusterIssuer must be available in the cluster.
- `mgmt/` and `workload-cluster-1/` are Kustomize overlays that include the
  base and patch the HTTPRoute hostname. Apply the overlay for the cluster you
  are configuring, with `kubectl` pointed at that cluster:

  ```sh
  kubectl apply -k ingress-and-certs/mgmt
  # or, for the workload cluster:
  kubectl apply -k ingress-and-certs/workload-cluster-1
  ```

Before applying, make sure the `httpbin` namespace exists and is labeled:

```sh
kubectl create namespace httpbin
kubectl label namespace httpbin expose=true
```

### Gateway API versus Ingress

Kubernetes also has the older `Ingress` resource. The HTTPBin example at
[`sample-apps/httpbin/base/httpbin-route.yaml`](./sample-apps/httpbin/base/httpbin-route.yaml)
uses that resource, while `ingress-and-certs/base/gateway.yaml` uses the newer
Gateway API resources (`Gateway` and `HTTPRoute`). Both describe external
routing, but they are different configurations; use the one matching the
controller and setup you intend to run. The Gateway API route in
`ingress-and-certs` expects the `httpbin` Service to exist separately.
