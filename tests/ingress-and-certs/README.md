# Test: ingress-and-certs

Runs the [`ingress-and-certs`](../../ingress-and-certs/) examples on a local
kind cluster that mirrors NKP 2.19's ingress stack.

## What gets installed

| Component | Version | Values | Matches NKP |
| --- | --- | --- | --- |
| Gateway API CRDs | v1.4.0 standard (default) or v1.3.0 | [`gateway-api-crds.yaml`](./values/gateway-api-crds.yaml) | NKP's `gateway-api-crds` app pins v1.3.0 via traefik-crds chart 1.11.1 |
| Traefik CRDs | traefik-crds chart 1.11.1 | [`traefik-crds.yaml`](./values/traefik-crds.yaml) | Yes |
| cert-manager | v1.19.3, `enableGatewayAPI: true` | [`cert-manager.yaml`](./values/cert-manager.yaml) | Yes |
| Traefik | chart 39.0.7, image v3.6.12, release `kommander-traefik` in `kommander` | [`traefik.yaml`](./values/traefik.yaml) | Providers, entryPoints, IngressClass and GatewayClass match; forward-auth, dashboard and HA settings left out |
| httpbin | [`sample-apps/httpbin`](../../sample-apps/httpbin/) | | |
| `selfsigned-issuer` ClusterIssuer | [`selfsigned-issuer.yaml`](../../ingress-and-certs/ingress/selfsigned-issuer.yaml) | | |

Versions come from the `traefik/39.0.7`, `gateway-api-crds/1.11.2` and
`cert-manager/1.19.3` apps in
[mesosphere/kommander-applications](https://github.com/mesosphere/kommander-applications).
That repo has no public 2.19.1 tag. The 2.18.1, 2.19.0-dev and main branches
all pin these same versions.

**Why the default is Gateway API v1.4.0, not NKP's v1.3.0.** Traefik v3.6 is
built against Gateway API v1.4 and waits for the `BackendTLSPolicy` v1 CRD,
which v1.3.0 doesn't include. With v1.3.0, Traefik logs
`failed to list *v1.BackendTLSPolicy` and the `traefik` GatewayClass stays
`ACCEPTED=Unknown`. Set `GATEWAY_API_CRDS=nkp` to reproduce that.

## Requirements

`kind`, `kubectl`, `helm` 3.8 or later (for OCI charts), `curl`, `openssl`,
and Docker. Run the scripts from anywhere; they find the repo from their own
path.

## Run it

```sh
./tests/ingress-and-certs/setup.sh     # create cluster "nkp-ingress-test" and install
./tests/ingress-and-certs/verify.sh    # dry-run, apply, wait, curl
./tests/ingress-and-certs/cleanup.sh   # delete the cluster
```

`verify.sh` prints a PASS or FAIL line for each check and exits non-zero if
any fail. It checks that:

- all four overlays pass `kubectl apply --dry-run=server`
- GatewayClass `traefik` is Accepted, Gateway `ingress-gw` is Programmed, and
  HTTPRoute `httpbin` is Accepted
- Certificates `wildcard-tls` (from the Gateway) and `httpbin-ingress-tls`
  (from the Ingress) are Ready
- both hosts return HTTP 200 through the `kommander-traefik` Service, and
  prints the SAN of the certificate Traefik serves

kind has no LoadBalancer, so `verify.sh` reaches Traefik with
`kubectl port-forward` on local port 18443 and `curl --resolve`. The nip.io
IP in the overlays doesn't have to exist.

## Options

| Variable | Default | Used by | Meaning |
| --- | --- | --- | --- |
| `CLUSTER` | `nkp-ingress-test` | all | kind cluster name |
| `GATEWAY_API_CRDS` | `v1.4.0` | `setup.sh` | `nkp` for NKP's pinned v1.3.0, or any Gateway API release tag |
| `OVERLAY` | `workload-cluster-1` | `verify.sh` | overlay to apply (`mgmt` or `workload-cluster-1`) |
| `LOCAL_PORT` | `18443` | `verify.sh` | local port for the port-forward |

`kind create cluster` switches your current kubectl context to the new
cluster, and `kind delete cluster` leaves it unset. Run
`kubectl config use-context <your-context>` afterwards.
