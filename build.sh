#!/bin/bash
# Usage: ./build.sh [prepare | deps | compile [time limit] | sign | free_disk]
# Without arguments, runs the full build.
source common.sh
export PATH="$SCRIPT_DIR/depot_tools:$PATH"

deps() {
    install_deps
    sudo dpkg --add-architecture i386; sudo apt-get update; sudo apt-get install -y libgcc-s1:i386
    if [ -d $SCRIPT_DIR/chromium/src ]; then $SCRIPT_DIR/chromium/src/build/install-build-deps.sh --no-prompt; fi
}

# Shadows sed for the patch scripts. A pattern that no longer matches is not an error for sed, so record every
# sed -i that fails or leaves a file unchanged. This needs a file because some calls run in subshells.
unapplied=$(mktemp)
trap 'rm -f "$unapplied"' EXIT
sed() {
    if [ "$1" != -i ]; then command sed "$@"; return; fi
    local where="${BASH_SOURCE[1]##*/}:${BASH_LINENO[0]}" script="${*:2}" arg i status files=() before=()
    for arg; do
        if [ -f "$arg" ]; then files+=("$arg"); before+=("$(cksum < "$arg")"); fi
    done
    command sed "$@"
    status=$?
    [ $status = 0 ] && [ ${#files[@]} -gt 0 ] || echo "$where: sed failed: ${script:0:200}" >> "$unapplied"
    for i in "${!files[@]}"; do
        [ "$(cksum < "${files[i]}")" != "${before[i]}" ] || echo "$where: ${files[i]} unchanged by: ${script:0:200}" >> "$unapplied"
    done
    return $status
}

check_patches() {
    [ -s "$unapplied" ] || return 0
    echo "These patches did not apply:" >&2
    cat "$unapplied" >&2
    exit 1
}

strip_gms() {
    export PATH="$PWD/third_party/jdk/current/bin:$PATH"
    source "$SCRIPT_DIR/foss/common.sh"
    local gms_patch
    gms_patch="$(sed -n '/^# gms$/,/^# /{/^# gms$/b;/^# /q;p}' "$SCRIPT_DIR/foss/patch.sh")"
    [ -n "$gms_patch" ] || { echo "Missing # gms section in foss/patch.sh" >&2; exit 1; }
    (set -e; eval "$gms_patch") || { check_patches; exit 1; }
    sed -i '/if (defined(invoker.testonly) \&\& invoker.testonly) {/,/forward_variables_from(invoker,/s/forward_variables_from(invoker,/if (!defined(invoker.remove_uncalled_jni) \&\& !defined(remove_uncalled_jni)) { remove_uncalled_jni = true } &/' third_party/jni_zero/jni_zero.gni || exit 1
    check_patches
    build_stubs
    build_microg
    [ -s foss/microg.jar ] && [ -s foss/sources.txt ] && [ -s foss/targets.txt ] || exit 1
    rm -rf ../microg third_party/android_deps/cipd/libs/com_google_{android_gms,android_play,android_datatransport,android_libraries,android_recaptcha,firebase,mlkit,ar}_* third_party/arcore-android-sdk-client/cipd
}

prepare() {
    deps
    fetch_chromium
    sync_chromium
    ./build/install-build-deps.sh --no-prompt

    source $SCRIPT_DIR/patch.sh
    check_patches
    strip_gms
    cd $SCRIPT_DIR
}

# Exits with 124 if the time limit is reached; running it again resumes the build.
compile() {
    cd $SCRIPT_DIR/chromium/src
    if [ ! -f out/Default/args.gn ]; then
        mkdir -p out/Default
        cp $SCRIPT_DIR/args.gn out/Default/args.gn
        gn gen out/Default # gn args out/Default; echo 'treat_warnings_as_errors = false' >> out/Default/args.gn
    fi
    ${1:+timeout -s INT -k 10m $1} nice -n 10 third_party/ninja/ninja -j "$(nproc)" -C out/Default chrome_public_apk
}

sign() {
    set_keys
    cd $SCRIPT_DIR/chromium/src
    mkdir -p out/release
    export PATH=$PWD/third_party/jdk/current/bin/:$PATH
    export ANDROID_HOME=$PWD/third_party/android_sdk/public
    sign_apk $(find out/Default/apks -name 'Chrome*.apk') out/release/$VERSION-arm64-v8a.apk
    rm -rf $SCRIPT_DIR/keys
}

# GitHub-hosted runners only
free_disk() {
    sudo rm -rf /usr/local/lib/android /usr/share/dotnet /opt/hostedtoolcache /usr/local/.ghcup /usr/share/swift /opt/microsoft /opt/google /opt/ghc
    sudo docker image prune -a -f
    sudo swapoff -a; sudo rm -f /swapfile
    sudo fallocate -l 16G /swapfile; sudo chmod 600 /swapfile; sudo mkswap /swapfile; sudo swapon /swapfile
    df -h /; free -g
}

if [ $# -gt 0 ]; then "$@"; exit; fi
prepare
compile || exit 1
sign
