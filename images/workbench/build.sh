#!/usr/bin/env bash
# One step: create/update the ImageStream + BuildConfig and build the image inside the cluster.
# Usage: ./build.sh [base-imagestream] [base-tag]     (default: pytorch 3.5)
set -euo pipefail
cd "$(dirname "$0")"

NS=redhat-ods-applications
BASE_IS=${1:-pytorch}
BASE_TAG=${2:-3.5}

# Digest of the official base, read from the cluster ImageStream (spec.tags[].from = manifest list).
BASE_IMAGE=$(oc get imagestream "$BASE_IS" -n "$NS" \
  -o jsonpath="{.spec.tags[?(@.name==\"$BASE_TAG\")].from.name}")
[[ "$BASE_IMAGE" == *@sha256:* ]] || { echo "No digest found for $BASE_IS:$BASE_TAG (got '$BASE_IMAGE')" >&2; exit 1; }
echo "Base image: $BASE_IMAGE"

oc apply -k .
# Binary builds ignore `oc start-build --build-arg`, so the digest is set on the BuildConfig itself.
oc patch buildconfig custom-training-workbench -n "$NS" --type merge \
  -p "{\"spec\":{\"strategy\":{\"dockerStrategy\":{\"buildArgs\":[{\"name\":\"BASE_IMAGE\",\"value\":\"$BASE_IMAGE\"}]}}}}"
oc start-build custom-training-workbench -n "$NS" --from-dir=. --follow
