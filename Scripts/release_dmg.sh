#!/usr/bin/env bash
# Run before building and again immediately before the create-only publish step.
set -euo pipefail

mode="${1:?expected check or publish}"
tag="${2:?expected a release tag}"
if [[ ! "$tag" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+(-beta\.[1-9][0-9]*)?$ ]]; then
  echo "Invalid release tag: $tag" >&2
  exit 1
fi
if [[ "$GITHUB_REF" != refs/heads/main && "$GITHUB_REF" != "refs/tags/$tag" ]]; then
  echo "Release from main or the matching tag only." >&2
  exit 1
fi

source_sha="$(git rev-parse HEAD)"
if [[ "$source_sha" != "$(git rev-parse --verify "${GITHUB_SHA}^{commit}")" ]]; then
  echo "The checkout must match the workflow commit." >&2
  exit 1
fi

# Resolve annotated tags to commits. A new manual tag is created only on publish.
refs="$(git ls-remote --tags origin "refs/tags/$tag" "refs/tags/$tag^{}")"
remote_sha="$(awk '/\^\{\}$/ { peeled = $1 } { raw = $1 } END { print peeled ? peeled : raw }' <<< "$refs")"
if [[ -n "$remote_sha" && "$remote_sha" != "$source_sha" ]]; then
  echo "Tag $tag belongs to a different commit. Choose a new version." >&2
  exit 1
fi
if [[ -z "$remote_sha" && "$GITHUB_REF" == "refs/tags/$tag" ]]; then
  echo "Tag $tag no longer exists on origin." >&2
  exit 1
fi

# An API failure must not be treated as an unused version. Include drafts so
# that a partially uploaded release is never replaced by an automatic retry.
released="$(gh api --paginate "repos/${GITHUB_REPOSITORY}/releases?per_page=100" --jq '.[].tag_name')"
if grep -Fxq "$tag" <<< "$released"; then
  echo "Release or draft $tag already exists. Inspect it before proceeding." >&2
  exit 1
fi

case "$mode" in
  check) exit 0 ;;
  publish) ;;
  *) echo "Expected check or publish." >&2; exit 1 ;;
esac

version="${tag#v}"
assets=()
for suffix in apple-silicon apple-silicon-no-core intel intel-no-core; do
  file="MihoLens-${version}-${suffix}.dmg"
  (cd dist && shasum -a 256 -c "$file.sha256")
  assets+=("dist/$file" "dist/$file.sha256")
done

options=(--target "$source_sha" --title "MihoLens $version" --notes-file release.md)
if [[ -n "$remote_sha" ]]; then
  options+=(--verify-tag)
fi
if [[ "$version" == *-beta.* ]]; then
  options+=(--prerelease --latest=false)
else
  options+=(--generate-notes)
fi
# Do not edit existing releases or replace their assets.
gh release create "$tag" "${options[@]}" "${assets[@]}"
