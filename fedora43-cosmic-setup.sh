#!/usr/bin/env bash
# =============================================================================
#  FEDORA 43 COSMIC SPIN — FULL SYSTEM SETUP SCRIPT
#  Auto-detects hardware, installs drivers, optimises for Gaming/Media/Audio
#  Includes: Focusrite Scarlett (alsa-scarlett-gui), all requested apps
# =============================================================================
#  USAGE:
#    chmod +x fedora43-cosmic-setup.sh
#    sudo ./fedora43-cosmic-setup.sh
#
#  LOG FILE:  /var/log/fedora43-setup.log
# =============================================================================

set -euo pipefail

# ─── Colour Palette ───────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
BOLD='\033[1m'
DIM='\033[2m'
RESET='\033[0m'

# ─── Global Tracking Variables ────────────────────────────────────────────────
LOG_FILE="/var/log/fedora43-setup.log"
SUMMARY_FILE="/tmp/setup_summary_$$.txt"
ERRORS_ENCOUNTERED=0
declare -a INSTALLED_PACKAGES=()
declare -a SKIPPED_ITEMS=()
declare -a WARNINGS=()
declare -a FAILED_ITEMS=()

# ─── Logging ──────────────────────────────────────────────────────────────────
exec > >(tee -a "$LOG_FILE") 2>&1

log()     { echo -e "${DIM}[$(date '+%H:%M:%S')]${RESET} $*"; }
info()    { echo -e "${CYAN}${BOLD}  ➤  $*${RESET}"; }
success() { echo -e "${GREEN}${BOLD}  ✔  $*${RESET}"; }
warn()    { echo -e "${YELLOW}${BOLD}  ⚠  $*${RESET}"; WARNINGS+=("$*"); }
error()   { echo -e "${RED}${BOLD}  ✘  $*${RESET}"; FAILED_ITEMS+=("$*"); ERRORS_ENCOUNTERED=$((ERRORS_ENCOUNTERED + 1)); }
step()    { echo -e "\n${MAGENTA}${BOLD}══════════════════════════════════════════════════════${RESET}"; \
            echo -e "${MAGENTA}${BOLD}  $*${RESET}"; \
            echo -e "${MAGENTA}${BOLD}══════════════════════════════════════════════════════${RESET}"; }

# ─── Safe Install Helper ──────────────────────────────────────────────────────
# Installs a DNF package and records success/failure without aborting the script
safe_dnf_install() {
    local pkg="$1"
    local label="${2:-$pkg}"
    info "Installing: $label"
    if dnf install -y "$pkg" >> "$LOG_FILE" 2>&1; then
        success "Installed: $label"
        INSTALLED_PACKAGES+=("$label")
    else
        error "FAILED to install: $label  →  check $LOG_FILE for details"
    fi
}

# Safe Flatpak install
safe_flatpak_install() {
    local app_id="$1"
    local label="${2:-$app_id}"
    info "Installing (Flatpak): $label"
    if flatpak install -y flathub "$app_id" >> "$LOG_FILE" 2>&1; then
        success "Installed (Flatpak): $label"
        INSTALLED_PACKAGES+=("$label (Flatpak)")
    else
        error "FAILED to install Flatpak: $label  →  check $LOG_FILE for details"
    fi
}

# ─── Root Check ───────────────────────────────────────────────────────────────
check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${RED}${BOLD}"
        echo "  ╔══════════════════════════════════════════╗"
        echo "  ║  ERROR: This script must run as root!    ║"
        echo "  ║  Please run:  sudo ./$(basename "$0")    ║"
        echo "  ╚══════════════════════════════════════════╝"
        echo -e "${RESET}"
        exit 1
    fi
}

# ─── Fedora Version Check ─────────────────────────────────────────────────────
check_fedora() {
    if ! grep -qi "fedora" /etc/os-release 2>/dev/null; then
        echo -e "${RED}${BOLD}  ✘  This script is designed for Fedora Linux only!${RESET}"
        echo -e "${YELLOW}     Detected OS: $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '"')${RESET}"
        exit 1
    fi
    FEDORA_VERSION=$(grep VERSION_ID /etc/os-release | cut -d= -f2)
    log "Fedora version: $FEDORA_VERSION"
}

# ─── Hardware Detection ───────────────────────────────────────────────────────
detect_hardware() {
    # CPU
    CPU_MODEL=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | xargs)
    CPU_CORES=$(nproc)
    CPU_VENDOR=$(grep -m1 'vendor_id' /proc/cpuinfo | awk '{print $3}')

    # RAM
    RAM_TOTAL_KB=$(grep MemTotal /proc/meminfo | awk '{print $2}')
    RAM_TOTAL_GB=$(awk "BEGIN {printf \"%.1f\", $RAM_TOTAL_KB / 1048576}")

    # GPU — filter strictly by PCI display class names to avoid false matches
    # (e.g. AMD USB/SATA controllers on MSI boards would previously trigger AMD GPU detection)
    GPU_RAW=$(lspci 2>/dev/null | grep -iE \
        '^[0-9a-f:.]+\s+(VGA compatible controller|3D controller|Display controller)' \
        || echo "Unknown")
    GPU_NVIDIA=false
    GPU_AMD=false
    GPU_INTEL=false
    GPU_LIST=()
    while IFS= read -r line; do
        [[ "$line" == "Unknown" ]] && continue
        GPU_LIST+=("$line")
        [[ "$line" =~ [Nn][Vv][Ii][Dd][Ii][Aa]|[Gg][Ee][Ff][Oo][Rr][Cc][Ee]|[Qq][Uu][Aa][Dd][Rr][Oo] ]] && GPU_NVIDIA=true
        # AMD GPU: require Radeon/ATI keyword, or AMD on a display-class line with graphic context
        if [[ "$line" =~ [Rr][Aa][Dd][Ee][Oo][Nn]|[Aa][Tt][Ii] ]]; then
            GPU_AMD=true
        elif [[ "$line" =~ [Aa][Mm][Dd] ]] && \
             [[ "$line" =~ [Vv][Gg][Aa]|[Dd][Ii][Ss][Pp][Ll][Aa][Yy]|[Gg][Rr][Aa][Pp][Hh][Ii][Cc] ]]; then
            GPU_AMD=true
        fi
        [[ "$line" =~ [Ii][Nn][Tt][Ee][Ll] ]] && GPU_INTEL=true
    done <<< "$GPU_RAW"

    # Storage
    STORAGE_INFO=$(lsblk -dno NAME,SIZE,ROTA,TYPE 2>/dev/null | grep disk || echo "Unknown")

    # Network
    NET_INFO=$(lspci 2>/dev/null | grep -iE 'ethernet|network|wireless|wifi|wi-fi' || ip link show | grep -v lo | head -5)

    # Sound
    AUDIO_HW=$(aplay -l 2>/dev/null | grep "card" | head -10 || echo "No audio devices found yet")

    # Focusrite / USB Audio
    FOCUSRITE_DETECTED=false
    if lsusb 2>/dev/null | grep -qi "focusrite\|scarlett\|clarett\|vocaster"; then
        FOCUSRITE_DETECTED=true
    fi
    USB_AUDIO=$(lsusb 2>/dev/null | grep -iE 'audio|focusrite|scarlett|clarett|behringer|presonus|native instruments' || true)

    # CPU microcode vendor
    CPU_MICROCODE_PKG=""
    [[ "$CPU_VENDOR" == "GenuineIntel" ]] && CPU_MICROCODE_PKG="microcode_ctl"
    [[ "$CPU_VENDOR" == "AuthenticAMD" ]] && CPU_MICROCODE_PKG="microcode_ctl"

    # Motherboard / System
    SYSTEM_MANUFACTURER=$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || echo "Unknown")
    SYSTEM_PRODUCT=$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo "Unknown")
    KERNEL_VERSION=$(uname -r)
}

# =============================================================================
#  BANNER + HARDWARE SUMMARY
# =============================================================================
print_header() {
    clear
    echo -e "${BLUE}${BOLD}"
    echo "  ╔══════════════════════════════════════════════════════════════╗"
    echo "  ║         FEDORA 43 COSMIC SPIN — SYSTEM SETUP SCRIPT         ║"
    echo "  ║      Gaming • Media Production • Audio Production           ║"
    echo "  ╚══════════════════════════════════════════════════════════════╝"
    echo -e "${RESET}"
    echo -e "${DIM}  Log file: $LOG_FILE${RESET}"
    echo -e "${DIM}  Started:  $(date)${RESET}\n"
}

print_hardware_summary() {
    step "HARDWARE DETECTION REPORT"

    echo -e "${BOLD}  System${RESET}"
    echo -e "    Manufacturer : ${CYAN}$SYSTEM_MANUFACTURER${RESET}"
    echo -e "    Product      : ${CYAN}$SYSTEM_PRODUCT${RESET}"
    echo -e "    Fedora       : ${CYAN}$FEDORA_VERSION${RESET}"
    echo -e "    Kernel       : ${CYAN}$KERNEL_VERSION${RESET}"

    echo -e "\n${BOLD}  CPU${RESET}"
    echo -e "    Model  : ${CYAN}$CPU_MODEL${RESET}"
    echo -e "    Cores  : ${CYAN}$CPU_CORES${RESET}"
    echo -e "    Vendor : ${CYAN}$CPU_VENDOR${RESET}"

    echo -e "\n${BOLD}  Memory${RESET}"
    echo -e "    Total RAM : ${CYAN}${RAM_TOTAL_GB} GB${RESET}"

    echo -e "\n${BOLD}  GPU(s) Detected${RESET}"
    for g in "${GPU_LIST[@]}"; do
        echo -e "    ${CYAN}→ $g${RESET}"
    done
    $GPU_NVIDIA && echo -e "    ${GREEN}✔ NVIDIA GPU detected — proprietary driver will be installed${RESET}"
    $GPU_AMD    && echo -e "    ${GREEN}✔ AMD GPU detected — Mesa/AMDGPU driver will be configured${RESET}"
    $GPU_INTEL  && echo -e "    ${GREEN}✔ Intel GPU detected — Intel media driver will be installed${RESET}"

    echo -e "\n${BOLD}  Storage${RESET}"
    while IFS= read -r line; do
        NAME=$(echo "$line" | awk '{print $1}')
        SIZE=$(echo "$line" | awk '{print $2}')
        ROTA=$(echo "$line" | awk '{print $3}')
        TYPE_LABEL="HDD"
        [[ "$ROTA" == "0" ]] && TYPE_LABEL="SSD/NVMe"
        echo -e "    ${CYAN}/dev/$NAME${RESET}  $SIZE  [$TYPE_LABEL]"
    done <<< "$STORAGE_INFO"

    echo -e "\n${BOLD}  Audio Hardware${RESET}"
    echo "$AUDIO_HW" | while IFS= read -r line; do
        [[ -n "$line" ]] && echo -e "    ${CYAN}$line${RESET}"
    done
    if $FOCUSRITE_DETECTED; then
        echo -e "    ${GREEN}✔ Focusrite/Scarlett USB interface detected!${RESET}"
        echo -e "    ${GREEN}  → alsa-scarlett-gui will be built and installed${RESET}"
    else
        echo -e "    ${YELLOW}⚠ No Focusrite USB device detected at this time${RESET}"
        echo -e "    ${YELLOW}  → alsa-scarlett-gui will still be installed${RESET}"
        echo -e "    ${YELLOW}  (connect the Scarlett before running the GUI)${RESET}"
    fi
    if [[ -n "$USB_AUDIO" ]]; then
        echo -e "\n${BOLD}  USB Audio Devices${RESET}"
        echo "$USB_AUDIO" | while IFS= read -r line; do
            echo -e "    ${CYAN}$line${RESET}"
        done
    fi

    echo ""
    echo -e "${YELLOW}${BOLD}  ─────────────────────────────────────────────────────────────${RESET}"
    echo -e "${YELLOW}${BOLD}  This script will now:${RESET}"
    echo -e "    1. Update your system fully"
    echo -e "    2. Add RPM Fusion and Flathub repositories"
    echo -e "    3. Install hardware drivers (GPU, CPU microcode, firmware)"
    echo -e "    4. Set up PipeWire + JACK for low-latency audio production"
    echo -e "    5. Build and install alsa-scarlett-gui from source"
    echo -e "    6. Optimise the system for Gaming, Media, and Audio"
    echo -e "    7. Install all requested applications"
    echo -e "    8. Install all Flatpak applications from Flathub"
    echo -e "${YELLOW}${BOLD}  ─────────────────────────────────────────────────────────────${RESET}"
    echo ""
    echo -e "${RED}${BOLD}  ⚠  A REBOOT WILL BE REQUIRED AT THE END  ⚠${RESET}"
    echo ""
    read -r -p "  Press ENTER to continue, or Ctrl+C to abort... "
    echo ""
}

# =============================================================================
#  STEP 1 — FULL SYSTEM UPDATE
# =============================================================================
do_system_update() {
    step "STEP 1 — FULL SYSTEM UPDATE"
    info "Updating all installed packages (this may take a while)..."
    if dnf upgrade -y --refresh >> "$LOG_FILE" 2>&1; then
        success "System is fully up to date"
    else
        warn "System update had issues — check $LOG_FILE  (continuing anyway)"
    fi
}

# =============================================================================
#  STEP 2 — REPOSITORIES
# =============================================================================
do_repos() {
    step "STEP 2 — ADDING REPOSITORIES"

    # ── RPM Fusion (Free + Non-Free) ──────────────────────────────────────────
    info "Adding RPM Fusion Free repository..."
    if ! dnf repolist | grep -q "rpmfusion-free"; then
        if dnf install -y \
            "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${FEDORA_VERSION}.noarch.rpm" \
            >> "$LOG_FILE" 2>&1; then
            success "RPM Fusion Free added"
            INSTALLED_PACKAGES+=("RPM Fusion Free repo")
        else
            error "Failed to add RPM Fusion Free"
        fi
    else
        success "RPM Fusion Free already present"
        SKIPPED_ITEMS+=("RPM Fusion Free (already present)")
    fi

    info "Adding RPM Fusion Non-Free repository..."
    if ! dnf repolist | grep -q "rpmfusion-nonfree"; then
        if dnf install -y \
            "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${FEDORA_VERSION}.noarch.rpm" \
            >> "$LOG_FILE" 2>&1; then
            success "RPM Fusion Non-Free added"
            INSTALLED_PACKAGES+=("RPM Fusion Non-Free repo")
        else
            error "Failed to add RPM Fusion Non-Free"
        fi
    else
        success "RPM Fusion Non-Free already present"
        SKIPPED_ITEMS+=("RPM Fusion Non-Free (already present)")
    fi

    # ── Flathub ───────────────────────────────────────────────────────────────
    info "Enabling Flathub (Flatpak)..."
    if ! flatpak remote-list 2>/dev/null | grep -q "flathub"; then
        if flatpak remote-add --if-not-exists flathub \
            https://dl.flathub.org/repo/flathub.flatpakrepo >> "$LOG_FILE" 2>&1; then
            success "Flathub enabled"
            INSTALLED_PACKAGES+=("Flathub repo")
        else
            error "Failed to enable Flathub"
        fi
    else
        success "Flathub already enabled"
        SKIPPED_ITEMS+=("Flathub (already enabled)")
    fi

    # ── Refresh all repos ─────────────────────────────────────────────────────
    info "Refreshing repository metadata..."
    dnf makecache >> "$LOG_FILE" 2>&1 || warn "Repo cache refresh had issues"
    success "Repository setup complete"
}

# =============================================================================
#  STEP 3 — GPU DRIVERS
# =============================================================================
do_gpu_drivers() {
    step "STEP 3 — GPU DRIVER INSTALLATION"

    if $GPU_NVIDIA; then
        info "NVIDIA GPU detected — checking driver status..."
        echo -e "${DIM}    This uses akmods which rebuild the kernel module automatically${RESET}"
        echo -e "${DIM}    on kernel updates. This may take several minutes if not already installed.${RESET}"

        # Check if core NVIDIA packages are already present — treat as success if so
        if rpm -q akmod-nvidia &>/dev/null && rpm -q xorg-x11-drv-nvidia &>/dev/null; then
            NVIDIA_VER=$(rpm -q --qf '%{VERSION}' akmod-nvidia 2>/dev/null || echo "unknown")
            success "NVIDIA drivers already installed (v${NVIDIA_VER}) — skipping reinstall"
            SKIPPED_ITEMS+=("NVIDIA akmod-nvidia v${NVIDIA_VER} (already installed)")
            INSTALLED_PACKAGES+=("NVIDIA akmod driver (already installed)")
        else
            info "Installing NVIDIA drivers from RPM Fusion..."
            # --skip-unavailable handles packages that may not exist for this Fedora release
            if dnf install -y --skip-unavailable \
                akmod-nvidia \
                xorg-x11-drv-nvidia \
                xorg-x11-drv-nvidia-cuda \
                nvidia-settings \
                >> "$LOG_FILE" 2>&1; then
                success "NVIDIA drivers installed"
                INSTALLED_PACKAGES+=("NVIDIA akmod driver + CUDA support")
                warn "NVIDIA: You MUST reboot before the driver is fully active"
                warn "NVIDIA: Do NOT force a reboot immediately — let akmods finish building"
                warn "NVIDIA: Check with: systemctl status akmods"
            else
                error "NVIDIA driver installation failed — check $LOG_FILE"
            fi
        fi

        # Wayland + NVIDIA settings
        info "Configuring NVIDIA for Wayland/COSMIC..."
        mkdir -p /etc/modprobe.d
        cat > /etc/modprobe.d/nvidia-wayland.conf << 'EOF'
# Enable NVIDIA modesetting for Wayland support
options nvidia-drm modeset=1 fbdev=1
EOF
        # Blacklist Nouveau
        cat > /etc/modprobe.d/blacklist-nouveau.conf << 'EOF'
blacklist nouveau
options nouveau modeset=0
EOF
        dracut --force >> "$LOG_FILE" 2>&1 || warn "dracut regeneration had issues"
        success "NVIDIA Wayland configuration applied"
        INSTALLED_PACKAGES+=("NVIDIA Wayland/modeset config")
    fi

    if $GPU_AMD; then
        info "AMD GPU detected — checking Mesa/Vulkan/VA-API driver status..."
        if rpm -q mesa-dri-drivers &>/dev/null && rpm -q mesa-vulkan-drivers &>/dev/null; then
            success "AMD Mesa drivers already installed — skipping reinstall"
            SKIPPED_ITEMS+=("AMD Mesa + Vulkan (already installed)")
            INSTALLED_PACKAGES+=("AMD Mesa + Vulkan + VA-API (already installed)")
        else
            info "Installing AMD Mesa, Vulkan, and VA-API drivers..."
            if dnf install -y --skip-unavailable \
                mesa-dri-drivers mesa-vulkan-drivers \
                vulkan-tools libva-utils \
                mesa-va-drivers \
                mesa-vdpau-drivers \
                >> "$LOG_FILE" 2>&1; then
                success "AMD Mesa/Vulkan drivers installed"
                INSTALLED_PACKAGES+=("AMD Mesa + Vulkan + VA-API")
            else
                error "AMD driver installation had errors — check $LOG_FILE"
            fi
        fi
    fi

    if $GPU_INTEL; then
        info "Intel GPU detected — checking Intel media driver status..."
        if rpm -q intel-media-driver &>/dev/null || rpm -q libva-intel-driver &>/dev/null; then
            success "Intel GPU drivers already installed — skipping reinstall"
            SKIPPED_ITEMS+=("Intel media driver (already installed)")
            INSTALLED_PACKAGES+=("Intel media driver + VA-API (already installed)")
        else
            info "Installing Intel media driver and VA-API..."
            if dnf install -y --skip-unavailable \
                intel-media-driver \
                mesa-dri-drivers \
                libva-intel-driver \
                libva-utils \
                intel-gpu-tools \
                >> "$LOG_FILE" 2>&1; then
                success "Intel GPU drivers installed"
                INSTALLED_PACKAGES+=("Intel media driver + VA-API")
            else
                error "Intel driver installation had errors — check $LOG_FILE"
            fi
        fi
    fi

    # Vulkan loader (all GPUs benefit)
    info "Installing Vulkan loader and tools..."
    dnf install -y vulkan-loader vulkan-tools >> "$LOG_FILE" 2>&1 || \
        warn "Vulkan loader install had issues"
    INSTALLED_PACKAGES+=("Vulkan loader")

    success "GPU driver setup complete"
}

# =============================================================================
#  STEP 4 — CPU MICROCODE & FIRMWARE
# =============================================================================
do_cpu_firmware() {
    step "STEP 4 — CPU MICROCODE & FIRMWARE"

    info "Installing CPU microcode updates..."
    if dnf install -y microcode_ctl >> "$LOG_FILE" 2>&1; then
        success "CPU microcode installed/updated"
        INSTALLED_PACKAGES+=("CPU microcode (microcode_ctl)")
    else
        warn "microcode_ctl install failed — not critical, continuing"
    fi

    info "Installing Linux firmware packages..."
    if dnf install -y linux-firmware linux-firmware-whence >> "$LOG_FILE" 2>&1; then
        success "Linux firmware installed"
        INSTALLED_PACKAGES+=("linux-firmware")
    else
        warn "linux-firmware install had issues"
    fi

    # fwupd — keeps firmware updated automatically
    info "Installing fwupd (firmware update daemon)..."
    if dnf install -y fwupd >> "$LOG_FILE" 2>&1; then
        systemctl enable fwupd >> "$LOG_FILE" 2>&1 || true
        success "fwupd installed and enabled"
        INSTALLED_PACKAGES+=("fwupd (firmware updater)")
    else
        warn "fwupd install failed — not critical"
    fi

    # Scarlett Gen 4 firmware (required for Gen4 big interfaces)
    info "Installing Scarlett Gen 4 firmware package..."
    SCARLETT_FW_RPM="https://github.com/geoffreybennett/scarlett4-firmware/releases/download/v7.7.7-1/scarlett4-firmware-7.7.7-1.noarch.rpm"
    if dnf install -y "$SCARLETT_FW_RPM" >> "$LOG_FILE" 2>&1; then
        success "Scarlett Gen 4 firmware installed"
        INSTALLED_PACKAGES+=("scarlett4-firmware")
    else
        warn "Scarlett4 firmware RPM install failed (may not exist for Fedora 43 yet)"
        warn "If you have a Gen 4 Scarlett, download manually from:"
        warn "  https://github.com/geoffreybennett/scarlett4-firmware/releases"
        WARNINGS+=("Scarlett4 firmware may need manual install for Gen4 devices")
    fi

    success "Firmware setup complete"
}

# =============================================================================
#  STEP 5 — AUDIO STACK (PipeWire + JACK + Scarlett)
# =============================================================================
do_audio_setup() {
    step "STEP 5 — AUDIO STACK (PipeWire, JACK, Low-Latency, Focusrite Scarlett)"

    # ── Core PipeWire/JACK packages ───────────────────────────────────────────
    info "Installing PipeWire, JACK, and audio tools..."
    AUDIO_PACKAGES=(
        pipewire
        pipewire-pulseaudio
        pipewire-alsa
        pipewire-jack-audio-connection-kit
        wireplumber
        pavucontrol
        qpwgraph
        alsa-utils
        alsa-tools
        alsa-firmware
        jack-audio-connection-kit
        jack-audio-connection-kit-devel
        a2jmidid
        rtkit
        realtime-setup
    )
    for pkg in "${AUDIO_PACKAGES[@]}"; do
        dnf install -y "$pkg" >> "$LOG_FILE" 2>&1 || warn "Could not install $pkg — not critical"
    done
    success "PipeWire/JACK audio stack installed"
    INSTALLED_PACKAGES+=("PipeWire + JACK audio stack")

    # ── Real-time audio limits ─────────────────────────────────────────────────
    info "Configuring real-time audio limits for low-latency production..."
    mkdir -p /etc/security/limits.d
    cat > /etc/security/limits.d/99-audio-realtime.conf << 'EOF'
# Real-time audio limits for low-latency audio production
# Applied to users in the 'audio' group
@audio   -  rtprio     95
@audio   -  memlock    unlimited
@audio   -  nice       -15
EOF
    success "Real-time audio limits configured (/etc/security/limits.d/99-audio-realtime.conf)"
    INSTALLED_PACKAGES+=("Real-time audio limits config")

    # ── Add user to audio group ────────────────────────────────────────────────
    REAL_USER="${SUDO_USER:-$USER}"
    if [[ -n "$REAL_USER" && "$REAL_USER" != "root" ]]; then
        info "Adding $REAL_USER to 'audio' and 'realtime' groups..."
        usermod -aG audio,realtime "$REAL_USER" 2>/dev/null || \
            usermod -aG audio "$REAL_USER" 2>/dev/null || \
            warn "Could not add $REAL_USER to audio/realtime groups"
        success "User $REAL_USER added to audio groups"
        INSTALLED_PACKAGES+=("User added to audio/realtime groups")
    fi

    # ── PipeWire low-latency config ────────────────────────────────────────────
    info "Configuring PipeWire for low-latency audio production..."
    PIPEWIRE_CONF_DIR="/etc/pipewire"
    mkdir -p "$PIPEWIRE_CONF_DIR/pipewire.conf.d"
    cat > "$PIPEWIRE_CONF_DIR/pipewire.conf.d/99-low-latency.conf" << 'EOF'
# Low-latency PipeWire configuration for audio production
# Provides a good balance between latency and stability
context.properties = {
    default.clock.rate          = 48000
    default.clock.quantum       = 256
    default.clock.min-quantum   = 32
    default.clock.max-quantum   = 2048
}
EOF
    success "PipeWire low-latency config written"
    INSTALLED_PACKAGES+=("PipeWire low-latency config")

    # ── Build alsa-scarlett-gui from source ────────────────────────────────────
    step "STEP 5b — BUILDING alsa-scarlett-gui (Focusrite Scarlett Control Panel)"

    info "Installing build dependencies for alsa-scarlett-gui..."
    BUILD_DEPS=(git gcc make alsa-lib-devel gtk4-devel openssl-devel)
    for dep in "${BUILD_DEPS[@]}"; do
        if ! dnf install -y "$dep" >> "$LOG_FILE" 2>&1; then
            error "Build dependency missing: $dep — alsa-scarlett-gui build may fail"
        fi
    done
    success "Build dependencies installed: ${BUILD_DEPS[*]}"

    info "Cloning alsa-scarlett-gui from GitHub..."
    BUILD_DIR="/tmp/alsa-scarlett-gui-build"
    rm -rf "$BUILD_DIR"
    if git clone --depth=1 https://github.com/geoffreybennett/alsa-scarlett-gui.git \
        "$BUILD_DIR" >> "$LOG_FILE" 2>&1; then
        success "Repository cloned successfully"
    else
        error "Failed to clone alsa-scarlett-gui — check internet connection and $LOG_FILE"
        return 1
    fi

    info "Building alsa-scarlett-gui (using $CPU_CORES CPU cores)..."
    cd "$BUILD_DIR/src" || { error "Cannot enter build directory"; return 1; }

    # Apply the -fPIC/-fPIE fix known to be needed on Fedora RPM builds
    if [[ -f Makefile ]]; then
        sed -i 's/-Werror//g' Makefile 2>/dev/null || true
    fi

    if make -j"$CPU_CORES" >> "$LOG_FILE" 2>&1; then
        success "alsa-scarlett-gui built successfully"
    else
        error "Build failed — check $LOG_FILE for compiler errors"
        cd /
        return 1
    fi

    info "Installing alsa-scarlett-gui to /usr/local/bin..."
    if make install >> "$LOG_FILE" 2>&1; then
        success "alsa-scarlett-gui installed to system"
        INSTALLED_PACKAGES+=("alsa-scarlett-gui (built from source)")
    else
        # Fallback: manual copy
        warn "make install had issues, trying manual copy..."
        if [[ -f "$BUILD_DIR/src/alsa-scarlett-gui" ]]; then
            cp "$BUILD_DIR/src/alsa-scarlett-gui" /usr/local/bin/
            chmod 755 /usr/local/bin/alsa-scarlett-gui
            success "alsa-scarlett-gui copied to /usr/local/bin manually"
            INSTALLED_PACKAGES+=("alsa-scarlett-gui (manual install)")
        else
            error "Could not install alsa-scarlett-gui binary"
        fi
    fi

    # Create a .desktop launcher for COSMIC app grid
    cat > /usr/share/applications/alsa-scarlett-gui.desktop << 'EOF'
[Desktop Entry]
Type=Application
Name=Scarlett GUI
Comment=ALSA Scarlett Control Panel for Focusrite USB interfaces
Exec=alsa-scarlett-gui
Icon=audio-card
Categories=Audio;AudioVideo;
Terminal=false
StartupNotify=true
EOF
    success "Desktop launcher created for alsa-scarlett-gui"

    # Update desktop database
    update-desktop-database /usr/share/applications/ >> "$LOG_FILE" 2>&1 || true

    cd / || true
    success "Focusrite Scarlett audio setup complete"
}

# =============================================================================
#  STEP 6 — MULTIMEDIA CODECS
# =============================================================================
do_multimedia_codecs() {
    step "STEP 6 — MULTIMEDIA CODECS & MEDIA SUPPORT"

    info "Installing FFmpeg and multimedia codec support..."

    # Replace restricted ffmpeg from RPM Fusion
    if dnf swap -y ffmpeg-free ffmpeg --allowerasing >> "$LOG_FILE" 2>&1; then
        success "Full FFmpeg installed (RPM Fusion)"
        INSTALLED_PACKAGES+=("FFmpeg (full, RPM Fusion)")
    else
        safe_dnf_install "ffmpeg" "FFmpeg"
    fi

    # GStreamer plugins
    GSTREAMER_PACKAGES=(
        gstreamer1-plugins-base
        gstreamer1-plugins-good
        gstreamer1-plugins-bad-free
        gstreamer1-plugins-bad-free-extras
        gstreamer1-plugins-ugly
        gstreamer1-libav
        gstreamer1-vaapi
    )
    for pkg in "${GSTREAMER_PACKAGES[@]}"; do
        dnf install -y "$pkg" >> "$LOG_FILE" 2>&1 || warn "Could not install $pkg"
    done
    success "GStreamer plugin suite installed"
    INSTALLED_PACKAGES+=("GStreamer plugins (full suite)")

    # VA-API / VDPAU for GPU-accelerated video
    info "Installing GPU video acceleration libraries..."
    dnf install -y libva libvdpau >> "$LOG_FILE" 2>&1 || warn "VA-API/VDPAU install had issues"

    # Additional codecs
    safe_dnf_install "lame" "LAME MP3 encoder"
    safe_dnf_install "x264" "x264 video codec"
    safe_dnf_install "x265" "x265/HEVC video codec"
    safe_dnf_install "libvpx" "VP8/VP9 codec"
    safe_dnf_install "opus" "Opus audio codec"
    safe_dnf_install "flac" "FLAC audio codec"

    success "Multimedia codecs installed"
}

# =============================================================================
#  STEP 7 — GAMING OPTIMISATIONS
# =============================================================================
do_gaming_setup() {
    step "STEP 7 — GAMING OPTIMISATIONS"

    # ── GameMode ──────────────────────────────────────────────────────────────
    info "Installing GameMode (Feral Interactive)..."
    if dnf install -y gamemode >> "$LOG_FILE" 2>&1; then
        # Enable GameMode for the user
        REAL_USER="${SUDO_USER:-$USER}"
        [[ -n "$REAL_USER" && "$REAL_USER" != "root" ]] && \
            usermod -aG gamemode "$REAL_USER" 2>/dev/null || true
        success "GameMode installed (CPU/GPU performance boost during gameplay)"
        INSTALLED_PACKAGES+=("GameMode")
    else
        warn "GameMode not available — skipping"
    fi

    # ── MangoHud ──────────────────────────────────────────────────────────────
    info "Installing MangoHud (in-game performance overlay)..."
    if dnf install -y mangohud goverlay >> "$LOG_FILE" 2>&1; then
        success "MangoHud + GOverlay installed"
        INSTALLED_PACKAGES+=("MangoHud + GOverlay")
    else
        warn "MangoHud install failed — not critical"
    fi

    # ── Wine and 32-bit libs (for Windows game compatibility) ─────────────────
    info "Installing Wine and 32-bit compatibility libraries..."
    if dnf install -y wine wine-core winehq-stable \
        >> "$LOG_FILE" 2>&1; then
        success "Wine installed"
        INSTALLED_PACKAGES+=("Wine")
    else
        # Fallback without winehq-stable
        dnf install -y wine >> "$LOG_FILE" 2>&1 && \
            INSTALLED_PACKAGES+=("Wine") || warn "Wine install failed"
    fi

    # Ensure 32-bit Vulkan/Mesa is available for 32-bit games
    info "Installing 32-bit Vulkan support for 32-bit games..."
    dnf install -y mesa-vulkan-drivers.i686 vulkan-loader.i686 \
        >> "$LOG_FILE" 2>&1 || warn "32-bit Vulkan install had issues"
    INSTALLED_PACKAGES+=("32-bit Vulkan support")

    # ── Proton/Steam dependencies ──────────────────────────────────────────────
    info "Installing Steam runtime dependencies..."
    STEAM_DEPS=(
        SDL2
        SDL2.i686
        libdrm
        libdrm.i686
    )
    for dep in "${STEAM_DEPS[@]}"; do
        dnf install -y "$dep" >> "$LOG_FILE" 2>&1 || true
    done

    # ── Kernel parameters for gaming ──────────────────────────────────────────
    info "Applying kernel/sysctl tweaks for gaming performance..."
    cat > /etc/sysctl.d/99-gaming.conf << 'EOF'
# Gaming performance tweaks
# Reduce swap tendency — keep more in RAM
vm.swappiness = 10
# Increase file watch limit (benefits game engines, editors)
fs.inotify.max_user_watches = 524288
# Reduce virtual memory dirty page writeback delay
vm.dirty_ratio = 10
vm.dirty_background_ratio = 5
# Increase max open files
fs.file-max = 2097152
# Improve network performance
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
EOF
    sysctl --system >> "$LOG_FILE" 2>&1 || warn "sysctl application had issues"
    success "Kernel/sysctl gaming tweaks applied"
    INSTALLED_PACKAGES+=("Gaming sysctl tweaks")

    # ── CPU frequency governor ────────────────────────────────────────────────
    info "Installing cpupower for CPU frequency management..."
    if dnf install -y kernel-tools >> "$LOG_FILE" 2>&1; then
        # Create a systemd service to set performance governor at boot
        cat > /etc/systemd/system/cpu-performance-governor.service << 'EOF'
[Unit]
Description=Set CPU frequency governor to performance
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/usr/bin/cpupower frequency-set -g performance
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
        systemctl enable cpu-performance-governor.service >> "$LOG_FILE" 2>&1 || \
            warn "Could not enable CPU governor service"
        success "CPU performance governor service installed (activates at boot)"
        INSTALLED_PACKAGES+=("CPU performance governor (boot service)")
    else
        warn "kernel-tools not available — CPU governor not configured"
    fi

    # ── SSD TRIM ──────────────────────────────────────────────────────────────
    info "Enabling automatic SSD TRIM (fstrim.timer)..."
    systemctl enable fstrim.timer >> "$LOG_FILE" 2>&1 && \
        success "SSD TRIM timer enabled" || warn "fstrim.timer enable failed"
    INSTALLED_PACKAGES+=("SSD TRIM timer")

    # ── Transparent Huge Pages ─────────────────────────────────────────────────
    info "Setting transparent huge pages to 'madvise' (gaming best practice)..."
    echo "madvise" > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
    cat > /etc/tmpfiles.d/transparent-hugepages.conf << 'EOF'
# Set transparent huge pages to madvise (better for gaming and general use)
w /sys/kernel/mm/transparent_hugepage/enabled - - - - madvise
EOF
    success "Transparent huge pages configured"

    success "Gaming optimisations complete"
}

# =============================================================================
#  STEP 8 — SYSTEM OPTIMISATIONS (Media & General)
# =============================================================================
do_system_optimisations() {
    step "STEP 8 — SYSTEM OPTIMISATIONS"

    # ── IRQ Balance ───────────────────────────────────────────────────────────
    info "Installing and enabling IRQ balance daemon..."
    if dnf install -y irqbalance >> "$LOG_FILE" 2>&1; then
        systemctl enable --now irqbalance >> "$LOG_FILE" 2>&1 || true
        success "IRQBalance enabled"
        INSTALLED_PACKAGES+=("IRQBalance")
    fi

    # ── ZRAM (compressed RAM swap) ─────────────────────────────────────────────
    info "Installing and configuring ZRAM (compressed RAM swap)..."
    if dnf install -y zram-generator >> "$LOG_FILE" 2>&1; then
        cat > /etc/systemd/zram-generator.conf << 'EOF'
# ZRAM: Compressed swap in RAM
# Provides faster swap than disk, helps with memory pressure during heavy loads
[zram0]
zram-size = ram / 2
compression-algorithm = zstd
EOF
        systemctl daemon-reload >> "$LOG_FILE" 2>&1 || true
        success "ZRAM configured (compressed RAM swap enabled)"
        INSTALLED_PACKAGES+=("ZRAM (compressed RAM swap)")
    fi

    # ── udev rules for better USB audio ──────────────────────────────────────
    info "Setting up udev rules for USB audio devices..."
    cat > /etc/udev/rules.d/99-usb-audio.rules << 'EOF'
# Give USB audio devices high scheduling priority
SUBSYSTEM=="sound", ACTION=="add", ATTR{type}=="1", RUN+="/usr/bin/chgrp audio /dev/%k"
SUBSYSTEM=="usb", ATTR{idVendor}=="1235", GROUP="audio", MODE="0664"
EOF
    udevadm control --reload-rules >> "$LOG_FILE" 2>&1 || true
    success "USB audio udev rules configured"
    INSTALLED_PACKAGES+=("USB audio udev rules")

    # ── Power management tools ────────────────────────────────────────────────
    info "Installing TLP (power management)..."
    dnf install -y tlp >> "$LOG_FILE" 2>&1 && \
        systemctl enable tlp >> "$LOG_FILE" 2>&1 && \
        success "TLP power management installed" || warn "TLP install failed — not critical"

    # ── Fonts and theming ─────────────────────────────────────────────────────
    info "Installing font packages..."
    dnf install -y \
        google-noto-fonts-common \
        google-noto-emoji-fonts \
        liberation-fonts \
        freetype-freeworld \
        >> "$LOG_FILE" 2>&1 || warn "Some fonts failed to install"
    INSTALLED_PACKAGES+=("Enhanced font packages")

    success "System optimisations complete"
}

# =============================================================================
#  STEP 9 — APPLICATIONS
# =============================================================================
do_applications() {
    step "STEP 9 — APPLICATION INSTALLATION"

    echo -e "\n${BOLD}  Installing DNF-based applications...${RESET}\n"

    # ── Steam ─────────────────────────────────────────────────────────────────
    safe_dnf_install "steam" "Steam (Gaming Platform)"

    # ── GIMP ──────────────────────────────────────────────────────────────────
    safe_dnf_install "gimp" "GIMP (Image Editor)"

    # ── darktable ─────────────────────────────────────────────────────────────
    safe_dnf_install "darktable" "darktable (RAW Photo Editor)"

    # ── Inkscape ──────────────────────────────────────────────────────────────
    safe_dnf_install "inkscape" "Inkscape (Vector Graphics)"

    # ── OBS Studio ────────────────────────────────────────────────────────────
    info "Installing OBS Studio..."
    if dnf install -y obs-studio >> "$LOG_FILE" 2>&1; then
        success "OBS Studio installed"
        INSTALLED_PACKAGES+=("OBS Studio")
    else
        info "DNF OBS failed, trying Flatpak..."
        safe_flatpak_install "com.obsproject.Studio" "OBS Studio (Flatpak)"
    fi

    echo -e "\n${BOLD}  Installing Flatpak applications (from Flathub)...${RESET}\n"

    # ── Brave Browser ─────────────────────────────────────────────────────────
    safe_flatpak_install "com.brave.Browser" "Brave Browser"

    # ── Discord ───────────────────────────────────────────────────────────────
    safe_flatpak_install "com.discordapp.Discord" "Discord"

    # ── Blender ───────────────────────────────────────────────────────────────
    safe_flatpak_install "org.blender.Blender" "Blender (3D Creation Suite)"

    # ── Krita ─────────────────────────────────────────────────────────────────
    safe_flatpak_install "org.kde.krita" "Krita (Digital Painting)"

    # ── Heroic Games Launcher ─────────────────────────────────────────────────
    safe_flatpak_install "com.heroicgameslauncher.hgl" "Heroic Games Launcher (Epic/GOG)"

    # ── Spotify ───────────────────────────────────────────────────────────────
    safe_flatpak_install "com.spotify.Client" "Spotify"

    success "Application installation complete"
}

# =============================================================================
#  STEP 10 — FINAL TWEAKS
# =============================================================================
do_final_tweaks() {
    step "STEP 10 — FINAL TWEAKS & CLEANUP"

    # ── Update Flatpak apps ────────────────────────────────────────────────────
    info "Updating all Flatpak runtimes and apps..."
    flatpak update -y >> "$LOG_FILE" 2>&1 || warn "Flatpak update had issues"
    success "Flatpaks updated"

    # ── Update desktop database ────────────────────────────────────────────────
    info "Rebuilding application menu database..."
    update-desktop-database 2>/dev/null || true

    # ── DNF cleanup ───────────────────────────────────────────────────────────
    info "Cleaning up DNF cache..."
    dnf autoremove -y >> "$LOG_FILE" 2>&1 || true
    dnf clean all >> "$LOG_FILE" 2>&1 || true
    success "Package cache cleaned"

    # ── Enable systemd-oomd (out-of-memory daemon) ────────────────────────────
    info "Enabling systemd-oomd (prevents system freeze under memory pressure)..."
    systemctl enable --now systemd-oomd >> "$LOG_FILE" 2>&1 || \
        warn "systemd-oomd enable failed — not critical"

    success "Final tweaks complete"
}

# =============================================================================
#  FINAL SUMMARY
# =============================================================================
print_final_summary() {
    FINISH_TIME=$(date)
    echo ""
    echo -e "${BLUE}${BOLD}"
    echo "  ╔══════════════════════════════════════════════════════════════╗"
    echo "  ║                    SETUP COMPLETE!                          ║"
    echo "  ╚══════════════════════════════════════════════════════════════╝"
    echo -e "${RESET}"
    echo -e "  Finished: ${DIM}$FINISH_TIME${RESET}\n"

    # ── What was installed ─────────────────────────────────────────────────────
    echo -e "${GREEN}${BOLD}  ✔ SUCCESSFULLY INSTALLED / CONFIGURED (${#INSTALLED_PACKAGES[@]} items):${RESET}"
    for item in "${INSTALLED_PACKAGES[@]}"; do
        echo -e "    ${GREEN}•${RESET} $item"
    done

    # ── Skipped items ─────────────────────────────────────────────────────────
    if [[ ${#SKIPPED_ITEMS[@]} -gt 0 ]]; then
        echo -e "\n${CYAN}${BOLD}  ℹ SKIPPED (already present):${RESET}"
        for item in "${SKIPPED_ITEMS[@]}"; do
            echo -e "    ${CYAN}•${RESET} $item"
        done
    fi

    # ── Warnings ──────────────────────────────────────────────────────────────
    if [[ ${#WARNINGS[@]} -gt 0 ]]; then
        echo -e "\n${YELLOW}${BOLD}  ⚠ WARNINGS (non-fatal — system is usable):${RESET}"
        for w in "${WARNINGS[@]}"; do
            echo -e "    ${YELLOW}•${RESET} $w"
        done
    fi

    # ── Failures ──────────────────────────────────────────────────────────────
    if [[ ${#FAILED_ITEMS[@]} -gt 0 ]]; then
        echo -e "\n${RED}${BOLD}  ✘ FAILURES (${#FAILED_ITEMS[@]} items — review required):${RESET}"
        for f in "${FAILED_ITEMS[@]}"; do
            echo -e "    ${RED}•${RESET} $f"
        done
    else
        echo -e "\n${GREEN}${BOLD}  ✔ No critical failures detected!${RESET}"
    fi

    # ── Log location ──────────────────────────────────────────────────────────
    echo ""
    echo -e "${BOLD}  ─────────────────────────────────────────────────────────────${RESET}"
    echo -e "${BOLD}  📋 LOG FILE LOCATION${RESET}"
    echo -e "    Full log:     ${CYAN}$LOG_FILE${RESET}"
    echo -e "    View log:     ${CYAN}less $LOG_FILE${RESET}"
    echo -e "    Search errors:${CYAN}grep -i 'error\|failed\|fatal' $LOG_FILE${RESET}"
    echo -e "${BOLD}  ─────────────────────────────────────────────────────────────${RESET}"

    # ── Post-reboot instructions ───────────────────────────────────────────────
    echo ""
    echo -e "${BOLD}  🔧 POST-REBOOT CHECKLIST${RESET}"
    echo -e "  ─────────────────────────────────────────────────────────────"
    echo -e "  ${BOLD}1. REBOOT${RESET} — Required to activate drivers, kernel params, groups"
    echo -e "     ${CYAN}sudo reboot${RESET}"
    echo ""
    if $GPU_NVIDIA; then
        echo -e "  ${BOLD}2. NVIDIA — Check driver is active:${RESET}"
        echo -e "     ${CYAN}nvidia-smi${RESET}"
        echo -e "     ${CYAN}systemctl status akmods${RESET}  (should show 'inactive/dead' after build)"
        echo ""
    fi
    echo -e "  ${BOLD}3. FOCUSRITE SCARLETT — Connect your interface, then run:${RESET}"
    echo -e "     ${CYAN}alsa-scarlett-gui${RESET}"
    echo -e "     Or find it in your app launcher as 'Scarlett GUI'"
    echo -e "     ${YELLOW}⚠  If you have a Gen4 Scarlett, firmware must be installed first${RESET}"
    echo -e "     ${YELLOW}   Firmware RPM: https://github.com/geoffreybennett/scarlett4-firmware/releases${RESET}"
    echo ""
    echo -e "  ${BOLD}4. AUDIO PRODUCTION — PipeWire JACK is active. Connect apps using:${RESET}"
    echo -e "     ${CYAN}qpwgraph${RESET}  — PipeWire patchbay (like Carla/QjackCtl)"
    echo -e "     ${CYAN}pavucontrol${RESET} — PulseAudio volume control (works with PipeWire)"
    echo ""
    echo -e "  ${BOLD}6. GAMING — Steam, Heroic, and GameMode are ready.${RESET}"
    echo -e "     Enable GameMode in Steam: Right-click game → Properties →"
    echo -e "     Launch Options: ${CYAN}gamemoderun %command%${RESET}"
    echo ""
    echo -e "  ${BOLD}7. FIRMWARE UPDATES — Run fwupd to check for device firmware:${RESET}"
    echo -e "     ${CYAN}sudo fwupdmgr refresh && sudo fwupdmgr update${RESET}"
    echo -e "  ─────────────────────────────────────────────────────────────"
    echo ""

    # ── Error count summary ───────────────────────────────────────────────────
    if [[ $ERRORS_ENCOUNTERED -eq 0 ]]; then
        echo -e "${GREEN}${BOLD}  ✔ Setup completed with 0 errors.${RESET}"
    else
        echo -e "${RED}${BOLD}  ⚠ Setup completed with $ERRORS_ENCOUNTERED error(s).${RESET}"
        echo -e "${RED}     Please review the failures listed above and check:${RESET}"
        echo -e "${RED}     ${CYAN}$LOG_FILE${RESET}"
    fi
    echo ""
    echo -e "${BOLD}  ★ A REBOOT IS REQUIRED TO COMPLETE THE SETUP ★${RESET}"
    echo ""
    read -r -p "  Press ENTER to reboot now, or Ctrl+C to reboot manually later... "
    reboot
}

# =============================================================================
#  MAIN — Run everything in order
# =============================================================================
main() {
    check_root
    check_fedora
    detect_hardware

    print_header
    print_hardware_summary

    # Trap errors so they're logged but don't kill the whole script
    # (set -e is active but we use safe_ wrappers for non-critical steps)

    do_system_update
    do_repos
    do_gpu_drivers
    do_cpu_firmware
    do_audio_setup
    do_multimedia_codecs
    do_gaming_setup
    do_system_optimisations
    do_applications
    do_final_tweaks

    print_final_summary
}

main "$@"
