#!/usr/bin/env bash
#
# build-oniro-haps.sh — build the Oniro distribution HAP set from pinned source.
#
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# The Oniro-customized HAPs (the Oniro app store, the FlorisBoard IME, a
# rotation-fixed build of the platform camera, the settings data provider
# with Oniro defaults, a build of the platform Settings with the Oniro logo on
# its About card, and a build of SceneBoard with Oniro fixes) are NOT committed
# as binaries. This script CLONES each app from its pinned remote git
# repo (git+branch+sha in oniro-haps.json) into out/oniro-haps/src/<app> (cached,
# reused at the pinned sha) and builds it, so the release is reproducible from
# upstream. The committed oniro-haps.json IS the Bucket-4a provenance (source-repo
# / source-sha / build-cmd / license); this script additionally writes
# haps/SHA256SUMS (gitignored) for local verification.
#
# Two-step flow, and BOTH steps are opt-in (oniro_install_custom_haps is false
# by default — see oniro_haps.gni). It is all-or-nothing: the arg takes the
# whole descriptor or none of it, and there is no per-app gn arg to pair with:
#   1. bash vendor/oniro/oniro-haps/build-oniro-haps.sh
#   2. ./build.sh --product-name hybris_generic --ccache \
#          --gn-args "oniro_install_custom_haps=true"        (copies the HAPs)
# With the arg off, group("oniro_custom_haps") generates no targets and haps/ is
# never read, so running step 1 alone changes nothing about the image. With the
# arg on, step 1 is mandatory: the binaries are not committed, so ninja fails on
# the missing prebuilt_etc `source`. The product component pulls the group in via
# vendor/oniro/hybris_generic/bundle.json.
#
# Most of these apps only add bundles, leaving applications/standard/hap a
# pristine mirror. The camera, settings data, Settings and SceneBoard are the
# exception: they replace the stock haps at the same install paths, so the same
# gn arg drops the stock targets over there.
# See README.md.
#
# Signing is deterministic and host-independent: the driver nulls each app's
# embedded signingConfig (whose encrypted passwords are tied to per-machine DevEco
# material and fail off-host), builds the UNSIGNED hap, then signs with the public
# OpenHarmony test keys (developtools/hapsigner, password 123456) at the app's apl.
# Apps marked "self_signed": true skip all of that and keep their own signingConfig
# (the camera commits working signing material, and its certificate has to stay
# byte-identical to the stock hap's or bms drops its privileges at first boot).
# Apps with a "profile" are signed with the public test key under that committed
# provision profile instead of a template-generated one (settings data: its
# profile carries ACLs and the app_signature the template cannot reproduce).
# An app may also give a "cert" (tree-relative PEM chain for the same public
# test key) to sign with instead of hapsigner's own certificate (Settings: the
# stock hap's chain, so the rebuild carries the same chain and profile).
# An app may need newer command-line tools than the default ones ("cmdtools": the
# major version) and an SDK with its own API declarations added ("sdk_patch": a
# script in its source that patches the SDK dir given as argument). The script
# runs on a private copy under out/oniro-haps/sdk, never on the shared SDK.
# Needs network (git clone + ohpm install on a fresh clone).

set -euo pipefail

# --- locations ---------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"            # vendor/oniro/oniro-haps -> tree root
DESC="${SCRIPT_DIR}/oniro-haps.json"
OUT_DIR="${SCRIPT_DIR}/haps"
SHASUMS="${OUT_DIR}/SHA256SUMS"
SRC_CACHE="${ROOT}/out/oniro-haps/src"   # cloned sources (gitignored out/)
SDK_CACHE="${ROOT}/out/oniro-haps/sdk"   # per-app patched SDK copies ("sdk_patch")

# --- defaults / flags --------------------------------------------------------
SDK="${OHOS_SDK_HOME:-$HOME/setup-ohos-sdk/linux}"
ONLY_APPS=()
SKIP_APPS=()
FORCE_DEPS=0
SKIP_DEPS=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

  --app NAME      Build only this app (repeatable). Default: all in oniro-haps.json
  --skip NAME     Skip this app (repeatable), e.g. --skip florisboard
  --force-deps    Always run 'ohpm install' even if oh_modules/ exists
  --skip-deps     Never run 'ohpm install' (only for a warm cached clone)
  --sdk PATH      OpenHarmony SDK base dir (default: \$OHOS_SDK_HOME or
                  \$HOME/setup-ohos-sdk/linux)
  -h, --help      This help

Apps with "cmdtools": "N" use the command-line tools in \$OHOS_CMDTOOLS_N
(default: \$HOME/command-line-tools-N).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --app)         ONLY_APPS+=("$2"); shift 2 ;;
    --skip)        SKIP_APPS+=("$2"); shift 2 ;;
    --force-deps)  FORCE_DEPS=1; shift ;;
    --skip-deps)   SKIP_DEPS=1; shift ;;
    --sdk)         SDK="$2"; shift 2 ;;
    -h|--help)     usage; exit 0 ;;
    *) echo "unknown arg: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# --- helpers -----------------------------------------------------------------
c_red=$'\033[31m'; c_grn=$'\033[32m'; c_yel=$'\033[33m'; c_rst=$'\033[0m'
log()  { echo "${c_grn}[oniro-haps]${c_rst} $*"; }
warn() { echo "${c_yel}[oniro-haps] WARN:${c_rst} $*" >&2; }
die()  { echo "${c_red}[oniro-haps] ERROR:${c_rst} $*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "missing required tool: $1"; }
need jq; need git; need rsync; need hvigorw; need node; need sha256sum; need java

HVIGORW="$(command -v hvigorw)"          # global wrapper; ignore broken project ./hvigorw
NODE_DIR="$(dirname "$(dirname "$(command -v node)")")"
[ -d "$SDK" ] || die "OpenHarmony SDK not found at: $SDK (set --sdk or \$OHOS_SDK_HOME)"

SIGN_DIST="${ROOT}/developtools/hapsigner/dist"
[ -f "${SIGN_DIST}/hap-sign-tool.jar" ] || die "hapsigner not found: ${SIGN_DIST}/hap-sign-tool.jar"
BUILD_CMD="$(jq -r '.build_cmd' "$DESC")"

want_app() {
  local name="$1" a
  if [ "${#ONLY_APPS[@]}" -gt 0 ]; then
    for a in "${ONLY_APPS[@]}"; do [ "$a" = "$name" ] && return 0; done
    return 1
  fi
  for a in "${SKIP_APPS[@]+"${SKIP_APPS[@]}"}"; do [ "$a" = "$name" ] && return 1; done
  return 0
}

# Clone (or reuse) the pinned source for app $idx -> sets SRCDIR.
#
# An app with "path" instead of git/branch/sha lives in this tree (pinned by
# the vendor repo's own commit). It is copied into the same cache first, so
# hvigor's build/, oh_modules and local.properties never land in the tree.
prepare_clone() {  # idx
  local idx="$1" name git_url branch sha dir path
  name="$(jq -r ".apps[$idx].name" "$DESC")"
  path="$(jq -r ".apps[$idx].path // empty" "$DESC")"
  if [ -n "$path" ]; then
    dir="${SRC_CACHE}/${name}"
    [ -d "${ROOT}/${path}" ] || die "$name: in-tree source missing: ${path}"
    mkdir -p "$dir"
    rsync -a --delete --exclude /build --exclude /entry/build --exclude /.hvigor \
      --exclude /oh_modules --exclude /local.properties "${ROOT}/${path}/" "$dir/" \
      || die "$name: copying ${path} failed"
    log "copy in-tree $name from ${path}"
    SRCDIR="$dir"
    return 0
  fi
  git_url="$(jq -r ".apps[$idx].git" "$DESC")"
  branch="$(jq -r ".apps[$idx].branch // \"\"" "$DESC")"
  sha="$(jq -r ".apps[$idx].sha // \"\"" "$DESC")"
  dir="${SRC_CACHE}/${name}"

  if [ -d "$dir/.git" ] && [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" = "$sha" ]; then
    log "reuse clone $name @ ${sha:0:12}"
  else
    rm -rf "$dir"; mkdir -p "$SRC_CACHE"
    log "clone $git_url (${branch:-default}) ..."
    if [ -n "$branch" ]; then
      git clone --branch "$branch" "$git_url" "$dir" >/dev/null 2>&1 \
        || die "$name: git clone failed: $git_url (branch $branch)"
    else
      git clone "$git_url" "$dir" >/dev/null 2>&1 || die "$name: git clone failed: $git_url"
    fi
    if [ -n "$sha" ]; then
      git -C "$dir" checkout --quiet --detach "$sha" 2>/dev/null \
        || die "$name: pinned sha ${sha:0:12} not found on $git_url (is branch '$branch' pushed?)"
    fi
  fi
  SRCDIR="$dir"
}

# Find the command-line tools with major version $1 -> sets APP_TOOLS (their bin dir).
find_cmdtools() {  # major
  local var="OHOS_CMDTOOLS_$1" home
  home="${!var:-$HOME/command-line-tools-$1}"
  [ -x "$home/bin/hvigorw" ] \
    || die "command-line tools $1 not found at: $home (set \$$var)"
  APP_TOOLS="$home/bin"
}

# Copy the API level $2 of the SDK and let the app's own script patch the copy
# -> sets APP_SDK. The copy is reused until the app's pinned sha changes.
prepare_patched_sdk() {  # name  level  script
  local name="$1" level="$2" script="${SRCDIR}/$3" src dir stamp
  [ -f "$script" ] || die "$name: SDK patch script missing: $script"
  src="$(readlink -f "$SDK/$level")"
  [ -d "$src/ets" ] || die "$name: SDK level $level not found in $SDK"
  dir="${SDK_CACHE}/${name}"
  stamp="$src $(git -C "$SRCDIR" rev-parse HEAD)"
  if [ "$(cat "$dir/.stamp" 2>/dev/null)" != "$stamp" ]; then
    log "patch a copy of the SDK $level for $name ..."
    rm -rf "$dir"; mkdir -p "$dir"
    cp -a --reflink=auto "$src" "$dir/$level"
    # The script logs a failed copy and still exits 0, so look for one in its output.
    node "$script" "$dir/$level" > "$dir/patch.log" 2>&1 || die "$name: $script failed"
    ! grep -E "(copyFile|removeFile|replaceFile) fail|update SDK interface error" "$dir/patch.log" >&2 \
      || die "$name: $script reported errors"
    echo "$stamp" > "$dir/.stamp"
  fi
  APP_SDK="$dir"
}

# Build a hvigor app UNSIGNED. The repos' encrypted-password signingConfigs are
# tied to per-machine DevEco material and fail off-host, so we null the product
# signingConfig (hvigor then skips SignHap and emits -unsigned.hap for every
# module) and sign deterministically afterwards.
#
# An app with "self_signed": true opts out: its committed signing material works
# off-host, and its exact certificate/profile has to survive (see the camera's
# _note in oniro-haps.json). There we leave build-profile.json5 alone and take
# hvigor's -signed.hap as-is.
build_hvigor_app() {  # src_abs  self_signed  build_cmd  [sdk]  [tools_bin]
  local src="$1" self_signed="$2" cmd="$3" sdk="${4:-$SDK}" tools="${5:-}" hvigorw="$HVIGORW"
  [ -z "$tools" ] || hvigorw="$tools/hvigorw"
  local bp="${src}/build-profile.json5" bak rc=0
  bak="$(mktemp)"; cp "$bp" "$bak"
  if [ "$self_signed" != "true" ]; then
    sed -i -E 's/("signingConfig"[[:space:]]*:[[:space:]]*)"[^"]*"/\1""/g' "$bp"
  fi
  if ! ( cd "$src"
         if [ -n "$tools" ]; then export PATH="$tools:$PATH"; fi
         if [ "$sdk" != "$SDK" ]; then export OHOS_BASE_SDK_HOME="$sdk"; fi
         printf 'sdk.dir=%s\nnodejs.dir=%s\n' "$sdk" "$NODE_DIR" > local.properties
         if [ "$SKIP_DEPS" -eq 0 ] && { [ "$FORCE_DEPS" -eq 1 ] || [ ! -d "$src/oh_modules" ]; }; then
           log "ohpm install in $(basename "$src") ..."
           ohpm install --all >/dev/null 2>&1 || ohpm install >/dev/null 2>&1 \
             || warn "ohpm install reported errors (continuing if oh_modules present)"
         fi
         if [ "$self_signed" = "true" ]; then
           log "hvigor assembleHap (app's own signingConfig) in $(basename "$src") ..."
         else
           log "hvigor assembleHap (unsigned) in $(basename "$src") ..."
         fi
         # shellcheck disable=SC2086
         "$hvigorw" $cmd >/dev/null ); then
    rc=1
  fi
  cp "$bak" "$bp"; rm -f "$bak"
  [ "$rc" -eq 0 ] || die "$(basename "$src") hvigor build failed (see output above)"
}

# Sign an unsigned HAP with the public OpenHarmony test keys at the given apl.
#
# With a `profile` (an app's committed, already-signed provision profile) the
# profile is used as-is instead of one generated from the template: its ACLs,
# distribution type and privilege capabilities survive, and so does the
# fingerprint bms checks against install_list_capability.json's app_signature.
#
# With a `cert` (a PEM chain for the same public test key) the signature carries
# that chain instead of hapsigner's own OpenHarmonyApplication.pem; a rebuilt
# platform app uses it to keep the stock leaf.
#
# `privileges` (comma-separated) go into the generated profile's
# app-privilege-capabilities, e.g. AllowAppUsePrivilegeExtension for an app
# that declares a service extension (bms refuses it otherwise with 9568344
# "not allow use privilege extension").
sign_hap() {  # unsigned_hap  out_hap  bundle  apl  [profile]  [cert]  [privileges]
  local unsigned="$1" out="$2" bundle="$3" apl="$4" profile="${5:-}" cert="${6:-}" privileges="${7:-}" w rc=0
  w="$(mktemp -d)"
  cp "${SIGN_DIST}/hap-sign-tool.jar" "${SIGN_DIST}/OpenHarmony.p12" \
     "${SIGN_DIST}/OpenHarmonyApplication.pem" "${SIGN_DIST}/OpenHarmonyProfileRelease.pem" \
     "${SIGN_DIST}/UnsgnedReleasedProfileTemplate.json" "$w/"
  if [ -n "$profile" ]; then
    cp "$profile" "$w/profile.p7b"
  fi
  if [ -n "$cert" ]; then
    cp "$cert" "$w/OpenHarmonyApplication.pem"
  fi
  sed -e "s/com.OpenHarmony.app.test/${bundle}/g" -e "s/\"normal\"/\"${apl}\"/g" \
      "$w/UnsgnedReleasedProfileTemplate.json" > "$w/profile.json"
  # A system app (system_basic/system_core apl) must carry app-feature
  # "hos_system_app" in its provision profile. Without it the app is not flagged
  # isSystemApp even when preinstalled, and its system-API calls (e.g. the app
  # store's bundle install) are rejected with "non-system app calling system
  # api". The template ships "hos_normal_app"; promote it for system apls.
  case "$apl" in
    system_basic|system_core)
      sed -i 's/"hos_normal_app"/"hos_system_app"/' "$w/profile.json" ;;
  esac
  if [ -n "$privileges" ]; then
    jq --arg p "$privileges" '."app-privilege-capabilities" = ($p | split(","))' \
      "$w/profile.json" > "$w/profile.json.new" && mv "$w/profile.json.new" "$w/profile.json"
  fi
  ( cd "$w"
    [ -n "$profile" ] || java -jar hap-sign-tool.jar sign-profile \
      -keyAlias "openharmony application profile release" -signAlg SHA256withECDSA \
      -mode localSign -profileCertFile OpenHarmonyProfileRelease.pem -inFile profile.json \
      -keystoreFile OpenHarmony.p12 -outFile profile.p7b -keyPwd 123456 -keystorePwd 123456 >/dev/null
    java -jar hap-sign-tool.jar sign-app \
      -keyAlias "openharmony application release" -signAlg SHA256withECDSA \
      -mode localSign -appCertFile OpenHarmonyApplication.pem -profileFile profile.p7b \
      -inFile "$unsigned" -keystoreFile OpenHarmony.p12 -outFile "$out" \
      -keyPwd 123456 -keystorePwd 123456 >/dev/null ) || rc=1
  rm -rf "$w"
  [ "$rc" -eq 0 ] && [ -s "$out" ] || die "signing failed for $(basename "$out")"
}

OK_COUNT=0
: > "$SHASUMS.new"

process_app() {
  local idx="$1" name apl self_signed cmd profile cert privileges cmdtools sdk_patch
  name="$(jq -r ".apps[$idx].name" "$DESC")"
  want_app "$name" || { log "skip $name"; return 0; }
  apl="$(jq -r ".apps[$idx].apl // \"normal\"" "$DESC")"
  profile="$(jq -r ".apps[$idx].profile // empty" "$DESC")"
  cert="$(jq -r ".apps[$idx].cert // empty" "$DESC")"
  privileges="$(jq -r ".apps[$idx].privileges // [] | join(\",\")" "$DESC")"
  self_signed="$(jq -r ".apps[$idx].self_signed // false" "$DESC")"
  cmd="$(jq -r ".apps[$idx].build_cmd // empty" "$DESC")"
  [ -n "$cmd" ] || cmd="$BUILD_CMD"
  cmdtools="$(jq -r ".apps[$idx].cmdtools // empty" "$DESC")"
  sdk_patch="$(jq -r ".apps[$idx].sdk_patch.script // empty" "$DESC")"
  APP_TOOLS="" APP_SDK="$SDK"
  [ -z "$cmdtools" ] || find_cmdtools "$cmdtools"

  prepare_clone "$idx"
  if [ -n "$(jq -r ".apps[$idx].path // empty" "$DESC")" ]; then
    log "=== $name (in-tree $(jq -r ".apps[$idx].path" "$DESC")) ==="
  else
    log "=== $name ($(jq -r ".apps[$idx].git" "$DESC") @ $(git -C "$SRCDIR" rev-parse --short HEAD)) ==="
  fi
  if [ -n "$sdk_patch" ]; then
    prepare_patched_sdk "$name" "$(jq -r ".apps[$idx].sdk_patch.level" "$DESC")" "$sdk_patch"
  fi
  build_hvigor_app "$SRCDIR" "$self_signed" "$cmd" "$APP_SDK" "$APP_TOOLS"
  if [ -n "$profile" ]; then
    profile="${SRCDIR}/${profile}"
    [ -f "$profile" ] || die "$name: provision profile missing: $profile"
  fi
  if [ -n "$cert" ]; then
    cert="${ROOT}/${cert}"
    [ -f "$cert" ] || die "$name: certificate missing: $cert"
  fi

  local nmod m; nmod="$(jq -r ".apps[$idx].modules | length" "$DESC")"
  for (( m=0; m<nmod; m++ )); do
    local srcPath output dest install_dir unsigned_name unsigned bundle signed
    srcPath="$(jq -r ".apps[$idx].modules[$m].srcPath" "$DESC")"
    output="$(jq -r ".apps[$idx].modules[$m].output" "$DESC")"
    dest="$(jq -r ".apps[$idx].modules[$m].dest" "$DESC")"
    install_dir="$(jq -r ".apps[$idx].modules[$m].install_dir" "$DESC")"
    if [ "$self_signed" = "true" ]; then
      signed="${SRCDIR}/${srcPath}/build/default/outputs/default/${output}"
      [ -f "$signed" ] || die "$name: expected build output missing: $signed"
      cp -f "$signed" "${OUT_DIR}/${dest}"
      log "  + ${dest}  <- ${output} (kept the app's own signature)"
    else
      unsigned_name="${output/-signed.hap/-unsigned.hap}"
      unsigned="${SRCDIR}/${srcPath}/build/default/outputs/default/${unsigned_name}"
      [ -f "$unsigned" ] || die "$name: expected build output missing: $unsigned"
      bundle="${install_dir##*/}"
      sign_hap "$unsigned" "${OUT_DIR}/${dest}" "$bundle" "$apl" "$profile" "$cert" "$privileges"
      if [ -n "$profile" ]; then
        log "  + ${dest}  <- ${unsigned_name} (signed with ${profile#"$SRCDIR"/})"
      else
        log "  + ${dest}  <- ${unsigned_name} (signed apl=${apl})"
      fi
    fi
    ( cd "$OUT_DIR" && sha256sum "$dest" >> "$SHASUMS.new" )
    OK_COUNT=$((OK_COUNT+1))
  done
}

# --- main --------------------------------------------------------------------
[ -f "$DESC" ] || die "descriptor not found: $DESC"
mkdir -p "$OUT_DIR"

NAPPS="$(jq -r '.apps | length' "$DESC")"
for (( i=0; i<NAPPS; i++ )); do process_app "$i"; done

[ "$OK_COUNT" -gt 0 ] || die "no HAPs were produced"
mv -f "$SHASUMS.new" "$SHASUMS"

log "Done: ${OK_COUNT} HAP(s) in ${OUT_DIR#$ROOT/}"
log "Provenance: vendor/oniro/oniro-haps/oniro-haps.json   Checksums: ${SHASUMS#$ROOT/}"
