#!/usr/bin/env bash
# _scripts/provision.sh — fetching vendor-distributed bytes
# Sourced, never executed. Callers source common.sh first.

PROVISION_CURL_ARGS=(
    --proto '=https' --tlsv1.2 --fail --silent --show-error --location
    --retry 3 --connect-timeout 10
)

fetch() {
    if [[ -n "${2:-}" ]]; then
        curl "${PROVISION_CURL_ARGS[@]}" --max-time 300 --output "$2" "$1"
    else
        curl "${PROVISION_CURL_ARGS[@]}" --max-time 300 "$1"
    fi
}
