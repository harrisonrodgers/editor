#!/usr/bin/env bash

IMAGE=${USER}-editor
# Also the hostname: Apple container has no --hostname and uses the name, cut at its first dot
NAME="${HOSTNAME%%.*}-editor"
VERSION=$(date +"%Y-%m-%d")

REX_SOCKET="${HOME}/.local/state/${NAME}/rex.sock"
SSH_PORT=2222
for SSH_PUBKEY in "${SSH_PUBKEY-}" ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub; do [ -r "$SSH_PUBKEY" ] && break; done
ATTACH=${ATTACH-1} # ATTACH=0: only start the container, e.g. to use rex instead of tmux

# Attach to the tmux session "0", creating it if it doesn't exist.
# Uses exec rather than attach so bracketed paste works (no more :set paste).
attach() {
    [ "$ATTACH" = 0 ] && exit 0
    exec container exec -it "$NAME" tmux new-session -A -s 0
}

if container ls --quiet 2>/dev/null | grep -qx -- "$NAME"; then
    echo "Attaching to existing instance."
    attach
fi

echo "Creating new instance, no existing instance running."

install -d -m 700 "${REX_SOCKET%/*}"
rm -f "$REX_SOCKET"
rex_args=(--publish-socket "${REX_SOCKET}:/home/${USER}/.local/state/rex/run/server.sock")
if [ -r "$SSH_PUBKEY" ]; then
    grep -q "PRIVATE KEY" "$SSH_PUBKEY" && { echo "${SSH_PUBKEY} is a private key" >&2; exit 1; }
    rex_args+=(--publish "0.0.0.0:${SSH_PORT}:22" --env "SSH_AUTHORIZED_KEYS=$(cat "$SSH_PUBKEY")")
fi

container run \
    --cpus 8 \
    --memory 16g \
    --rm \
    -it \
    -d \
    --name "$NAME" \
    --env-file env \
    --cap-add CAP_SYS_PTRACE \
    -v "${PWD}":/host \
    "${rex_args[@]}" \
    --workdir "/sandbox/${USER}/" \
    "${IMAGE}:${VERSION}" \
    bash -lc '
        set -e

        git config --global user.name "Harrison Rodgers"
        git config --global user.email "hrod1137@uni.sydney.edu.au"

        # Rex server (and sshd); a failure shows in `container logs` instead of stopping the container
        "$HOME/.local/bin/,rex-start" || echo ",rex-start failed" >&2

        # Install each time spawning a new container to get the latest possible version
        nix profile add nixpkgs#claude-code --refresh --impure

        exec sleep infinity
    ' >/dev/null

echo "rex -S unix://${REX_SOCKET}"
[ -r "$SSH_PUBKEY" ] && echo "rex -S ssh://${USER}@127.0.0.1:${SSH_PORT}"

attach
