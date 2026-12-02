#!/usr/bin/env bash

IMAGE=${USER}-editor
NAME="${HOSTNAME%%.*}" # also the hostname, as in run-container.sh
VERSION=latest

for SSH_PUBKEY in "${SSH_PUBKEY-}" ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub; do [ -r "$SSH_PUBKEY" ] && break; done

attach() {
    [ -r "$SSH_PUBKEY" ] && echo "rex -S ssh://${USER}@${HOSTNAME}:1137"
    echo "To attach run: docker exec -it \"${NAME}\" tmux new-session -A -s 0"
    exit 0
}

if [ "$(docker container inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = "true" ]; then
    echo "Instance already exists."
    attach
fi

echo "Creating new instance, no existing instance running."

rex_args=()
if [ -r "$SSH_PUBKEY" ]; then
    grep -q "PRIVATE KEY" "$SSH_PUBKEY" && {
        echo "${SSH_PUBKEY} is a private key" >&2
        exit 1
    }
    rex_args+=(--publish "0.0.0.0:1137:1137" --env "SSH_AUTHORIZED_KEYS=$(cat "$SSH_PUBKEY")")
fi

docker run \
    --rm \
    -it \
    -d \
    --name "$NAME" \
    --hostname "$NAME" \
    --env-file env \
    --cap-add=SYS_PTRACE \
    --security-opt seccomp=unconfined \
    --security-opt apparmor=unconfined \
    --security-opt systempaths=unconfined \
    -v "${PWD}":/host \
    "${rex_args[@]}" \
    --workdir "/sandbox/${USER}/" \
    "${IMAGE}:${VERSION}" \
    bash -lc '
        set -e

        git config --global user.name "Harrison Rodgers"
        git config --global user.email "hrod1137@uni.sydney.edu.au"

        # Rex server (and sshd); a failure shows in `docker logs` instead of stopping the container
        "$HOME/.local/bin/,rex-start" || echo ",rex-start failed" >&2

        # Install each time spawning a new container to get the latest possible version
        nix profile add nixpkgs#claude-code --refresh --impure || echo "claude-code install failed" >&2

        exec sleep infinity
    ' >/dev/null || exit 1

attach
