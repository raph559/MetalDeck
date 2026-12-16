#!/bin/bash
# On an x86-64 runner: the packages, QEMU and ~/.cache/pinguin that tests/compatibility.py reads, from what the
# component jobs cached (guest root image, FEX, Steam Linux Runtime 4). Writes the test environment to $GITHUB_ENV.
# With "toolchain", only the cross toolchain and QEMU, for the translation index.
set -euo pipefail
mode=${1:-guests}
cache=$HOME/.cache/pinguin
engine=$PWD/external/pinguin

# The packages this runner image lacks. needrestart's service restarts and man-db's index cost minutes on some runs.
sudo rm -f /var/lib/man-db/auto-update
export NEEDRESTART_SUSPEND=1 DEBIAN_FRONTEND=noninteractive
ps -eo pid,etimes,args | grep -E '[a]pt|[d]pkg|[u]nattended' || true
log=$(mktemp)
for step in update install; do
    SECONDS=0
    if [ "$step" = update ]; then
        sudo -E apt-get update -o DPkg::Lock::Timeout=600 > "$log" 2>&1 || { cat "$log"; exit 1; }
    else
        sudo -E apt-get install -y --no-install-recommends -o Acquire::Retries=3 -o DPkg::Lock::Timeout=600 clang lld \
            make zstd binutils libx11-dev libc6-dev-i386 tigervnc-standalone-server libsdl2-dev libegl-dev libgles-dev \
            > "$log" 2>&1 || { cat "$log"; exit 1; }
    fi
    echo "apt-get $step: $SECONDS s"
    grep -E '^(Need to get|Fetched|[0-9]+ upgraded|Processing triggers|Waiting)' "$log" || true
done

# The reference QEMU, Debian's 1:10.0.13+ds-0+deb13u1 build: Ubuntu 24.04's 8.2.2 fails the 64-bit launch.
qemu_dir=$HOME/.cache/qemu-10.0.13
if [ ! -x "$qemu_dir/qemu-aarch64" ]; then
    deb=$(mktemp --suffix=.deb)
    curl --fail --location --retry 3 --silent --show-error --output "$deb" \
        "https://deb.debian.org/debian/pool/main/q/qemu/qemu-user_10.0.13%2Bds-0%2Bdeb13u1_amd64.deb" ||
        curl --fail --location --retry 3 --silent --show-error --output "$deb" \
            "https://snapshot.debian.org/file/dec1373851d29f91642c197f4a339d0d2ad25ed0"
    echo "ca6ede739327a20ae5a3498230c8a3a9a072c586e131bc6bcc1201eb1725e336  $deb" | sha256sum --check --status
    mkdir -p "$qemu_dir"
    dpkg-deb --fsys-tarfile "$deb" | tar -x -O ./usr/bin/qemu-aarch64 > "$qemu_dir/qemu-aarch64"
    chmod 755 "$qemu_dir/qemu-aarch64"
    rm -f "$deb"
fi
echo "73cc2584f119f9e74c85c0a8549dbb6fd104ae3897a06a7500797f9e5b4d0943  $qemu_dir/qemu-aarch64" | sha256sum --check
"$qemu_dir/qemu-aarch64" --version | head -n 1

(cd "$engine" && bash tools/host-toolchain.sh)
# EGL and GLES headers beside Vulkan's, as Pinguin's CI takes them.
cp -r /usr/include/EGL /usr/include/GLES2 /usr/include/GLES3 /usr/include/KHR "$cache/khr/usr/include/"

need=(sysroot/.complete)
[ "$mode" = toolchain ] || need+=(root/.complete root/opt/pinguin/.x11-complete root/opt/pinguin/Xtigervnc root/opt/pinguin/glxgears
      downloads/slr4/assembled/usr/lib/i386-linux-gnu/libc.so.6
      downloads/slr4/assembled/usr/lib/x86_64-linux-gnu/libc.so.6 fex-pinguin-192/FEX fex-pinguin-192/FEXServer)
missing=0
for path in "${need[@]}"; do
    [ -e "$cache/$path" ] || { echo "missing: ~/.cache/pinguin/$path" >&2; missing=1; }
done
[ "$missing" = 0 ]
[ "$mode" = toolchain ] || python3 "$engine/tools/fex/verify-build.py" "$cache/fex-pinguin-192"

. "$cache/env.sh"
{
    echo "PINGUIN_SYSROOT=$PINGUIN_SYSROOT"
    echo "PINGUIN_LD=$PINGUIN_LD"
    echo "PINGUIN_ROOT=$PINGUIN_ROOT"
    echo "PINGUIN_QEMU=$qemu_dir/qemu-aarch64"
    echo "PINGUIN_FEX=$cache/fex-pinguin-192"
} >> "${GITHUB_ENV:-/dev/null}"
echo "root $(du -sh "$cache/root" 2>/dev/null | cut -f1), $(nproc) CPUs, $(free -m | awk '/^Mem:/ {print $7}') MiB available"
lscpu | grep -E '^(Model name|Address sizes):' || true
echo "5-level paging: $(grep -qw la57 /proc/cpuinfo && echo yes || echo no), kernel $(uname -r)"
df -h "$HOME" /tmp | tail -n +2
