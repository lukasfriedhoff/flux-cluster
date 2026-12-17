#!/usr/bin/env bash
set -euo pipefail

cluster_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
apps_root="${FLUX_APPS_REPO:-${cluster_root}/../flux-apps}"
media_root="${FLUX_APP_MEDIA_REPO:-${cluster_root}/../flux-app-media}"
kustomizations_dir="${cluster_root}/base/kustomizations/infra"

need() {
  command -v "$1" >/dev/null 2>&1 || {
    printf '[flux-app-path-test] missing required command: %s\n' "$1" >&2
    exit 1
  }
}

fail() {
  printf '[flux-app-path-test] FAIL: %s\n' "$*" >&2
  exit 1
}

need kustomize
need yq

[ -d "$apps_root/apps" ] || fail "flux-apps repo not found at ${apps_root}; set FLUX_APPS_REPO"

need flux

found=0
skipped=0
while IFS= read -r file; do
  refs=$(yq -r 'select(.kind == "Kustomization" and .spec.path != null) |
    [.spec.sourceRef.name, .spec.path] | @tsv' "$file" | flux envsubst)
  while IFS=$'\t' read -r source app_path; do
    [[ "$app_path" == ./apps/* ]] || continue
    case "$source" in
      flux-apps) root=$apps_root ;;
      flux-app-media)
        root=$media_root
        if [ ! -d "$root" ] && [ -z "${FLUX_APP_MEDIA_REPO:-}" ]; then
          printf '[flux-app-path-test] SKIP external checkout missing for %s/%s (set FLUX_APP_MEDIA_REPO)\n' "$source" "$app_path" >&2
          skipped=$((skipped + 1))
          continue
        fi
        ;;
      *) fail "$file: unknown source $source for $app_path" ;;
    esac
    app_dir="$root/${app_path#./}"
    [ -f "$app_dir/kustomization.yaml" ] || fail "$file: $source/$app_path is missing kustomization.yaml"
    kustomize build "$app_dir" >/dev/null || fail "$file: $source/$app_path failed kustomize build"
    found=$((found + 1))
  done <<< "$refs"
done < <(find "$kustomizations_dir" -type f -name '*.yaml' | sort)

[ "$found" -gt 0 ] || fail "no flux app paths found under $kustomizations_dir"
printf '[flux-app-path-test] verified %s app paths, skipped %s\n' "$found" "$skipped"
