#!/usr/bin/env bash
# One step: create/update the ImageStream + BuildConfig and build the image inside the cluster.
# Usage: ./build.sh [base-imagestream] [base-tag]     (default: pytorch 3.5)
# The build runs in the cluster; this script only follows it (Ctrl+C does not stop the build).
set -euo pipefail
cd "$(dirname "$0")"

NS=redhat-ods-applications
NAME=custom-training-workbench
BASE_IS=${1:-pytorch}
BASE_TAG=${2:-3.5}
START=$SECONDS
elapsed() { printf '%dm%02ds' $(((SECONDS - START) / 60)) $(((SECONDS - START) % 60)); }

echo "🔎 [1/5] Reading base image digest from ImageStream $BASE_IS:$BASE_TAG"
BASE_IMAGE=$(oc get imagestream "$BASE_IS" -n "$NS" \
  -o jsonpath="{.spec.tags[?(@.name==\"$BASE_TAG\")].from.name}")
[[ "$BASE_IMAGE" == *@sha256:* ]] || { echo "❌ No digest found for $BASE_IS:$BASE_TAG (got '$BASE_IMAGE')" >&2; exit 1; }
echo "   $BASE_IMAGE"

echo "📝 [2/5] Applying ImageStream + BuildConfig"
oc apply -k .
# Binary builds ignore `oc start-build --build-arg`, so the digest is set on the BuildConfig itself.
oc patch buildconfig "$NAME" -n "$NS" --type merge \
  -p "{\"spec\":{\"strategy\":{\"dockerStrategy\":{\"buildArgs\":[{\"name\":\"BASE_IMAGE\",\"value\":\"$BASE_IMAGE\"}]}}}}"

# `oc start-build --from-dir` prints one "." per progress tick; keep them all on the same line.
join_dots() {
  awk 'BEGIN { open = 0 }
       /^\.+$/ { printf "%s", $0; fflush(); open = 1; next }
       { if (open) { printf "\n"; open = 0 } print; fflush() }
       END { if (open) printf "\n" }'
}

echo "📤 [3/5] Uploading sources and starting the build"
BUILD=$(oc start-build "$NAME" -n "$NS" --from-dir=. -o name 2> >(join_dots >&2))
sleep 0.3   # let the stderr filter flush before the next message
echo "🏗️  [4/5] $BUILD started (follow it later with: oc logs -f $BUILD -n $NS)"

# Heartbeat: the base image pull and the pip install can be silent for minutes.
( while sleep 30; do
    echo "⏳ $(elapsed) - build phase: $(oc get "$BUILD" -n "$NS" -o jsonpath='{.status.phase}' 2>/dev/null)"
  done ) &
HEARTBEAT=$!
trap 'kill $HEARTBEAT 2>/dev/null || true' EXIT

# Emoji hints on the key lines of the build log; everything else is passed through.
oc logs -f "$BUILD" -n "$NS" | awk '
  /^Pulling image/                  { print "📥 Pulling the base image (~12 GB, may be silent for a few minutes)" }
  /^STEP [0-9]+\/[0-9]+:/           { split($2, s, ":"); print "🧱 Containerfile step " s[1] }
  /^Successfully installed/         { print "📦 pip install finished" }
  /^smoke OK/                       { print "🧪 Smoke test passed" }
  /^--- package diff vs base ---/   { print "📋 Packages added vs base:" }
  /^Pushing image/                  { print "🚀 Pushing the image to the internal registry" }
  /^Push successful/                { print "🚀 Push finished" }
  { print; fflush() }' || true

# oc logs can return before the final phase is set; wait for it.
while PHASE=$(oc get "$BUILD" -n "$NS" -o jsonpath='{.status.phase}'); do
  case "$PHASE" in New|Pending|Running) sleep 3 ;; *) break ;; esac
done

echo "🏁 [5/5] Build $PHASE after $(elapsed)"
if [[ "$PHASE" == Complete ]]; then
  echo "✅ Image: image-registry.openshift-image-registry.svc:5000/$NS/$NAME:3.5"
  echo "   Dashboard: Settings > Workbench images > \"CUSTOM | Training Workbench ...\""
else
  echo "❌ Build failed. Logs: oc logs build/${BUILD#*/} -n $NS" >&2
  exit 1
fi
