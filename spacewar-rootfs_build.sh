#!/bin/bash
set -euo pipefail

# ==============================================================================
# Nothing Phone (1) (spacewar) - Debian Forky Single-Boot (userdata) Builder
# Reference boot image & hardware integration: /home/fauzan/apps/arch-nothing-spacewar
# Desktop Environment: VibeOS (https://github.com/pulpoff/vibeos)
# Android Runtime: Droidloom aarch64 + LiteGapps (Android 17 / API 37)
# ==============================================================================

REPO_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
DISTRO_SUITE="${DISTRO_SUITE:-forky}"
DEBIAN_MIRROR="${DEBIAN_MIRROR:-http://deb.debian.org/debian/}"
VIBEOS_VERSION="${VIBEOS_VERSION:-0.1.9}"
VIBEOS_MOBILE_SHELL_DEB="${VIBEOS_MOBILE_SHELL_DEB:-}"
FILESYSTEM_UUID="${FILESYSTEM_UUID:-ee8d3593-59b1-480e-a3b6-4fefb17ee7d8}"
HOSTNAME="${HOSTNAME:-spacewar}"
USERNAME="${USERNAME:-user}"
USERPASS="${USERPASS:-147258}"
ROOTPASS="${ROOTPASS:-1234}"
ENABLE_DROIDLOOM="${ENABLE_DROIDLOOM:-true}"
ENABLE_GAPPS="${ENABLE_GAPPS:-true}"
SPLIT_ROOTFS="${SPLIT_ROOTFS:-false}"
SPLIT_SIZE="${SPLIT_SIZE:-1900M}"
LITEGAPPS_URL="${LITEGAPPS_URL:-https://sourceforge.net/projects/litegapps/files/litegapps/arm64/37/lite/2026-10-12/LiteGapps-arm64-17.0-20261012-official.zip/download}"
WORK_DIR="${WORK_DIR:-$REPO_DIR/.work}"
OUTPUT_DIR="${OUTPUT_DIR:-$REPO_DIR/out}"

fail() {
    printf '❌ [spacewar-rootfs] Error: %s\n' "$*" >&2
    exit 1
}

if [[ "$(id -u)" -ne 0 ]]; then
    fail "Please run this script as root (sudo bash $0)"
fi

for tool in debootstrap curl gpg gpgv sha256sum mkfs.ext4 e2fsck blkid bsdtar zstd xz python3; do
    command -v "$tool" >/dev/null 2>&1 || fail "Missing required host tool: $tool"
done

mkdir -p "$WORK_DIR/cache" "$OUTPUT_DIR"
ROOTFS="$WORK_DIR/rootfs"

cleanup_mounts() {
    if [[ -d "$ROOTFS" ]]; then
        for mp in "$ROOTFS/dev/pts" "$ROOTFS/dev" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run"; do
            if mountpoint -q "$mp" 2>/dev/null; then
                umount -lf "$mp" 2>/dev/null || true
            fi
        done
    fi
}
trap cleanup_mounts EXIT

cleanup_mounts
rm -rf "$ROOTFS"
mkdir -p "$ROOTFS"

echo "======================================================================"
echo "🚀 Building Debian ${DISTRO_SUITE} (arm64) Single-Boot (userdata)"
echo "   UUID       : ${FILESYSTEM_UUID}"
echo "   DE         : VibeOS ${VIBEOS_VERSION}"
echo "   Droidloom  : ${ENABLE_DROIDLOOM} (GApps: ${ENABLE_GAPPS})"
echo "   Output Dir : ${OUTPUT_DIR}"
echo "======================================================================"

# ==============================================================================
# 1. Bootstrap Debian Forky (arm64)
# ==============================================================================
HOST_ARCH="$(uname -m)"
if [[ "$HOST_ARCH" == "aarch64" ]]; then
    debootstrap --arch=arm64 --components=main,contrib,non-free,non-free-firmware \
        "$DISTRO_SUITE" "$ROOTFS" "$DEBIAN_MIRROR"
else
    [[ -x /usr/bin/qemu-aarch64-static ]] || fail "Cross-building on $HOST_ARCH requires qemu-user-static (/usr/bin/qemu-aarch64-static)"
    debootstrap --arch=arm64 --foreign --components=main,contrib,non-free,non-free-firmware \
        "$DISTRO_SUITE" "$ROOTFS" "$DEBIAN_MIRROR"
    install -Dm755 /usr/bin/qemu-aarch64-static "$ROOTFS/usr/bin/qemu-aarch64-static"
    chroot "$ROOTFS" /debootstrap/debootstrap --second-stage
fi

mount --bind /dev "$ROOTFS/dev"
mount --bind /dev/pts "$ROOTFS/dev/pts"
mount -t proc proc "$ROOTFS/proc"
mount -t sysfs sys "$ROOTFS/sys"
cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"

cat > "$ROOTFS/etc/apt/sources.list" <<EOF
deb ${DEBIAN_MIRROR} ${DISTRO_SUITE} main contrib non-free non-free-firmware
deb ${DEBIAN_MIRROR} ${DISTRO_SUITE}-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security ${DISTRO_SUITE}-security main contrib non-free non-free-firmware
EOF

# Prevent service autostart inside chroot
cat > "$ROOTFS/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
chmod +x "$ROOTFS/usr/sbin/policy-rc.d"

# ==============================================================================
# 2. Setup Mobian Repository & Install Mobian Base + Hardware Dependencies
#    (Without Mobian DE — VibeOS is installed in its own section)
# ==============================================================================
echo "📦 Setting up Mobian (${DISTRO_SUITE}) repository and installing mobian-base..."
chroot "$ROOTFS" apt-get update
DEBIAN_FRONTEND=noninteractive chroot "$ROOTFS" apt-get install -y \
    systemd systemd-sysv systemd-resolved udev dbus \
    sudo vim wget curl ca-certificates gnupg locales \
    initramfs-tools mobian-archive-keyring

if [[ -f "$ROOTFS/etc/apt/sources.list.d/mobian.sources" ]]; then
    sed -i "s/^Suites:.*/Suites: ${DISTRO_SUITE}/" "$ROOTFS/etc/apt/sources.list.d/mobian.sources"
fi
install -d -m 0755 "$ROOTFS/etc/apt/preferences.d"
cat > "$ROOTFS/etc/apt/preferences.d/00-mobian-priority" <<'EOF'
Package: *
Pin: release o=Mobian
Pin-Priority: 700
EOF

chroot "$ROOTFS" apt-get update
DEBIAN_FRONTEND=noninteractive chroot "$ROOTFS" apt-get install -y \
    mobian-base qcom-support-common \
    plymouth-theme-mobian systemd-repart gstreamer1.0-plugins-base-apps \
    device-tree-compiler u-boot-tools \
    network-manager openssh-server wpasupplicant \
    kmod util-linux e2fsprogs parted \
    iproute2 nftables iptables \
    pipewire pipewire-alsa pipewire-pulse pipewire-jack wireplumber libspa-0.2-bluetooth \
    libpipewire-0.3-0t64 libwayland-server0 libgbm1 libxkbcommon0 libdrm2 \
    libgl1-mesa-dri libegl-mesa0 libvulkan1 mesa-vulkan-drivers mesa-utils-bin \
    libcamera-ipa libspa-0.2-libcamera gstreamer1.0-libcamera libcamera-tools \
    firmware-qcom-soc firmware-atheros \
    polkitd pkexec \
    adb android-sdk-libsparse-utils mkbootimg \
    tar zstd xz-utils libarchive-tools erofs-utils attr fakeroot \
    alsa-ucm-conf bluez blueman power-profiles-daemon avahi-daemon \
    modemmanager libqmi-utils libmbim-utils qrtr-tools rmtfs tqftpserv \
    gdm3 gnome-session gnome-shell foot firefox-esr git

# Compatibility symlink for Droidloom's /usr/bin/runuser calls on Debian
chroot "$ROOTFS" bash -c '
if [ ! -e /usr/bin/runuser ] && [ -x /usr/sbin/runuser ]; then
    ln -sf /usr/sbin/runuser /usr/bin/runuser
fi
'

# ==============================================================================
# 3. Install Nothing Phone (1) Custom .deb Packages & Overlay
# ==============================================================================
echo "📦 Installing Nothing Phone (1) device-specific .deb packages..."
mkdir -p "$ROOTFS/tmp/debs"
shopt -s nullglob
debs=("$REPO_DIR"/*.deb)
if (( ${#debs[@]} == 0 )); then
    fail "No device .deb packages found in $REPO_DIR (build or download kernel/device .deb packages first)"
fi
cp -v "${debs[@]}" "$ROOTFS/tmp/debs/"

DEBIAN_FRONTEND=noninteractive chroot "$ROOTFS" bash -c '
apt-get update
apt-get install -y /tmp/debs/*.deb || apt-get -f install -y
dpkg-divert --package soc-qcom --divert /etc/UPower/UPower.conf.distrib --no-rename --add /etc/UPower/UPower.conf
rm -rf /tmp/debs
'

echo "🔧 Applying Spacewar hardware overlay and boot tools (from arch-nothing-spacewar)..."
cp -a "$REPO_DIR/overlay/." "$ROOTFS/"
if [[ -f "$REPO_DIR/mkbootimg" ]]; then
    install -Dm755 "$REPO_DIR/mkbootimg" "$ROOTFS/usr/local/bin/mkbootimg"
fi
chmod 755 \
    "$ROOTFS/usr/bin/spacewar-mkbootimg" \
    "$ROOTFS/usr/bin/spacewar-usb-reprobe" \
    "$ROOTFS/usr/bin/spacewar-audio-reprobe" \
    "$ROOTFS/usr/bin/spacewar-s2idle-setup" \
    "$ROOTFS/usr/local/libexec/spacewar-usb-gadget" \
    "$ROOTFS/etc/kernel/postinst.d/zz-spacewar-boot"

# Ensure pmOS firmware path is mapped to kernel's updates/ path
for fw_root in "$ROOTFS/lib/firmware" "$ROOTFS/usr/lib/firmware"; do
    if [[ -d "$fw_root/postmarketos" ]]; then
        mkdir -p "$fw_root/updates"
        cp -a "$fw_root/postmarketos/." "$fw_root/updates/"
        rm -rf "$fw_root/postmarketos"
    fi
done

# Ensure rmtfs runs in read-only mode (-r) to protect modem EFS partitions
if [[ -f "$ROOTFS/usr/lib/systemd/system/rmtfs.service" ]]; then
    sed -i -E 's|^ExecStart=(.*/rmtfs)([[:space:]]+-P)?([[:space:]]+-s)?$|ExecStart=\1 -r -P -s|' \
        "$ROOTFS/usr/lib/systemd/system/rmtfs.service"
fi

# ==============================================================================
# 4. Install VibeOS Desktop Environment
# ==============================================================================
echo "🖥️ Downloading VibeOS ${VIBEOS_VERSION} release packages..."
VIBEOS_CACHE="$WORK_DIR/cache/vibeos"
VIBEOS_RELEASE_DIR="$VIBEOS_CACHE/release-v${VIBEOS_VERSION}"
VIBEOS_SOURCE_DIR="$VIBEOS_CACHE/source-v${VIBEOS_VERSION}"
VIBEOS_BUILD_OUT="$VIBEOS_CACHE/build-v${VIBEOS_VERSION}"
VIBEOS_DEB_DIR="$VIBEOS_CACHE/debs-v${VIBEOS_VERSION}"
VIBEOS_TAG="v${VIBEOS_VERSION}"
VIBEOS_SIGNING_KEY="0802501073FAFEACCFF5B808FF24188181F782CB"
VIBEOS_MOBILE_SHELL_VERSION="51.1.mobile.22-1+vibeos1"

install -d -m 0755 "$VIBEOS_RELEASE_DIR" "$VIBEOS_DEB_DIR"
release_json=$(curl --proto '=https' --tlsv1.2 -fsSL \
    "https://api.github.com/repos/pulpoff/vibeos/releases/tags/${VIBEOS_TAG}") \
    || fail "Could not fetch VibeOS GitHub release ${VIBEOS_TAG}"

while IFS=$'\t' read -r asset_name asset_url; do
    [[ -n "$asset_name" ]] || continue
    curl --proto '=https' --tlsv1.2 -fsSL "$asset_url" -o "$VIBEOS_RELEASE_DIR/$asset_name" \
        || fail "Could not download VibeOS release asset: $asset_name"
done < <(python3 -c '
import json, sys

excluded = {
    "vibeos-devd", "vibeos-sdk", "vibeos-sdk-templates", "vibeos-navi",
    "vibeos-dictate", "vibeos-dictate-de", "vibeos-dictate-en",
    "vibeos-dictate-es", "vibeos-dictate-fr", "vibeos-dictate-it",
    "vibeos-dictate-ru", "vibeos-dictate-moonshine", "vibeos-dictate-vosk",
    "vibeos-dictate-voice-en",
}
prefixes = ("vibeos", "fonts-vibeos", "libvibeos", "libspongy", "libtonal")
extra = {"gnome-shell-extension-vibeos", "gir1.2-mutter-51", "gir1.2-spongy-1",
         "libmutter-51-0", "mutter-common", "mutter-common-bin", "sim-apn"}
for asset in json.load(sys.stdin)["assets"]:
    name = asset["name"]
    if not name.endswith(".deb"):
        continue
    package = name.split("_", 1)[0]
    if package in excluded or package.endswith("-dev"):
        continue
    if package in extra or package.startswith(prefixes):
        print(name + "\t" + asset["browser_download_url"])
' <<<"$release_json")

for required_asset in SHA256SUMS SHA256SUMS.asc vibeos-archive-keyring_"${VIBEOS_VERSION}"_all.deb; do
    [[ -s "$VIBEOS_RELEASE_DIR/$required_asset" ]] || \
        curl --proto '=https' --tlsv1.2 -fsSL \
            "https://github.com/pulpoff/vibeos/releases/download/${VIBEOS_TAG}/${required_asset}" \
            -o "$VIBEOS_RELEASE_DIR/$required_asset" \
            || fail "Could not download VibeOS release verification asset: $required_asset"
done

keyring_root="$VIBEOS_CACHE/keyring-v${VIBEOS_VERSION}"
rm -rf "$keyring_root"
mkdir -p "$keyring_root"
dpkg-deb -x "$VIBEOS_RELEASE_DIR/vibeos-archive-keyring_${VIBEOS_VERSION}_all.deb" "$keyring_root"
VIBEOS_KEYRING=$(find "$keyring_root/usr/share/keyrings" -type f -name '*.gpg' -print -quit)
[[ -n "$VIBEOS_KEYRING" ]] || fail "VibeOS archive keyring was not found in its keyring package"
actual_fpr=$(gpg --batch --show-keys --with-colons --fingerprint "$VIBEOS_KEYRING" \
    | awk -F: '$1 == "fpr" { print toupper($10); exit }')
[[ "$actual_fpr" == "$VIBEOS_SIGNING_KEY" ]] || fail "VibeOS signing key fingerprint mismatch: got $actual_fpr"
gpgv --keyring "$VIBEOS_KEYRING" "$VIBEOS_RELEASE_DIR/SHA256SUMS.asc" "$VIBEOS_RELEASE_DIR/SHA256SUMS" \
    || fail "VibeOS release checksum signature is invalid"

shopt -s nullglob
vibeos_debs=("$VIBEOS_RELEASE_DIR"/*.deb)
(( ${#vibeos_debs[@]} > 1 )) || fail "No VibeOS runtime .deb packages found in release ${VIBEOS_TAG}"
for package_file in "${vibeos_debs[@]}"; do
    package_name=${package_file##*/}
    grep -Fq "  $package_name" "$VIBEOS_RELEASE_DIR/SHA256SUMS" \
        || fail "VibeOS release checksum is missing for $package_name"
done
(cd "$VIBEOS_RELEASE_DIR" && sha256sum --ignore-missing -c SHA256SUMS) \
    || fail "VibeOS release package checksum verification failed"
rm -f "$VIBEOS_DEB_DIR"/*.deb
cp -f "${vibeos_debs[@]}" "$VIBEOS_DEB_DIR/"

if [[ -n "$VIBEOS_MOBILE_SHELL_DEB" ]]; then
    [[ -f "$VIBEOS_MOBILE_SHELL_DEB" ]] || fail "VIBEOS_MOBILE_SHELL_DEB not found: $VIBEOS_MOBILE_SHELL_DEB"
    mobile_package="$VIBEOS_DEB_DIR/${VIBEOS_MOBILE_SHELL_DEB##*/}"
    cp -f "$VIBEOS_MOBILE_SHELL_DEB" "$mobile_package"
else
    mobile_package="$VIBEOS_DEB_DIR/vibeos-mobile-shell_${VIBEOS_MOBILE_SHELL_VERSION}_arm64.deb"
    if [[ ! -s "$mobile_package" ]]; then
        for tool in git mmdebstrap bwrap unshare; do
            command -v "$tool" >/dev/null 2>&1 || fail "Building VibeOS mobile shell needs host tool '$tool' (install mmdebstrap, qemu-user-static, and bubblewrap)"
        done
        if [[ "$HOST_ARCH" != "aarch64" ]]; then
            [[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]] || \
                fail "Cross-building VibeOS mobile shell needs qemu-aarch64 binfmt (install and enable qemu-user-static)"
        fi
        if [[ ! -d "$VIBEOS_SOURCE_DIR/.git" ]]; then
            git clone --depth 1 --branch "$VIBEOS_TAG" https://github.com/pulpoff/vibeos.git "$VIBEOS_SOURCE_DIR"
        fi
        [[ "$(git -C "$VIBEOS_SOURCE_DIR" describe --tags --exact-match 2>/dev/null || true)" == "$VIBEOS_TAG" ]] \
            || fail "Cached VibeOS source is not the expected tag $VIBEOS_TAG: $VIBEOS_SOURCE_DIR"
        if [[ "$HOST_ARCH" == "aarch64" ]]; then
            python3 - "$VIBEOS_SOURCE_DIR/image/build-chroot.sh" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text()
guard = '[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] ||'
native_guard = '[ "$(uname -m)" = aarch64 ] || ' + guard
if source.count(native_guard) == 1:
    pass
elif source.count(guard) == 1:
    path.write_text(source.replace(guard, native_guard, 1))
else:
    raise SystemExit(f"Unexpected qemu binfmt guard in {path}; refusing an unreviewed source edit")
PY
        fi

        echo "🔨 Building GNOME Shell mobile from VibeOS ${VIBEOS_TAG} source (this may take hours)..."
        mkdir -p "$VIBEOS_BUILD_OUT/work" "$VIBEOS_BUILD_OUT/debs"
        VIBEOS_OUT="$VIBEOS_BUILD_OUT" "$VIBEOS_SOURCE_DIR/image/build-chroot.sh" \
            "$VIBEOS_BUILD_OUT/work/build-chroot"
        VIBEOS_OUT="$VIBEOS_BUILD_OUT" "$VIBEOS_SOURCE_DIR/image/build-mobile.sh" \
            "$VIBEOS_BUILD_OUT/gnome-mobile.tar"
        VIBEOS_OUT="$VIBEOS_BUILD_OUT" "$VIBEOS_SOURCE_DIR/image/build-mobile-deb.sh" \
            "$VIBEOS_BUILD_OUT/gnome-mobile.tar" "$VIBEOS_MOBILE_SHELL_VERSION" "$VIBEOS_BUILD_OUT/debs"
        mobile_packages=("$VIBEOS_BUILD_OUT/debs"/vibeos-mobile-shell_*_arm64.deb)
        (( ${#mobile_packages[@]} == 1 )) || fail "VibeOS mobile shell source build did not produce exactly one arm64 .deb"
        cp -f "${mobile_packages[0]}" "$mobile_package"
    fi
fi

[[ "$(dpkg-deb -f "$mobile_package" Package)" == "vibeos-mobile-shell" ]] \
    || fail "Mobile shell package has the wrong package name: $mobile_package"
[[ "$(dpkg-deb -f "$mobile_package" Architecture)" == "arm64" ]] \
    || fail "VibeOS mobile shell package must target arm64: $mobile_package"
[[ "$(dpkg-deb -f "$mobile_package" Version)" == "$VIBEOS_MOBILE_SHELL_VERSION" ]] \
    || fail "VibeOS mobile shell version mismatch: expected $VIBEOS_MOBILE_SHELL_VERSION"
if [[ "$(dirname -- "$mobile_package")" != "$VIBEOS_DEB_DIR" ]]; then
    cp -f "$mobile_package" "$VIBEOS_DEB_DIR/"
fi

install -d -m 0755 "$ROOTFS/tmp/vibeos-debs"
cp -v "$VIBEOS_DEB_DIR"/*.deb "$ROOTFS/tmp/vibeos-debs/"
DEBIAN_FRONTEND=noninteractive chroot "$ROOTFS" bash -c '
apt-get install -y --no-install-recommends /tmp/vibeos-debs/*.deb
apt-mark hold libmutter-51-0 gir1.2-mutter-51 mutter-common mutter-common-bin
apt-get purge -y sddm
rm -rf /tmp/vibeos-debs
'

# ==============================================================================
# 4.5 Create Desktop User ("user", non-root) Before Droidloom Installation
# ==============================================================================
echo "👤 Creating non-root desktop user '${USERNAME}'..."
chroot "$ROOTFS" /bin/bash -euxc "
echo 'root:${ROOTPASS}' | chpasswd
if ! getent passwd '${USERNAME}' >/dev/null; then
    useradd -m -s /bin/bash '${USERNAME}'
fi
echo '${USERNAME}:${USERPASS}' | chpasswd
for grp in sudo video render audio plugdev bluetooth netdev input; do
    if getent group \"\$grp\" >/dev/null; then
        usermod -aG \"\$grp\" '${USERNAME}'
    fi
done
"

# ==============================================================================
# 5. Install Droidloom (.deb packages) & Inject LiteGapps (.deb)
# ==============================================================================
if [[ "$ENABLE_DROIDLOOM" == "true" ]]; then
    echo "🤖 Installing Droidloom Debian packages (droidloom-debian)..."
    DEB_DIR="${DROIDLOOM_DEB_DIR:-$REPO_DIR/debs}"
    chmod +x "$REPO_DIR/droidloom-build_debs.sh"

    run_as_builder() {
        if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
            sudo -u "$SUDO_USER" env \
                "PATH=/home/${SUDO_USER}/.cargo/bin:$PATH" \
                "DROIDLOOM_CACHE_DIR=$WORK_DIR/cache/droidloom" \
                "DROIDLOOM_DEB_DIR=$DEB_DIR" \
                "LITEGAPPS_URL=$LITEGAPPS_URL" \
                "$@"
        else
            env \
                "DROIDLOOM_CACHE_DIR=$WORK_DIR/cache/droidloom" \
                "DROIDLOOM_DEB_DIR=$DEB_DIR" \
                "LITEGAPPS_URL=$LITEGAPPS_URL" \
                "$@"
        fi
    }

    shopt -s nullglob
    dl_base_debs=("$DEB_DIR"/droidloom-base_*.deb)
    dl_image_debs=("$DEB_DIR"/droidloom-image_*.deb)
    dl_runtime_debs=("$DEB_DIR"/droidloom-runtime_*.deb)
    if (( ${#dl_base_debs[@]} == 0 || ${#dl_image_debs[@]} == 0 || ${#dl_runtime_debs[@]} == 0 )); then
        mkdir -p "$WORK_DIR/cache/droidloom" "$DEB_DIR"
        [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]] && chown -R "$SUDO_USER:$SUDO_USER" "$WORK_DIR/cache/droidloom" "$DEB_DIR"
        run_as_builder "$REPO_DIR/droidloom-build_debs.sh" --no-gapps
    fi

    mkdir -p "$ROOTFS/tmp/droidloom-debs"
    cp -v "$DEB_DIR"/droidloom-base_*.deb "$DEB_DIR"/droidloom-image_*.deb "$DEB_DIR"/droidloom-runtime_*.deb "$ROOTFS/tmp/droidloom-debs/"
    DEBIAN_FRONTEND=noninteractive chroot "$ROOTFS" bash -c '
    apt-get update
    apt-get install -y /tmp/droidloom-debs/*.deb || apt-get -f install -y
    rm -rf /tmp/droidloom-debs
    '

    if [[ "$ENABLE_GAPPS" == "true" ]]; then
        echo "🧩 Building and installing droidloom-gapps .deb..."
        dl_gapps_debs=("$DEB_DIR"/droidloom-gapps_*.deb)
        if (( ${#dl_gapps_debs[@]} == 0 )); then
            if command -v aapt2 >/dev/null 2>&1 && command -v apksigner >/dev/null 2>&1 \
                && command -v mkfs.erofs >/dev/null 2>&1 && mkfs.erofs --help 2>&1 | grep -q -- '--mkfs-time'; then
                run_as_builder "$REPO_DIR/droidloom-build_debs.sh" --gapps-only
            elif [[ "$HOST_ARCH" == "aarch64" ]]; then
                DROIDLOOM_CACHE_DIR="$WORK_DIR/cache/droidloom" DROIDLOOM_DEB_DIR="$DEB_DIR" \
                    LITEGAPPS_URL="$LITEGAPPS_URL" \
                    "$REPO_DIR/droidloom-build_debs.sh" --gapps-only --chroot "$ROOTFS"
            else
                fail "Host is missing aapt2, apksigner, or erofs-utils >= 1.8 (--mkfs-time)"
            fi
        fi

        mkdir -p "$ROOTFS/tmp/droidloom-gapps"
        cp -v "$DEB_DIR"/droidloom-gapps_*.deb "$ROOTFS/tmp/droidloom-gapps/"
        DEBIAN_FRONTEND=noninteractive chroot "$ROOTFS" bash -c '
        apt-get install -y /tmp/droidloom-gapps/*.deb || apt-get -f install -y
        rm -rf /tmp/droidloom-gapps
        '
        echo "✅ droidloom-gapps .deb installed into /usr/lib/droidloom/addons/gapps"
    fi

    # Ensure root ownership (0:0) and non-writable group/other permissions (0755 / go-w)
    # on system ancestor directories and Droidloom paths (required by droidloom-supervisor).
    chown 0:0 "$ROOTFS" "$ROOTFS/etc" "$ROOTFS/usr" "$ROOTFS/usr/bin" "$ROOTFS/usr/lib" "$ROOTFS/usr/local" "$ROOTFS/usr/share"
    chmod 0755 "$ROOTFS" "$ROOTFS/etc" "$ROOTFS/usr" "$ROOTFS/usr/bin" "$ROOTFS/usr/lib" "$ROOTFS/usr/local" "$ROOTFS/usr/share"
    for dl_dir in \
        "$ROOTFS/usr/lib/droidloom" \
        "$ROOTFS/usr/share/droidloom" \
        "$ROOTFS/usr/share/licenses/droidloom-runtime" \
        "$ROOTFS/usr/share/licenses/droidloom-image" \
        "$ROOTFS/usr/share/licenses/droidloom-base" \
        "$ROOTFS/usr/share/licenses/droidloom-gapps" \
        "$ROOTFS/usr/share/doc/droidloom" \
        "$ROOTFS/etc/droidloom"; do
        if [[ -e "$dl_dir" ]]; then
            chown -R 0:0 "$dl_dir"
            chmod -R go-w "$dl_dir"
        fi
    done
    chown 0:0 "$ROOTFS"/usr/bin/droidloom* 2>/dev/null || true
    chmod 0755 "$ROOTFS"/usr/bin/droidloom* 2>/dev/null || true
fi

# ==============================================================================
# 6. Users, Locale, SDDM Autologin, Fstab (userdata single-boot), and Services
# ==============================================================================
echo "⚙️ Configuring system users, SDDM autologin, services, and single-boot fstab..."
printf '%s\n' "$HOSTNAME" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<EOF
127.0.0.1   localhost
127.0.1.1   ${HOSTNAME}
::1         localhost ip6-localhost ip6-loopback
EOF

# Single-boot userdata fstab & kernel cmdline (referencing arch-nothing-spacewar)
install -d -m 0755 "$ROOTFS/etc/kernel"
printf 'console=ttyMSM0,115200 earlycon loglevel=7 root=UUID=%s rw rootwait\n' "$FILESYSTEM_UUID" > "$ROOTFS/etc/kernel/cmdline"
printf 'UUID=%s / ext4 defaults,x-systemd.growfs 0 1\n' "$FILESYSTEM_UUID" > "$ROOTFS/etc/fstab"
chmod 0644 "$ROOTFS/etc/kernel/cmdline" "$ROOTFS/etc/fstab"

# GDM automatic login into the VibeOS session (no physical keyboard on phone boot)
cat > "$ROOTFS/etc/gdm3/daemon.conf" <<EOF
[daemon]
AutomaticLoginEnable=True
AutomaticLogin=${USERNAME}
EOF
chmod 0644 "$ROOTFS/etc/gdm3/daemon.conf"
install -d -m 0755 "$ROOTFS/var/lib/AccountsService/users"
cat > "$ROOTFS/var/lib/AccountsService/users/${USERNAME}" <<'EOF'
[User]
SystemAccount=false
XSession=vibeos
EOF
chmod 0600 "$ROOTFS/var/lib/AccountsService/users/${USERNAME}"

chroot "$ROOTFS" /bin/bash -euxc "
echo 'en_US.UTF-8 UTF-8' > /etc/locale.gen
locale-gen
echo 'LANG=en_US.UTF-8' > /etc/locale.conf

systemctl enable ssh NetworkManager systemd-networkd systemd-resolved gdm3
systemctl enable bluetooth power-profiles-daemon avahi-daemon
systemctl enable spacewar-usb-reprobe.service spacewar-usb-gadget.service spacewar-audio-reprobe.service spacewar-s2idle.service
systemctl enable rmtfs tqftpserv ModemManager pd-mapper || true
if systemctl list-unit-files | grep -q '^msm-modem-uim-selection'; then
    systemctl enable msm-modem-uim-selection.service
fi
systemctl disable q6voiced.service 2>/dev/null || true
systemctl disable mobile-usb-networking.service 2>/dev/null || true
if command -v plymouth-set-default-theme >/dev/null 2>&1; then
    plymouth-set-default-theme mobian || true
fi
systemctl mask systemd-firstboot.service
systemctl set-default graphical.target

# Remove slow wpa_supplicant template units
rm -f /lib/systemd/system/wpa_supplicant@.service \
      /lib/systemd/system/wpa_supplicant-wired@.service \
      /lib/systemd/system/wpa_supplicant-nl80211@.service
"

# ==============================================================================
# 7. Build Initramfs and Boot Image (spacewar-mkbootimg)
# ==============================================================================
echo "🛠️ Generating initramfs and building boot.img (arch-nothing-spacewar method)..."
install -d -m 0755 "$ROOTFS/etc/initramfs-tools"
cat >> "$ROOTFS/etc/initramfs-tools/modules" <<'EOF'
fsa4480
msm
panel-visionox-rm692e5
spi-geni-qcom
fts_tp
ufs_qcom
ufshcd_core
ufshcd_pltfrm
phy_qcom_qmp_ufs
ext4
EOF

chroot "$ROOTFS" /usr/bin/spacewar-mkbootimg --rebuild-initramfs
[[ -s "$ROOTFS/boot/boot.img" ]] || fail "spacewar-mkbootimg did not produce /boot/boot.img"
cp -f "$ROOTFS/boot/boot.img" "$OUTPUT_DIR/boot.img"

# Save package manifest
chroot "$ROOTFS" dpkg-query -W -f='${Package} ${Version}\n' > "$OUTPUT_DIR/packages.txt"
printf '%s\n' "$FILESYSTEM_UUID" > "$OUTPUT_DIR/root.uuid"

# Clean up chroot temporary files
rm -f "$ROOTFS/usr/sbin/policy-rc.d"
chroot "$ROOTFS" apt-get clean
rm -rf "$ROOTFS/var/lib/apt/lists/"* "$ROOTFS/tmp/"* "$ROOTFS/var/tmp/"*
rm -f "$ROOTFS/etc/ssh/ssh_host_"* "$ROOTFS/var/lib/systemd/random-seed" "$ROOTFS/var/lib/dbus/machine-id"
: > "$ROOTFS/etc/machine-id"

cleanup_mounts
if [[ "$HOST_ARCH" != "aarch64" ]]; then
    rm -f "$ROOTFS/usr/bin/qemu-aarch64-static"
fi
ln -sfn ../run/systemd/resolve/stub-resolv.conf "$ROOTFS/etc/resolv.conf"

# ==============================================================================
# 8. Assemble RootFS ext4 & Android Sparse Image for userdata
# ==============================================================================
used_mib=$(du --apparent-size -sm "$ROOTFS" | cut -f1)
size_mib=$((used_mib + used_mib / 4 + 2048))
(( size_mib >= 10240 )) || size_mib=10240
echo "💽 Rootfs apparent size: ${used_mib} MiB -> Creating ext4 image: ${size_mib} MiB..."

RAW_IMG="$OUTPUT_DIR/spacewar-rootfs.img"
SPARSE_IMG="$OUTPUT_DIR/spacewar-rootfs.sparse.img"
rm -f "$RAW_IMG" "$SPARSE_IMG"

truncate -s "${size_mib}M" "$RAW_IMG"
mkfs.ext4 -F -U "$FILESYSTEM_UUID" -L spacewar-root -m 0 -d "$ROOTFS" "$RAW_IMG"
e2fsck -fn "$RAW_IMG"
[[ "$(blkid -p -s UUID -o value "$RAW_IMG")" == "$FILESYSTEM_UUID" ]] || fail "Rootfs image UUID mismatch"

if command -v img2simg >/dev/null 2>&1; then
    echo "🗜️ Converting raw ext4 image to Android sparse image for fastboot flash userdata..."
    img2simg "$RAW_IMG" "$SPARSE_IMG"
fi

(
    cd "$OUTPUT_DIR"
    artifacts=(boot.img spacewar-rootfs.img packages.txt root.uuid)
    [[ ! -f spacewar-rootfs.sparse.img ]] || artifacts+=(spacewar-rootfs.sparse.img)
    sha256sum "${artifacts[@]}" > SHA256SUMS
    cat SHA256SUMS

    if [[ "$SPLIT_ROOTFS" == "true" ]]; then
        target_img="spacewar-rootfs.sparse.img"
        [[ -f "$target_img" ]] || target_img="spacewar-rootfs.img"
        echo "🗜️ Compressing and splitting ${target_img} (part size: ${SPLIT_SIZE})..."
        rm -f "${target_img}.zst" "${target_img}.zst.part"*
        zstd -T0 -19 --rm "$target_img" -o "${target_img}.zst"
        rm -f spacewar-rootfs.img
        split -b "$SPLIT_SIZE" -d -a 2 "${target_img}.zst" "${target_img}.zst.part"
        rm -f "${target_img}.zst"
        sha256sum boot.img "${target_img}.zst.part"* packages.txt root.uuid > SHA256SUMS.zst
        cat SHA256SUMS.zst
    fi
)

echo "======================================================================"
echo "✅ BUILD COMPLETE!"
echo "   Boot Image   : $OUTPUT_DIR/boot.img"
echo "   RootFS (raw) : $OUTPUT_DIR/spacewar-rootfs.img"
[[ -f "$SPARSE_IMG" ]] && echo "   RootFS (sparse): $SPARSE_IMG"
echo ""
echo "⚡ Fastboot single-boot flashing commands:"
echo "   fastboot flash boot_a $OUTPUT_DIR/boot.img"
echo "   fastboot flash boot_b $OUTPUT_DIR/boot.img"
echo "   fastboot flash userdata ${SPARSE_IMG:-$RAW_IMG}"
echo "   fastboot reboot"
echo "======================================================================"
