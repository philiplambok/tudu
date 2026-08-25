#!/usr/bin/env bash
# Run the Go tests on the host.
#
# No Docker and no database: the suite is pure unit tests today. When
# testcontainers arrive (see the action items in README.md) this is where the
# daemon check belongs — a run that silently skips the container-backed
# packages would report a pass while proving materially less.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

# Default to the whole tree, but pass through anything the caller gives us so
# `mise run test ./internal/task -run TestName -v` works the way dx/test did.
if [ "$#" -eq 0 ]; then
    set -- ./...
fi

info "🧪 go test $*"
go test "$@"
