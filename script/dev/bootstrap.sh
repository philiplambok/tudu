#!/usr/bin/env bash
# One command from a fresh clone to a running stack.
#
# The individual steps are all available as their own tasks; this runs them in
# the right order, is safe to re-run at any point, and stops with a specific
# instruction the moment something needs a human.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

here="$(dirname "${BASH_SOURCE[0]}")"
step=0
total=5

announce() {
    step=$((step + 1))
    echo ""
    echo -e "${BLUE}▶ [${step}/${total}] $*${NC}"
}

echo ""
info "🚀 Bootstrapping tudu"
info "   Repo:      $REPO_ROOT"
info "   Workspace: ${WORKSPACE_NAME}  (app ${APP_PORT}, postgres ${POSTGRES_PORT})"

announce "Checking host prerequisites"
bash "$here/preflight.sh" || exit 1

announce "Installing the toolchain (go, pitchfork)"
if command -v mise >/dev/null 2>&1; then
    mise install || die "mise install failed"
    ok "Toolchain installed"
else
    die "mise not found. Install it: https://mise.jdx.dev/getting-started.html"
fi

announce "Pulling the PostgreSQL image"
bash "$here/services.sh" init || exit 1

announce "Starting PostgreSQL"
# The postgres image runs initdb on first boot and creates the role and
# database from compose.yml's environment, so there is no cluster to prepare.
bash "$here/services.sh" up || exit 1

announce "Dependencies, config and migrations"
bash "$here/install-deps.sh" || exit 1
bash "$here/setup.sh" || exit 1

echo ""
ok "Bootstrap complete"
echo ""
info "  mise run dev       start the server (live reload, in the background)"
info "  mise run dev:ui    pitchfork's dashboard"
info "  mise run test      run the tests"
info "  mise run doctor    re-check everything"
info "  mise tasks         see every available task"
echo ""
info "  The API will be on http://localhost:${APP_PORT}  (Swagger: /swagger/)"
echo ""
