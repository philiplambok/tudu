#!/usr/bin/env bash
# Everything worth running before pushing, cheapest first, so an obvious slip
# fails in seconds rather than after the full suite.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

here="$(dirname "${BASH_SOURCE[0]}")"
failed=""

stage() {
    local name="$1"; shift
    echo ""
    echo -e "${BLUE}▶ $name${NC}"
    if "$@"; then
        ok "$name passed"
    else
        fail "$name failed"
        failed="$failed $name"
    fi
}

stage "Format" bash "$here/lint.sh" --fmt-check
stage "Vet"    bash "$here/lint.sh"
stage "Tests"  bash "$here/test.sh"

echo ""
if [ -z "${failed// /}" ]; then
    ok "All checks passed — safe to push"
    exit 0
fi
fail "Failed:${failed}"
exit 1
