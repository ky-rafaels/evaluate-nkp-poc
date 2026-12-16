#!/usr/bin/env bash
# Dry-runs every ingress-and-certs overlay, applies the workload-cluster-1
# overlays, waits for the Gateway, HTTPRoute and Certificates, then curls both
# hosts through the kommander-traefik Service. Exits non-zero on any failure.
set -euo pipefail

CLUSTER="${CLUSTER:-nkp-ingress-test}"
OVERLAY="${OVERLAY:-workload-cluster-1}"
LOCAL_PORT="${LOCAL_PORT:-18443}"

HERE="$(cd "$(dirname "$0")" && pwd)"
EX="$(cd "$HERE/../../ingress-and-certs" && pwd)"
CTX="kind-$CLUSTER"
k() { kubectl --context "$CTX" "$@"; }
fail=0
check() { if "$@" >/dev/null; then echo "PASS: ${*/$EX\//}"; else echo "FAIL: ${*/$EX\//}"; fail=1; fi; }

echo "--- server-side dry-run"
for o in gateway-api/mgmt gateway-api/workload-cluster-1 ingress/mgmt ingress/workload-cluster-1; do
  check k apply --dry-run=server -k "$EX/$o"
done

echo "--- apply $OVERLAY"
k apply -k "$EX/gateway-api/$OVERLAY"
k apply -k "$EX/ingress/$OVERLAY"

echo "--- status"
check k wait --for=condition=Accepted gatewayclass/traefik --timeout=60s
check k -n kube-system wait --for=condition=Programmed gateway/ingress-gw --timeout=60s
check k -n httpbin wait --for=jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}'=True httproute/httpbin --timeout=60s
check k -n kube-system wait --for=condition=Ready certificate/wildcard-tls --timeout=120s
check k -n httpbin wait --for=condition=Ready certificate/httpbin-ingress-tls --timeout=120s

echo "--- curl through kommander-traefik"
k -n kommander port-forward svc/kommander-traefik "$LOCAL_PORT:443" >/dev/null 2>&1 &
PF=$!; trap 'kill $PF 2>/dev/null || true' EXIT; sleep 3
for host in $(k -n httpbin get httproute httpbin -o jsonpath='{.spec.hostnames[0]}') \
            $(k -n httpbin get ingress httpbin -o jsonpath='{.spec.rules[0].host}'); do
  code=$(curl -sk -o /dev/null -w '%{http_code}' --resolve "$host:$LOCAL_PORT:127.0.0.1" "https://$host:$LOCAL_PORT/get" || true)
  san=$(echo | openssl s_client -connect "127.0.0.1:$LOCAL_PORT" -servername "$host" 2>/dev/null \
        | openssl x509 -noout -ext subjectAltName 2>/dev/null | tail -1 | xargs)
  echo "$host -> HTTP $code, cert $san"
  check test "$code" = 200
done

[ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || { echo "SOME CHECKS FAILED"; exit 1; }
