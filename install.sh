#!/usr/bin/env bash
# One-line installer for the three editions of the control panel (the source repositories are private).
#
#   curl -fsSL https://raw.githubusercontent.com/vikramful/mysticCP-installer/main/install.sh | sudo bash -s -- [edition] [update] [flags]
#   (already root:  bash <(curl -fsSL https://raw.githubusercontent.com/vikramful/mysticCP-installer/main/install.sh) [edition] ...)
#   NOTE: "sudo bash <(curl ...)" does NOT work: sudo closes the /dev/fd/63 pipe before bash can read it.
#
# It checks the server, asks for a GitHub user name + fine-grained token with read access to the edition's repository,
# downloads that repository's tarball to /opt/cp-src/<edition>/<sha>/ and runs its ./onego.sh install|update.
# The token is never put on a command line, never written outside a private temporary directory, never logged.
# The executable part is one function, so bash parses all of it before running anything (safe when piped into bash).
set -euo pipefail
umask 077

readonly SRC_ROOT=/opt/cp-src
readonly API="${INSTALLER_API_URL:-https://api.github.com}"   # override only for tests (must be https)
readonly UA="cp-installer/1"

repo_for() {
    case "$1" in
        erp) echo vikramful/mysticCP-ERP ;;
        single) echo vikramful/mysticCP-standalone-single-host ;;
        remote) echo vikramful/mysticCP-standalone-remote-host ;;
        *) return 1 ;;
    esac
}

if [ -t 2 ]; then B=$'\033[1m'; R=$'\033[31m'; N=$'\033[0m'; else B=; R=; N=; fi
say() { printf '%s==>%s %s\n' "$B" "$N" "$*" >&2; }
die() { printf '%sERROR:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

usage() {
    cat <<'USAGE'
Usage: install.sh [erp|single|remote] [install|update] [installer flags] [edition flags]

  curl -fsSL https://raw.githubusercontent.com/vikramful/mysticCP-installer/main/install.sh | sudo bash -s -- erp
  curl -fsSL https://raw.githubusercontent.com/vikramful/mysticCP-installer/main/install.sh | sudo bash -s -- erp update

Editions: erp (hosted ERP), single (standalone, single host), remote (standalone, remote hosts); no edition = menu.
Installer flags:
  --ref REF          branch, tag or commit to install (default: main)
  --tarball FILE     install from a local .tar.gz instead of GitHub (testing; no token)
  --source-dir DIR   run DIR/onego.sh directly (testing; no download)
  --help             this help
Every other flag goes to the edition's onego.sh (e.g. --yes --admin-email ... --panel-port ...; see the README).
Environment: GH_USER and GH_TOKEN skip the prompts (non-interactive installs).
USAGE
}

installer_main() {
    # ------------------------------------------------------------------ cleanup: the token lives only in this process
    WORK=""
    cleanup() {
        unset GH_TOKEN GH_USER 2>/dev/null || true
        if [ -n "$WORK" ] && [ -d "$WORK" ]; then rm -rf -- "$WORK"; fi
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP

    HAVE_TTY=0
    if { : </dev/tty; } 2>/dev/null; then HAVE_TTY=1; fi
    need_tty() { [ "$HAVE_TTY" = 1 ] || die "no terminal for the prompt ($1): run from an interactive SSH session, or $2 (see the README)"; }

    # ------------------------------------------------------------------ arguments
    EDITION="" ACTION=install REF=main TARBALL="" SOURCE_DIR=""
    PASS=()
    case "${1:-}" in erp|single|remote) EDITION=$1; shift ;; esac
    case "${1:-}" in install|update) ACTION=$1; shift ;; esac
    while [ $# -gt 0 ]; do
        case "$1" in
            --ref) [ $# -ge 2 ] || die "--ref needs a value"; REF=$2; shift ;;
            --ref=*) REF=${1#*=} ;;
            --tarball) [ $# -ge 2 ] || die "--tarball needs a file"; TARBALL=$2; shift ;;
            --tarball=*) TARBALL=${1#*=} ;;
            --source-dir) [ $# -ge 2 ] || die "--source-dir needs a directory"; SOURCE_DIR=$2; shift ;;
            --source-dir=*) SOURCE_DIR=${1#*=} ;;
            -h|--help) usage; exit 0 ;;
            *) PASS+=("$1") ;;
        esac
        shift
    done
    [[ $REF =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$ && $REF != *..* ]] || die "invalid --ref '$REF'"
    [ -z "$TARBALL" ] || [ -z "$SOURCE_DIR" ] || die "use either --tarball or --source-dir, not both"

    # ------------------------------------------------------------------ 1. server checks
    [ "$(id -u)" = 0 ] || die "run as root: sudo bash <(curl -fsSL .../install.sh) ..."
    [ -r /etc/os-release ] || die "unsupported OS: /etc/os-release not found (Ubuntu 22.04 or 24.04 x86_64 required)"
    # shellcheck disable=SC1091
    OS_ID="$(. /etc/os-release && echo "${ID:-}/${VERSION_ID:-}")"
    # shellcheck disable=SC1091
    OS_NAME="$(. /etc/os-release && echo "${PRETTY_NAME:-unknown}")"
    case "$OS_ID" in
        ubuntu/22.04|ubuntu/24.04) ;;
        *) die "unsupported OS: $OS_NAME. Ubuntu 22.04 or 24.04 (x86_64) is required." ;;
    esac
    [ "$(uname -m)" = x86_64 ] || die "unsupported architecture: $(uname -m) (x86_64 required)"

    missing=()
    command -v curl >/dev/null || missing+=(curl)
    command -v tar >/dev/null || missing+=(tar)
    command -v gzip >/dev/null || missing+=(gzip)
    [ -f /etc/ssl/certs/ca-certificates.crt ] || missing+=(ca-certificates)
    if [ ${#missing[@]} -gt 0 ]; then
        say "Installing ${missing[*]}"
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -q >/dev/null || die "apt-get update failed (network / mirrors?)"
        apt-get install -y -q --no-install-recommends ca-certificates curl tar gzip >/dev/null || die "could not install ${missing[*]}"
    fi

    # ------------------------------------------------------------------ 2. edition
    if [ -z "$EDITION" ]; then
        need_tty "edition" "pass the edition as the first argument (erp, single or remote)"
        printf '\nWhich edition do you want to %s?\n  1) erp     hosted ERP (customer panel + website + admin)\n  2) single  standalone, single host\n  3) remote  standalone, remote hosts\n' "$ACTION" >/dev/tty
        read -r -p "Choice [1-3]: " choice </dev/tty >/dev/tty 2>&1 || true
        case "${choice:-}" in 1|erp) EDITION=erp ;; 2|single) EDITION=single ;; 3|remote) EDITION=remote ;; *) die "no edition chosen" ;; esac
    fi
    REPO="$(repo_for "$EDITION")" || die "unknown edition '$EDITION' (erp, single or remote)"
    DEST_ROOT="$SRC_ROOT/$EDITION"

    # ------------------------------------------------------------------ helpers
    ORIG_TMPDIR="${TMPDIR-}"; HAD_TMPDIR="${TMPDIR+x}"
    WORK="$(mktemp -d /tmp/cp-installer.XXXXXXXX)"
    chmod 0700 "$WORK"
    export TMPDIR="$WORK"   # anything a tool spools (bash here-docs, curl) stays in the private directory

    # curl with the GitHub credentials. The "user = ..." line reaches curl ONLY on its stdin (-K -): printf is a shell
    # builtin, so the token never appears in any argv (/proc/<pid>/cmdline) or on disk. curl does not forward
    # credentials to another host on redirects (the tarball redirect to codeload carries its own short-lived token).
    # Prints the HTTP status; the body goes to $2.
    gh_get() { # url outfile [extra curl args...]
        local url=$1 out=$2 code; shift 2
        code="$(printf 'user = "%s:%s"\n' "$GH_USER" "$GH_TOKEN" \
            | curl -K - -sS -L --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 --connect-timeout 15 \
                   -A "$UA" -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
                   -o "$out" -w '%{http_code}' "$@" "$url")" || true
        printf '%s' "${code:-000}"
    }

    # Extracts a tarball (GitHub layout: one top directory "<owner>-<repo>-<sha>/") into /opt/cp-src/<edition>/<id>/
    # and points /opt/cp-src/<edition>/current at it. Keeps the previous tree (rollback), deletes older ones.
    install_tree() { # tarball
        local tgz=$1 top id tmp prev
        top="$( { tar -tzf "$tgz" 2>/dev/null || true; } | sed -n '1p')"
        [ -n "$top" ] || die "the tarball is empty or not a .tar.gz: $tgz"
        top="${top%%/*}"
        id="${top##*-}"
        if ! [[ $id =~ ^[0-9a-f]{7,40}$ ]]; then id="$(sha256sum "$tgz" | cut -c1-12)"; fi
        mkdir -p "$DEST_ROOT"; chmod 0700 "$SRC_ROOT" "$DEST_ROOT"
        tmp="$(mktemp -d "$DEST_ROOT/.extract.XXXXXX")"
        # --no-same-owner: files belong to root whatever the archive says; GNU tar refuses absolute paths and "..".
        # umask 022 inside the 0700 root: directories the archive does not list must stay readable for the image build
        # (the app runs as an unprivileged user); /opt/cp-src itself keeps everyone else out.
        ( umask 022; tar -xzf "$tgz" -C "$tmp" --strip-components=1 --no-same-owner ) || { rm -rf -- "$tmp"; die "could not extract the source tarball"; }
        [ -f "$tmp/onego.sh" ] || { rm -rf -- "$tmp"; die "the downloaded source has no onego.sh at its root (wrong repository or --ref?)"; }
        rm -rf -- "$tmp/.git"
        chmod 0700 "$tmp"
        prev="$(readlink "$DEST_ROOT/current" 2>/dev/null || true)"
        if [ "$prev" = "$id" ]; then prev="$(cat "$DEST_ROOT/.previous" 2>/dev/null || true)"; fi
        rm -rf -- "${DEST_ROOT:?}/$id"
        mv -T "$tmp" "$DEST_ROOT/$id"
        ln -sfn "$id" "$DEST_ROOT/.current.new" && mv -Tf "$DEST_ROOT/.current.new" "$DEST_ROOT/current"
        printf '%s\n' "$prev" >"$DEST_ROOT/.previous"
        local d
        for d in "$DEST_ROOT"/*/; do
            d="$(basename "$d")"
            [ "$d" = "$id" ] || [ "$d" = "$prev" ] || [ "$d" = current ] || rm -rf -- "${DEST_ROOT:?}/$d"
        done
        say "Source $EDITION@$id installed in $DEST_ROOT/$id (current)"
    }

    # ------------------------------------------------------------------ 3+4. source
    if [ -n "$SOURCE_DIR" ]; then
        [ -f "$SOURCE_DIR/onego.sh" ] || die "$SOURCE_DIR/onego.sh not found"
        ENTRY="$(cd "$SOURCE_DIR" && pwd)/onego.sh"
        say "Using the local source directory $SOURCE_DIR (no download)"
    elif [ -n "$TARBALL" ]; then
        [ -r "$TARBALL" ] || die "cannot read $TARBALL"
        install_tree "$TARBALL"
        ENTRY="$DEST_ROOT/current/onego.sh"
    else
        [[ $API == https://* ]] || die "INSTALLER_API_URL must be an https:// URL"
        GH_USER="${GH_USER:-}"; GH_TOKEN="${GH_TOKEN:-}"
        export -n GH_USER GH_TOKEN 2>/dev/null || true   # never inherited by child processes
        say "The $EDITION edition is downloaded from the private repository $REPO."
        if [ -z "$GH_USER" ]; then
            need_tty "GitHub user name" "set GH_USER and GH_TOKEN in the environment"
            read -r -p "GitHub user name: " GH_USER </dev/tty 2>/dev/tty || true
        fi
        if [ -z "$GH_TOKEN" ]; then
            need_tty "GitHub token" "set GH_TOKEN in the environment"
            read -r -s -p "GitHub token (fine-grained, read-only Contents on $REPO; input hidden): " GH_TOKEN </dev/tty 2>/dev/tty || true
            printf '\n' >/dev/tty
        fi
        [[ $GH_USER =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,38})$ ]] || die "invalid GitHub user name"
        [[ $GH_TOKEN =~ ^[A-Za-z0-9_]{20,255}$ ]] || die "that does not look like a GitHub token (expected github_pat_... or ghp_...)"

        say "Checking access to $REPO"
        code="$(gh_get "$API/repos/$REPO" "$WORK/repo.json")"
        case "$code" in
            200) ;;
            401) die "GitHub rejected the token (401): it is wrong, expired or revoked. Create a new one (see the README)." ;;
            404) die "no access to $REPO (404): the token must have the repository selected with 'Contents: Read-only', the resource owner must be the repository owner, and your account must have access." ;;
            403) if grep -qi 'rate limit' "$WORK/repo.json" 2>/dev/null; then die "GitHub API rate limit reached (403): wait a few minutes and retry."; fi
                 die "GitHub refused access to $REPO (403): the organisation may require SSO authorisation or approval of fine-grained tokens." ;;
            000) die "cannot reach $API (network, DNS or TLS problem)." ;;
            *) die "unexpected answer from GitHub for $REPO (HTTP $code)." ;;
        esac

        say "Downloading $REPO@$REF"
        code="$(gh_get "$API/repos/$REPO/tarball/$REF" "$WORK/src.tar.gz" --max-time 900)"
        case "$code" in
            200) ;;
            401) die "GitHub rejected the token while downloading (401)." ;;
            404) die "ref '$REF' not found in $REPO, or the token lacks 'Contents: Read-only' on it (404)." ;;
            000) die "the download failed (network problem)." ;;
            *) die "the download failed (HTTP $code)." ;;
        esac
        unset GH_TOKEN GH_USER
        install_tree "$WORK/src.tar.gz"
        ENTRY="$DEST_ROOT/current/onego.sh"
    fi

    # ------------------------------------------------------------------ 5. run the edition's installer
    cleanup
    trap - EXIT INT TERM HUP
    if [ -n "$HAD_TMPDIR" ]; then export TMPDIR="$ORIG_TMPDIR"; else unset TMPDIR; fi
    cd /
    say "Running onego.sh $ACTION ${PASS[*]:-}"
    if [ "$HAVE_TTY" = 1 ]; then
        exec bash "$ENTRY" "$ACTION" "${PASS[@]}" </dev/tty
    else
        exec bash "$ENTRY" "$ACTION" "${PASS[@]}" </dev/null
    fi
}

installer_main "$@"
