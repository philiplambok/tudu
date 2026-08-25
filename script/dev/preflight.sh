#!/usr/bin/env bash
# Check the host has what this stack needs BEFORE anything slow or cryptic
# happens.
#
# The list is short, because mise supplies the toolchain and a container
# supplies the database. What is left is what the host genuinely runs: Docker
# for PostgreSQL, curl for health checks, and a C toolchain because
# docker-compose.dev.yml built with CGO_ENABLED=1 and `go test -race` needs one.
#
# Every check prints the install command for the host it is running on, not a
# Debian name with a macOS footnote — the line should be copy-pasteable as
# printed. Exits non-zero only when something is genuinely missing, so it is
# safe to chain in front of other tasks.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

HOST_OS="$(host_os)"

if [ "$HOST_OS" = "macos" ] && command -v brew >/dev/null 2>&1; then
    HOST_PM="brew";  INSTALL_CMD="brew install"
elif [ "$HOST_OS" = "linux" ] && command -v apt-get >/dev/null 2>&1; then
    HOST_PM="apt";   INSTALL_CMD="sudo apt-get install -y"
elif [ "$HOST_OS" = "linux" ] && command -v dnf >/dev/null 2>&1; then
    HOST_PM="dnf";   INSTALL_CMD="sudo dnf install -y"
else
    HOST_PM="none";  INSTALL_CMD=""
fi

missing_pkgs=""   # space-separated package names for this host
missing_bins=""   # the binaries behind them, for the special-case hints

# need_binary <binary> <apt-package> <brew-package> [dnf-package]
#
# A package name of "-" means "this host installs it some other way" (macOS has
# no build-essential formula — the C toolchain is the Xcode command line tools)
# and is handled by the hint block below.
need_binary() {
    local bin="$1" apt_pkg="$2" brew_pkg="$3" dnf_pkg="${4:-$2}" pkg

    command -v "$bin" >/dev/null 2>&1 && return 0

    case "$HOST_PM" in
        apt)  pkg="$apt_pkg" ;;
        brew) pkg="$brew_pkg" ;;
        dnf)  pkg="$dnf_pkg" ;;
        *)    pkg="$apt_pkg" ;;
    esac

    missing_bins="$missing_bins $bin"
    case " $missing_pkgs " in
        *" $pkg "*) ;;
        *) [ "$pkg" != "-" ] && missing_pkgs="$missing_pkgs $pkg" ;;
    esac
}

has_missing_bin() { case " $missing_bins " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

info "🔎 Checking host prerequisites (${HOST_OS})..."

#           binary  apt              brew    dnf
need_binary gcc     build-essential  -       gcc
need_binary curl    curl             curl    curl
need_binary git     git              git     git
need_binary docker  docker-ce        -       docker-ce

if [ -z "${missing_bins// /}" ]; then
    ok "Host binaries present"
else
    fail "Missing host prerequisite(s):${missing_bins}"
    echo ""

    if [ "$HOST_PM" = "none" ] && [ "$HOST_OS" = "macos" ]; then
        info "Homebrew is not installed, and it is how the rest of these arrive:"
        echo ""
        echo '    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
        echo ""
    elif [ -n "$INSTALL_CMD" ] && [ -n "${missing_pkgs// /}" ]; then
        info "Install them with:"
        echo ""
        echo "   ${INSTALL_CMD}${missing_pkgs}"
        echo ""
    fi

    # The two that no package-manager line above actually covers.
    if [ "$HOST_OS" = "macos" ] && has_missing_bin gcc; then
        info "The C toolchain is the Xcode command line tools, not a formula:"
        echo ""
        echo "    xcode-select --install"
        echo ""
    fi

    if has_missing_bin docker; then
        if [ "$HOST_OS" = "macos" ]; then
            info "Docker on macOS is Docker Desktop (or colima, if you prefer no VM app):"
            echo ""
            echo "    brew install --cask docker      # then launch it once"
            echo ""
        else
            info "Docker Engine is not in Debian/Ubuntu's own repositories — follow:"
            echo "    https://docs.docker.com/engine/install/"
            echo ""
        fi
    fi

    info "Then re-run:  mise run bootstrap"
    exit 1
fi

# The daemon and the v2 compose plugin, separately from the binary: "installed"
# and "usable" are different failures with different fixes, and require_docker
# already knows how to tell them apart.
require_docker
ok "Docker daemon and compose plugin usable"

ok "All prerequisites present"
