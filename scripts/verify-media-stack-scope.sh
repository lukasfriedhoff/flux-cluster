#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

fail() {
  echo "verify-media-stack-scope: $overlay: $*" >&2
  exit 1
}

for overlay in homelab testing-srv3; do
  root=$(kustomize build "overlays/$overlay")
  config=$(yq -r 'select(.kind == "ConfigMap" and .metadata.name == "base-config") | .data | @json' <<< "$root")
  mapfile -d '' -t vars < <(jq -j 'to_entries[] | .key, "=", .value, "\u0000"' <<< "$config")
  render() {
    local path
    path=$(yq -er "select(.kind == \"Kustomization\" and .metadata.name == \"$1\") | .spec.path" <<< "$root")
    kustomize build "$path" | env "${vars[@]}" flux envsubst --strict
  }
  repos=$(render repositories)
  apps=$(render kustomizations)
  suspended=true
  secrets=./secrets/disabled
  if [[ "$overlay" == homelab ]]; then
    suspended=false
    secrets=./secrets/homelab
  fi
  yq -e "select(.kind == \"GitRepository\" and .metadata.name == \"flux-app-media\" and
    .spec.suspend == $suspended and .spec.ref.branch == \"main\")" <<< "$repos" >/dev/null ||
    fail "incorrect media source"
  for name in media-app media-secrets; do
    path=./apps/media
    if [[ "$name" == media-secrets ]]; then path=$secrets; fi
    yq -e "select(.kind == \"Kustomization\" and .metadata.name == \"$name\" and
      .spec.sourceRef.name == \"flux-app-media\" and .spec.path == \"$path\" and
      .spec.suspend == $suspended)" <<< "$apps" >/dev/null || fail "incorrect $name wiring"
  done
  for source in flux-apps flux-cluster; do
    yq -e "select(.kind == \"GitRepository\" and .metadata.name == \"$source\" and
      .spec.ref.branch == \"main\")" <<< "$repos" >/dev/null || fail "$source must track main"
  done
  echo "[$overlay] media and source scope ok"
done
