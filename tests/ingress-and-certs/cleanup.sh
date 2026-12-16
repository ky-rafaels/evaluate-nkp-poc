#!/usr/bin/env bash
# Deletes the test kind cluster and everything in it.
set -euo pipefail
kind delete cluster --name "${CLUSTER:-nkp-ingress-test}"
