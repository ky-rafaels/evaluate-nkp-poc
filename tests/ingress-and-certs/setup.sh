#!/usr/bin/env bash
# Creates a kind cluster that mirrors NKP 2.19's ingress stack (Traefik,
# cert-manager, Gateway API CRDs), then deploys httpbin and the
# selfsigned-issuer ClusterIssuer the examples need.
#
#   GATEWAY_API_CRDS=v1.4.0 (default)  upstream Gateway API v1.4.0 standard
#                                      CRDs, which Traefik v3.6 needs
#   GATEWAY_API_CRDS=nkp               NKP's pinned v1.3.0 CRDs, to reproduce
#                                      the GatewayClass staying Unknown
set -euo pipefail

CLUSTER="${CLUSTER:-nkp-ingress-test}"
GATEWAY_API_CRDS="${GATEWAY_API_CRDS:-v1.4.0}"
TRAEFIK_CRDS_CHART_VERSION=1.11.1
TRAEFIK_CHART_VERSION=39.0.7
CERT_MANAGER_VERSION=v1.19.3

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
CTX="kind-$CLUSTER"
k() { kubectl --context "$CTX" "$@"; }
h() { helm --kube-context "$CTX" "$@"; }

if ! kind get clusters | grep -qx "$CLUSTER"; then
  kind create cluster --name "$CLUSTER" --wait 120s
fi
k create namespace kommander --dry-run=client -o yaml | k apply -f -

echo "--- Gateway API CRDs ($GATEWAY_API_CRDS)"
case "$GATEWAY_API_CRDS" in
  nkp)
    h upgrade --install gateway-api-crds oci://ghcr.io/traefik/helm/traefik-crds \
      --version "$TRAEFIK_CRDS_CHART_VERSION" -n kommander \
      -f "$HERE/values/gateway-api-crds.yaml" ;;
  v*)
    k apply --server-side --force-conflicts -f \
      "https://github.com/kubernetes-sigs/gateway-api/releases/download/$GATEWAY_API_CRDS/standard-install.yaml" ;;
  *) echo "GATEWAY_API_CRDS must be 'nkp' or a Gateway API tag like v1.4.0" >&2; exit 1 ;;
esac

echo "--- Traefik CRDs"
h upgrade --install traefik-crds oci://ghcr.io/traefik/helm/traefik-crds \
  --version "$TRAEFIK_CRDS_CHART_VERSION" -n kommander \
  -f "$HERE/values/traefik-crds.yaml"

echo "--- cert-manager $CERT_MANAGER_VERSION"
helm repo add jetstack https://charts.jetstack.io >/dev/null 2>&1 || true
helm repo update jetstack >/dev/null
h upgrade --install cert-manager jetstack/cert-manager --version "$CERT_MANAGER_VERSION" \
  -n cert-manager --create-namespace -f "$HERE/values/cert-manager.yaml" --wait --timeout 5m

echo "--- Traefik $TRAEFIK_CHART_VERSION"
h upgrade --install kommander-traefik oci://ghcr.io/traefik/helm/traefik \
  --version "$TRAEFIK_CHART_VERSION" -n kommander --skip-crds \
  -f "$HERE/values/traefik.yaml" --wait --timeout 5m

echo "--- httpbin and selfsigned-issuer"
k create namespace httpbin --dry-run=client -o yaml | k apply -f -
k apply -n httpbin -k "$REPO/sample-apps/httpbin/workload-cluster-1"
k apply -f "$REPO/ingress-and-certs/ingress/selfsigned-issuer.yaml"
k -n httpbin rollout status deploy/httpbin --timeout 5m

k get gatewayclass,ingressclass
echo "Ready. Run $HERE/verify.sh next."
