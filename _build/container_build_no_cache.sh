#!/usr/bin/env sh

# container build fails ("Stream unexpectedly closed") on a Dockerfile over ~13.5 KB, so build a copy without comments
# (this also strips a `# syntax=` directive, so don't add one)
min=$(mktemp "${TMPDIR:-/tmp}/Dockerfile.min.XXXXXX")
trap 'rm -f "$min"' EXIT
grep -v '^[[:space:]]*#' Dockerfile > "$min"

bytes=$(wc -c < "$min")
if [ "$bytes" -gt 13500 ]; then
    echo "ERROR: Dockerfile without comments is ${bytes} bytes, over the ~13,500 byte limit of container build. Aborting." >&2
    exit 1
fi

tag="${USER}-editor:$(date +"%Y-%m-%d")"

container build \
    --cpus 8 \
    --memory 16g \
    --pull \
    -f "$min" \
    --no-cache \
    -t "$tag" \
    . \
    && container image tag "$tag" "${USER}-editor:latest"

echo "Running: 'container image ls'"
container image ls

echo "Killing builder (no need to keep, not desiring cache)."
container builder delete --force

echo "Running: 'container ls -a'"
container ls -a

#   --progress plain \
