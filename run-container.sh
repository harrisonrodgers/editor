#!/usr/bin/env bash

IMAGE=${USER}-editor
# Also the hostname: Apple container has no --hostname and uses the name, cut at its first dot
NAME="${HOSTNAME%%.*}"
VERSION=latest

REX_SOCKET="${HOME}/.local/state/${NAME}/rex.sock"
for SSH_PUBKEY in "${SSH_PUBKEY-}" ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub; do [ -r "$SSH_PUBKEY" ] && break; done

attach() {
    echo "rex -S unix://${REX_SOCKET}"
    [ -r "$SSH_PUBKEY" ] && echo "rex -S ssh://${USER}@${HOSTNAME}:1137"
    echo "Or a plain shell: container exec -it \"${NAME}\" zsh -l"
    exit 0
}

if container ls --quiet 2>/dev/null | grep -qx -- "$NAME"; then
    echo "Instance already exists."
    attach
fi

echo "Creating new instance, no existing instance running."

install -d -m 700 "${REX_SOCKET%/*}"
rm -f "$REX_SOCKET"
rex_args=(--publish-socket "${REX_SOCKET}:/home/${USER}/.local/state/rex/run/server.sock")
if [ -r "$SSH_PUBKEY" ]; then
    grep -q "PRIVATE KEY" "$SSH_PUBKEY" && {
        echo "${SSH_PUBKEY} is a private key" >&2
        exit 1
    }
    rex_args+=(--publish "0.0.0.0:1137:1137" --env "SSH_AUTHORIZED_KEYS=$(cat "$SSH_PUBKEY")")
fi

# shellcheck disable=SC2016 # the `bash -lc` script is single-quoted on purpose: it expands in the container
container run \
    --cpus 8 \
    --memory 16g \
    --rm \
    -it \
    -d \
    --name "$NAME" \
    --env-file env \
    --cap-add CAP_SYS_PTRACE \
    --cap-add CAP_NET_ADMIN \
    --network default,mtu=1500 \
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

        # Install each time spawning a new container to get the latest possible version. From nixpkgs master, not the
        # `nixpkgs` registry entry (nixpkgs-unstable): master gets claude-code updates sooner.
        nix profile add github:NixOS/nixpkgs/master#claude-code --refresh --impure || echo "claude-code install failed" >&2

        # On stop, sign the Tailscale node out: the ephemeral device is deleted at once, so the next start gets the
        # same name (not <name>-1). Waiting in the background lets bash run the trap; `exec sleep` would never run it.
        trap '\''rex server tailscale logout --autostart=false --timeout 4s >/dev/null 2>&1; exit 0'\'' TERM INT
        sleep infinity &
        wait
    ' >/dev/null || exit 1

attach
