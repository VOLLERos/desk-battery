#!/bin/bash
# Shared build and helper signing configuration for 电池管家 (desk-battery).
# Precedence: environment variables > config.local.sh > open-source defaults.

_db_has_prefix=${APP_ID_PREFIX+1}; _db_val_prefix=${APP_ID_PREFIX-}
_db_has_bundle=${APP_BUNDLE_ID+1}; _db_val_bundle=${APP_BUNDLE_ID-}
_db_has_helper=${HELPER_LABEL+1}; _db_val_helper=${HELPER_LABEL-}
_db_has_probe=${PROBE_IDENTIFIER+1}; _db_val_probe=${PROBE_IDENTIFIER-}
_db_has_sign=${SIGN_ID+1}; _db_val_sign=${SIGN_ID-}
_db_has_team=${DEVELOPMENT_TEAM+1}; _db_val_team=${DEVELOPMENT_TEAM-}
_db_has_sha1=${SIGN_CERT_SHA1+1}; _db_val_sha1=${SIGN_CERT_SHA1-}

_db_cfg_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$_db_cfg_dir/config.local.sh" ]]; then
    # shellcheck disable=SC1091
    source "$_db_cfg_dir/config.local.sh"
fi

if [[ -n "$_db_has_prefix" ]]; then APP_ID_PREFIX="$_db_val_prefix"; fi
APP_ID_PREFIX="${APP_ID_PREFIX:-app.deskbattery}"

if [[ -n "$_db_has_bundle" ]]; then APP_BUNDLE_ID="$_db_val_bundle"; fi
APP_BUNDLE_ID="${APP_BUNDLE_ID:-${APP_ID_PREFIX}.batterymonitor}"

if [[ -n "$_db_has_helper" ]]; then HELPER_LABEL="$_db_val_helper"; fi
HELPER_LABEL="${HELPER_LABEL:-${APP_ID_PREFIX}.battery-control}"

if [[ -n "$_db_has_probe" ]]; then PROBE_IDENTIFIER="$_db_val_probe"; fi
PROBE_IDENTIFIER="${PROBE_IDENTIFIER:-${HELPER_LABEL}.probe}"

if [[ -n "$_db_has_sign" ]]; then SIGN_ID="$_db_val_sign"; fi
SIGN_ID="${SIGN_ID:--}"

if [[ -n "$_db_has_team" ]]; then DEVELOPMENT_TEAM="$_db_val_team"; fi
DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"

if [[ -n "$_db_has_sha1" ]]; then
    SIGN_CERT_SHA1="$_db_val_sha1"
elif [[ -z "${SIGN_CERT_SHA1:-}" && "$SIGN_ID" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    SIGN_CERT_SHA1="$(printf '%s' "$SIGN_ID" | tr '[:upper:]' '[:lower:]')"
else
    SIGN_CERT_SHA1="${SIGN_CERT_SHA1:-}"
fi

unset _db_has_prefix _db_val_prefix _db_has_bundle _db_val_bundle \
      _db_has_helper _db_val_helper _db_has_probe _db_val_probe \
      _db_has_sign _db_val_sign _db_has_team _db_val_team \
      _db_has_sha1 _db_val_sha1 _db_cfg_dir
