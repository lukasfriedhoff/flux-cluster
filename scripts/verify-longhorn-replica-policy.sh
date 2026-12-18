#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
manifest="${repo_root}/overlays/homelab/longhorn-replica-policy/replica-policy.yaml"

fail() {
  printf '[longhorn-replica-policy-test] FAIL: %s\n' "$*" >&2
  exit 1
}

grep -q 'kind: ClusterRole' "$manifest" \
  || fail "policy must use cluster-scoped RBAC"
grep -q 'kind: ClusterRoleBinding' "$manifest" \
  || fail "policy must bind cluster-scoped RBAC"
grep -q 'persistentvolumes' "$manifest" \
  || fail "policy must inspect PersistentVolumes"
grep -q 'storageclasses' "$manifest" \
  || fail "policy must inspect StorageClasses"
grep -q "parameters.numberOfReplicas" "$manifest" \
  || fail "StorageClass numberOfReplicas must be the source of truth"
grep -Fq "longhorn.h4xx.io/replica-policy" "$manifest" \
  || fail "policy must support emergency disable annotations"
grep -Fq "longhorn.h4xx.io/replica-count" "$manifest" \
  || fail "policy must support explicit emergency replica overrides"
grep -q 'schedule: "\*/5 \* \* \* \*"' "$manifest" \
  || fail "policy must reconcile every five minutes"

if grep -q 'namespace != "media"' "$manifest"; then
  fail "media volumes must not be excluded from replica reconciliation"
fi

kustomize build "${repo_root}/overlays/homelab/longhorn-replica-policy" >/dev/null \
  || fail "replica policy overlay does not render"

# Run the policy with an isolated fake API. A failed or stale PVC read must
# produce a failing job with no patch, even on a lower-replica StorageClass.
policy=$(yq -er 'select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec.containers[0].command[-1]' "$manifest")
kubectl() {
  case "$*" in
    *"get settings.longhorn.io"*) echo 1 ;;
    *"get persistentvolumes"*)
      echo '{"items":[{"metadata":{"name":"pv"},"spec":{"csi":{"driver":"driver.longhorn.io","volumeHandle":"vol"},"storageClassName":"one","claimRef":{"namespace":"test","name":"photos"}},"status":{"phase":"Bound"}}]}' ;;
    *"get persistentvolumeclaim"*)
      case "$scenario" in
        failure) return 1 ;;
        stale) echo '{"spec":{"volumeName":"rebound"}}' ;;
        override) echo '{"spec":{"volumeName":"pv"},"metadata":{"annotations":{"longhorn.h4xx.io/replica-count":"2"}}}' ;;
        disabled) echo '{"spec":{"volumeName":"pv"},"metadata":{"annotations":{"longhorn.h4xx.io/replica-policy":"disabled"}}}' ;;
        default) echo '{"spec":{"volumeName":"pv"}}' ;;
      esac ;;
    *"get storageclass"*) echo 1 ;;
    *"get volumes.longhorn.io"*) echo 2 ;;
    *"patch volumes.longhorn.io"*) echo PATCH ;;
    *) return 2 ;;
  esac
}
export -f kubectl
for scenario in failure stale override disabled default; do
  status=0
  output=$(scenario="$scenario" bash -ceu "$policy" 2>&1) || status=$?
  case "$scenario" in
    failure|stale) [[ $status != 0 && "$output" != *PATCH* ]] || fail "$scenario" ;;
    override|disabled) [[ $status == 0 && "$output" != *PATCH* ]] || fail "$scenario" ;;
    default) [[ $status == 0 && "$output" == *PATCH* ]] || fail "$scenario" ;;
  esac
done

printf '[longhorn-replica-policy-test] policy ok\n'
