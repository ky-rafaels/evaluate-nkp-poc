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
  GatewayClass. Its `websecure` listener accepts HTTPS for `*.nip.io` and
  terminates TLS with the `wildcard-tls` Secret.
- The listener port is **8443**, not 443. Traefik binds a Gateway listener to
  the entryPoint with the same port *inside the Traefik pod*, and NKP's
  `websecure` entryPoint listens on 8443 (the `kommander-traefik` Service maps
  443 to it). Clients still connect on 443. With `port: 443` the Gateway is
  rejected with `PortUnavailable: no matching entryPoint for port 443`.
- The `cert-manager.io/cluster-issuer: selfsigned-issuer` annotation on the
  Gateway. cert-manager's gateway-shim sees it and creates a Certificate for
  the listener hostname, stored in `wildcard-tls`.
- `allowedRoutes.namespaces.from: All`, so an `HTTPRoute` in any namespace
  can attach. In production, narrow this with `from: Selector` and a
  namespace label so only approved teams can publish routes.
- An `HTTPRoute` in the `httpbin` namespace that sends `/` to the `httpbin`
  Service on port 8000.

The `mgmt/` and `workload-cluster-1/` overlays patch the HTTPRoute hostname
and narrow the listener hostname to `*.<ip>.nip.io`. That second patch matters
for the certificate: a TLS wildcard covers one DNS label only, so a
`*.nip.io` certificate does not match `httpbin.10.54.91.13.nip.io`.

Check that the cluster serves the Gateway API and has a `traefik`
GatewayClass before you apply:

```sh
kubectl get crd gateways.gateway.networking.k8s.io httproutes.gateway.networking.k8s.io
kubectl get gatewayclass          # expect a "traefik" class with ACCEPTED=True
```

> **Where the CRDs come from.** NKP's Traefik (chart 39.0.7, Traefik
> v3.6.12) runs with its Gateway API provider on and creates the `traefik`
> GatewayClass, but it does not install the Gateway API CRDs itself. They come
> from the separate **Gateway API CRDs** platform application, which also turns
> on cert-manager's Gateway API support. Enable it in the workspace if the
> `kubectl get crd` command above returns NotFound. (Source: the
> `traefik/39.0.7` and `gateway-api-crds/1.11.2` apps in
> [mesosphere/kommander-applications](https://github.com/mesosphere/kommander-applications);
> the NKP 2.19 docs don't name the GatewayClass.)
>
> **If the GatewayClass stays `ACCEPTED=Unknown`:** Traefik v3.6 is built
> against Gateway API v1.4 and waits for the `BackendTLSPolicy` v1 CRD, which
> the standard channel only gained in v1.4. The public NKP app definitions pin
> Gateway API **v1.3.0** CRDs (traefik-crds chart 1.11.1), and with those
> Traefik logs `failed to list *v1.BackendTLSPolicy` and never accepts the
> class. Check with:
>
> ```sh
> kubectl get crd gateways.gateway.networking.k8s.io \
>   -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}'
> kubectl get crd backendtlspolicies.gateway.networking.k8s.io
> ```
>
> If the bundle is older than v1.4 or `backendtlspolicies` is missing, raise it
> with Nutanix support before you upgrade CRDs on a managed cluster yourself,
> or use Option 2.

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

> **Note:** cert-manager only creates certificates for a Gateway when its
> Gateway API support is on (`config.enableGatewayAPI`). NKP turns it on when
> the Gateway API CRDs application is enabled. If no `wildcard-tls`
> Certificate appears, check with
> `kubectl -n cert-manager get cm -o yaml | grep -i enableGatewayAPI`, or
> create the Certificate yourself in `kube-system` with that Secret name.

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
