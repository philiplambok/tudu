#!/usr/bin/env bash
# Code generation. api/openapi.yml is the source of truth; the generated types
# are committed, so this is run after editing the spec and the diff reviewed.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

case "${1:-openapi}" in
    openapi)
        info "📝 Generating Go types from api/openapi.yml..."
        go tool oapi-codegen -config ./oapi_codegen.yml ./api/openapi.yml \
            || die "oapi-codegen failed"
        ok "Generated pkg/openapi/v1/openapi.gen.go"
        ;;
    *)
        die "Usage: generate.sh [openapi]"
        ;;
esac
