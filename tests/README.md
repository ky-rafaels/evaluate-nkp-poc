# Tests

Local checks for the examples in this repo. Each subdirectory sets up a
throwaway [kind](https://kind.sigs.k8s.io/) cluster with the NKP components an
example depends on, so you can validate manifests without an NKP cluster.

| Directory | Tests |
| --- | --- |
| [`ingress-and-certs/`](./ingress-and-certs/) | [`ingress-and-certs/`](../ingress-and-certs/): Gateway API and Ingress, with cert-manager certificates |

These clusters only approximate NKP: they run the same chart versions and the
settings the examples rely on, not the whole platform.
