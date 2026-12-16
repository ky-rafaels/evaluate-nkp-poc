# Ingress and Certs

Two ways to expose the sample `httpbin` app over HTTPS on NKP, each with a
certificate issued by cert-manager from the `selfsigned-issuer` ClusterIssuer:

| Directory | API | What it creates |
| --- | --- | --- |
| [`gateway-api/`](./gateway-api/) | Gateway API (`gateway.networking.k8s.io/v1`) | A shared `Gateway` in `kube-system` and an `HTTPRoute` for httpbin |
| [`ingress/`](./ingress/) | Ingress (`networking.k8s.io/v1`) | One `Ingress` for httpbin with cert-manager annotations |

Both use NKP's bundled Traefik. Gateway API is where Kubernetes routing is
heading, and Ingress is what most existing apps and Helm charts still ship
with, so it is worth trying both during an evaluation.

> Checked against the **NKP 2.19** documentation (Ingress, Configuring Ingress
> for Load Balancing, Examining the Cluster's Ingress, Workspace Platform
> Application Defaults). NKP deploys Traefik and cert-manager to every cluster
> by default and supports only one of each per cluster.

## Before you start

Run these against the cluster you are configuring (for example with
`--kubeconfig $WLC_KUBECONFIG` for the workload cluster).

1. **httpbin is running in the `httpbin` namespace.** Both examples route to
   the `httpbin` Service on port 8000. Deploy it with the
   [Projects and GitOps walkthrough](../projects-and-gitops/README.md), or
   directly:

   ```sh
   kubectl create namespace httpbin
   kubectl apply -n httpbin -k sample-apps/httpbin/workload-cluster-1
   ```

2. **The `selfsigned-issuer` ClusterIssuer exists.** Other examples in this
   repo rely on it too. Check for it, and create it only if it is missing:

   ```sh
   kubectl get clusterissuer selfsigned-issuer \
     || kubectl apply -f ingress-and-certs/ingress/selfsigned-issuer.yaml
   ```

3. **Pick a hostname that resolves to Traefik.** The overlays use
   [nip.io](https://nip.io), which maps `<name>.<ip>.nip.io` to `<ip>`. Find
   the Traefik LoadBalancer IP and replace `10.54.91.13` in the overlay you
   apply:

   ```sh
   kubectl get svc -A | grep kommander-traefik   # EXTERNAL-IP column
   ```

   The Service is `kommander-traefik`, of type `LoadBalancer`. It is in the
   `kommander` namespace on the management cluster and in the workspace
   namespace on workload clusters, which is why the command searches all
   namespaces.

Because the certificates are self-signed, browsers and `curl` will warn that
they are not publicly trusted. Use `curl -k` for testing. In production, point
the annotations at a ClusterIssuer backed by your corporate CA, Vault, or
ACME instead; nothing else in the manifests changes.

## Option 1: Gateway API

[`gateway-api/base/gateway.yaml`](./gateway-api/base/gateway.yaml) defines:

- A `Gateway` named `ingress-gw` in `kube-system`, using the `traefik`
  GatewayClass. Its `websecure` listener accepts HTTPS on 443 for
  `*.nip.io` and terminates TLS with the `wildcard-tls` Secret.
- The `cert-manager.io/cluster-issuer: selfsigned-issuer` annotation on the
  Gateway. cert-manager's gateway-shim sees it and creates a Certificate for
  the listener hostname, stored in `wildcard-tls`.
- `allowedRoutes.namespaces.from: All`, so an `HTTPRoute` in any namespace
  can attach. In production, narrow this with `from: Selector` and a
  namespace label so only approved teams can publish routes.
- An `HTTPRoute` in the `httpbin` namespace that sends `/` to the `httpbin`
  Service on port 8000.

The `mgmt/` and `workload-cluster-1/` overlays patch the HTTPRoute hostname.

Check that the cluster serves the Gateway API and has a `traefik`
GatewayClass before you apply:

```sh
kubectl get crd gateways.gateway.networking.k8s.io httproutes.gateway.networking.k8s.io
kubectl get gatewayclass          # expect a "traefik" class with ACCEPTED=True
```

> **Note (inferred):** the NKP 2.19 docs recommend Gateway API (for example
> for AI inference traffic) but don't document the GatewayClass name or
> whether Traefik's Gateway API provider is on by default. If either command
> above returns nothing, change `gatewayClassName` in
> [`gateway-api/base/gateway.yaml`](./gateway-api/base/gateway.yaml) to the
> class your cluster lists, or use Option 2.

```sh
kubectl apply -k ingress-and-certs/gateway-api/workload-cluster-1
# or, on the management cluster:
kubectl apply -k ingress-and-certs/gateway-api/mgmt
```

Check it:

```sh
kubectl get gateway -n kube-system ingress-gw
kubectl get httproute -n httpbin httpbin
kubectl get certificate -n kube-system wildcard-tls
curl -k https://httpbin.10.54.91.13.nip.io/get
```

> **Note (inferred):** cert-manager only creates certificates for a Gateway
> when its Gateway API support is turned on (the `--enable-gateway-api`
> controller flag, or `config.enableGatewayAPI` in cert-manager 1.15 and
> later). The NKP 2.19 docs don't say whether NKP's cert-manager has it on.
> If no `wildcard-tls` Certificate appears, check with
> `kubectl -n cert-manager get deploy cert-manager -o yaml | grep -i gateway`,
> or create the Certificate yourself in `kube-system` with that Secret name.

## Option 2: Ingress with cert-manager annotations

[`ingress/base/httpbin-ingress.yaml`](./ingress/base/httpbin-ingress.yaml)
defines one `Ingress` in the `httpbin` namespace:

- `ingressClassName: kommander-traefik` hands it to NKP's Traefik. The NKP
  2.19 docs use the same class name (as the older
  `kubernetes.io/ingress.class` annotation).
- `cert-manager.io/cluster-issuer: selfsigned-issuer` tells cert-manager's
  ingress-shim to create a Certificate for every host under `spec.tls`, and to
  store it in the Secret named there (`httpbin-ingress-tls`). To use a
  namespaced `Issuer` instead, swap the annotation for
  `cert-manager.io/issuer: <name>`.
- `cert-manager.io/duration` and `cert-manager.io/renew-before` set a 90-day
  certificate that renews 15 days before it expires.
- `traefik.ingress.kubernetes.io/router.entrypoints: websecure` and
  `router.tls: "true"` serve the route on Traefik's HTTPS entrypoint only.

The host is `httpbin-ingress.<ip>.nip.io`, so it does not clash with the
Gateway API route if you run both examples on the same cluster. The overlays
patch both the TLS host and the rule host; keep them identical so the
certificate covers the URL.

```sh
kubectl apply -k ingress-and-certs/ingress/workload-cluster-1
# or, on the management cluster:
kubectl apply -k ingress-and-certs/ingress/mgmt
```

Check it:

```sh
kubectl get ingress -n httpbin httpbin
kubectl get certificate -n httpbin            # httpbin-ingress-tls, READY=True
kubectl describe certificate -n httpbin httpbin-ingress-tls
curl -kv https://httpbin-ingress.10.54.91.13.nip.io/get 2>&1 | grep -E 'subject|issuer|HTTP/'
```

If the Certificate stays `READY=False`, `kubectl describe certificaterequest
-n httpbin` and `kubectl get clusterissuer selfsigned-issuer` usually show why
(most often the issuer name is wrong or missing).

## Clean up

```sh
kubectl delete -k ingress-and-certs/ingress/workload-cluster-1
kubectl delete -k ingress-and-certs/gateway-api/workload-cluster-1
kubectl delete secret -n httpbin httpbin-ingress-tls
kubectl delete secret -n kube-system wildcard-tls
```

cert-manager does not delete the TLS Secrets when the Ingress or Gateway is
removed, which is why they are deleted by hand above.
