#!/usr/bin/env bash
set -euo pipefail

script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
image_tag="kafka-dev:4.4.0"

usage() {
  printf 'Usage: %s [--force]\n' "${0##*/}" >&2
  printf 'Builds %s from the adjacent Dockerfile.\n' "$image_tag" >&2
}

force_build=0
case "${1:-}" in
  "") ;;
  --force) force_build=1 ;;
  *) usage; exit 2 ;;
esac
if (( $# > 1 )); then
  usage
  exit 2
fi

if [[ ! -f "$script_dir/Dockerfile" ]]; then
  printf 'Dockerfile is missing: %s/Dockerfile\n' "$script_dir" >&2
  exit 1
fi
if ! command -v docker >/dev/null 2>&1; then
  printf 'Docker CLI is not installed or is not in PATH.\n' >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  printf 'Docker daemon is unavailable. Start Docker and try again.\n' >&2
  exit 1
fi

if (( force_build == 0 )) && docker image inspect "$image_tag" >/dev/null 2>&1; then
  printf 'Image %s already exists; use --force to rebuild it.\n' "$image_tag"
  exit 0
fi

# Use a minimal context so certificate and client files are never sent to the builder.
build_context="$(mktemp -d "${TMPDIR:-/tmp}/kafka-image-build.XXXXXX")"
trap 'rm -rf "$build_context"' EXIT HUP INT TERM
cp "$script_dir/Dockerfile" "$build_context/Dockerfile"

printf 'Building %s from apache/kafka:4.4.0 using Docker’s legacy builder.\n' "$image_tag"
DOCKER_BUILDKIT=0 docker build --tag "$image_tag" "$build_context"
printf 'Built image %s.\n' "$image_tag"
