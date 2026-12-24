# `system-upgrade --flake`: move this machine to a GitHub flake. The prelude of
# nixos-common's system-upgrade (nixosCommon.upgrade), which does everything else:
# without --flake, control falls through to it. TOKEN_FILE is set in nix.nix, and
# REBUILD and ELEVATE by nixos-common.

usage() {
  cat <<EOF
Usage: system-upgrade [OPTION]

Upgrade this system. With no option, upgrade from the source it already tracks.

Options:
  --flake <ref>  Switch this machine to a GitHub repository and track it from
                 now on. <ref> is one of:
                   github:OWNER/REPO[/BRANCH][#CONFIG]
                   https://github.com/OWNER/REPO[#CONFIG]
                 Without #CONFIG, uses nixosConfigurations.default if the
                 repository has it, else the one named after this host.
                 Asks for an access token if the repository is private.
  --force        Rebuild even if that source is already active.
  -h, --help     Show this help and exit.
EOF
}

die() {
  echo "system-upgrade: $*" >&2
  exit 1
}

confirm() {
  local answer
  [ -t 0 ] || die "cannot ask for confirmation without a terminal"
  read -r -p "$1 [y/N] " answer
  [[ "$answer" == [yY] ]]
}

# Nix settings for one command, so the token is never on a command line.
with_token() {
  if [ -n "$TOKEN" ]; then
    NIX_CONFIG="${NIX_CONFIG:-}"$'\n'"access-tokens = github.com=$TOKEN" "$@"
  else
    "$@"
  fi
}

switch_to_flake() {
  local ref="$1" url attr="" meta errors names target source has_key=""

  case "$ref" in
    *'#'*)
      attr="${ref#*#}"
      url="${ref%%#*}"
      ;;
    *) url="$ref" ;;
  esac
  case "$url" in
    https://github.com/*)
      url="${url#https://github.com/}"
      url="${url%/}"
      url="github:${url%.git}"
      ;;
    github:*) ;;
    *) die "--flake needs a github: reference or a https://github.com/ URL, not '$ref'" ;;
  esac

  errors=$(mktemp)
  # shellcheck disable=SC2064
  trap "rm -f '$errors'" EXIT

  if ! meta=$(nix flake metadata --refresh --json "$url" 2>"$errors"); then
    if ! grep -qE 'HTTP error (401|403|404)' "$errors"; then
      cat "$errors" >&2
      die "cannot fetch $url"
    fi
    echo "Cannot read $url: it is private, or it does not exist." >&2
    [ -t 0 ] || die "cannot ask for a token without a terminal"
    echo "Use a fine-grained token with read-only Contents access to the repository." >&2
    read -r -s -p "GitHub token: " TOKEN
    echo >&2
    [[ "$TOKEN" =~ ^[A-Za-z0-9_]+$ ]] || die "that does not look like a GitHub token"
    meta=$(with_token nix flake metadata --refresh --json "$url") || die "cannot fetch $url with that token"
  fi

  if [ -z "$attr" ]; then
    names=$(with_token nix eval --json "$url#nixosConfigurations" --apply builtins.attrNames) \
      || die "cannot list the configurations in $url"
    for attr in default "$(uname -n)" ""; do
      [ -n "$attr" ] || die "$url has neither a 'default' nor a '$(uname -n)' configuration; add #CONFIG"
      jq -e --arg a "$attr" 'index($a) != null' <<<"$names" >/dev/null && break
    done
  fi

  echo "Checking $url#$attr..." >&2
  target=$(with_token nix eval --json \
    "$url#nixosConfigurations.\"$attr\".config" \
    --apply 'c: (c.microDesktop or { }).upgradeFlake or null') \
    || die "cannot evaluate $url#$attr"
  target=$(jq -r '. // empty' <<<"$target")

  local warnings=0
  if [ -z "$target" ]; then
    warnings=1
    echo "Warning: $url#$attr does not set microDesktop.upgradeFlake. After this switch, the" >&2
    echo "daily upgrade goes back to /etc/nixos and can undo it." >&2
  elif [ "$target" != "$url#$attr" ]; then
    echo "Note: after this switch, the daily upgrade follows $target" >&2
  fi

  # Not the metadata's path: recent Nix names one without putting the source there.
  source=$(with_token nix flake prefetch --json "$url" | jq -r '.storePath // empty') || true
  if [ -d "$source" ]; then
    has_key=$(find "$source" -path '*/secrets/key.age' -print -quit)
  fi
  if [ -n "$has_key" ] && [ ! -e /etc/agenix/key ]; then
    warnings=1
    echo "Warning: the repository has its own secrets identity, and /etc/agenix/key is missing," >&2
    echo "so its secrets will not decrypt. To install it first, from a clone of the repository:" >&2
    echo "  age -d -i ~/.ssh/<KEY> secrets/key.age | sudo install -D -m 0400 /dev/stdin /etc/agenix/key" >&2
  fi

  if [ "$warnings" -ne 0 ]; then
    confirm "Switch anyway?" || die "aborted, nothing changed"
  fi

  with_token "$REBUILD" switch --refresh --flake "$url#$attr" || die "switch failed"

  # Can the new system fetch the repository by itself? Its own token, if the
  # repository carries one, takes precedence over the one stored here.
  if [ -n "$TOKEN" ]; then
    rm -f "$TOKEN_FILE"
    if ! nix flake metadata --refresh "$url" >/dev/null 2>&1; then
      mkdir -p "$(dirname "$TOKEN_FILE")"
      (
        umask 077
        printf 'access-tokens = github.com=%s\n' "$TOKEN" >"$TOKEN_FILE"
      )
      if nix flake metadata --refresh "$url" >/dev/null 2>&1; then
        echo "Token saved to $TOKEN_FILE (readable by root only)." >&2
      else
        echo "Warning: the new system cannot fetch $url on its own, so the daily upgrade will fail." >&2
        echo "Its configuration does not read $TOKEN_FILE; give it a token through the repository." >&2
      fi
    fi
  fi

  echo "Switched to $url#$attr." >&2
}

FLAKE_ARG=""
case "${1:-}" in
  -h | --help)
    usage
    exit 0
    ;;
  --flake)
    [ $# -eq 2 ] && [ -n "$2" ] || die "--flake takes one value, and no other option"
    FLAKE_ARG="$2"
    ;;
  --flake=?*)
    [ $# -eq 1 ] || die "--flake takes no other option"
    FLAKE_ARG="${1#--flake=}"
    ;;
esac

if [ -n "$FLAKE_ARG" ]; then
  if [ "$(id -u)" -ne 0 ]; then
    exec "${ELEVATE[@]}" "$0" --flake "$FLAKE_ARG"
  fi
  TOKEN=""
  switch_to_flake "$FLAKE_ARG"
  exit 0
fi
