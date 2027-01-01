#!/bin/sh
# Shared resolver for the current service, custom installations and legacy names.
# Explicit override > EFESTOAI name > PICO name > container discovery.
# Never source .env: it can contain secrets and arbitrary shell syntax.
efestoai_resolve_container() {
    _ef_root=$1
    _ef_name=${2:-}
    for _ef_key in EFESTOAI_CONTAINER_NAME PICO_CONTAINER_NAME; do
        [ -z "$_ef_name" ] || break
        case "$_ef_key" in
            EFESTOAI_CONTAINER_NAME) _ef_name=${EFESTOAI_CONTAINER_NAME:-} ;;
            PICO_CONTAINER_NAME) _ef_name=${PICO_CONTAINER_NAME:-} ;;
        esac
        if [ -z "$_ef_name" ] && [ -f "$_ef_root/.env" ]; then
            _ef_name=$(sed -n "s/^$_ef_key=//p" "$_ef_root/.env" | head -n 1)
            case "$_ef_name" in
                \"*\") _ef_name=${_ef_name#\"}; _ef_name=${_ef_name%\"} ;;
                \'*\') _ef_name=${_ef_name#\'}; _ef_name=${_ef_name%\'} ;;
            esac
        fi
    done
    if [ -n "$_ef_name" ]; then
        case "$_ef_name" in
            [!a-zA-Z0-9]*|*[!a-zA-Z0-9_.-]*)
                printf '%s\n' 'Invalid configured container name.' >&2
                return 1 ;;
        esac
        printf '%s\n' "$_ef_name"
        return 0
    fi
    _ef_current=0
    _ef_legacy=0
    docker container inspect efestoai-qwen4 >/dev/null 2>&1 && _ef_current=1
    docker container inspect efestoai-thor-qwen4 >/dev/null 2>&1 && _ef_legacy=1
    if [ "$_ef_current" = 1 ] && [ "$_ef_legacy" = 1 ]; then
        printf '%s\n' 'Both current and legacy containers exist. Set EFESTOAI_CONTAINER_NAME explicitly.' >&2
        return 1
    fi
    if [ "$_ef_legacy" = 1 ]; then
        printf '%s\n' efestoai-thor-qwen4
    else
        printf '%s\n' efestoai-qwen4
    fi
}
