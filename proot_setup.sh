#!/data/data/com.termux/files/usr/bin/bash
if [ -z "$BASH_VERSION" ]; then exec bash "$0" "$@"; fi

# Wikilow Proot Installer
# Repository: https://github.com/Santuybe/

# UI and Utility functions
get_time() { date +%T; }
log_info() { echo "[$(get_time)] [INFO] $*"; }
log_warn() { echo "[$(get_time)] [WARNING] $*"; }
log_err() { echo "[$(get_time)] [ERROR] $*"; }
log_quest() { printf "[$(get_time)] [QUESTION] $*"; }

# Banner Definition
show_banner() {
    echo ""
    echo " +----------------------------------------------------------+"
    echo " |  W I K I L O W   P R O O T   I N S T A L L E R           |"
    echo " |  Repository: https://github.com/Santuybe/                |"
    echo " +----------------------------------------------------------+"
    echo ""
}

# Guest setup function (Unified for all methods)
setup_guest_env() {
    log_info "Configuring guest environment for $SELECTED ($INSTALL_MODE)..."

    # Helper for running commands in guest during setup
    guest_run() {
        if [ "$INSTALL_MODE" = "chroot" ]; then
            su -c "chroot $FS_DIR /bin/sh -c \"$1\""
        else
            proot --link2symlink -0 -r "$FS_DIR" /bin/sh -c "$1"
        fi
    }

    # Helper for writing files to guest
    guest_write() {
        local target="$1"
        local content="$2"
        if [ "$INSTALL_MODE" = "chroot" ]; then
            printf "%s" "$content" | su -c "cat > $FS_DIR$target"
        else
            printf "%s" "$content" > "$FS_DIR$target"
        fi
    }

    # 1. Inject Banner
    [ "$INSTALL_MODE" = "chroot" ] && su -c "mkdir -p $FS_DIR/etc" || mkdir -p "$FS_DIR/etc"
    BANNER_TYPE="PROOT"
    [ "$INSTALL_MODE" = "chroot" ] && BANNER_TYPE="CHROOT"
    BANNER="
 +----------------------------------------------------------+
 |  W I K I L O W   $BANNER_TYPE   I N S T A L L E R           |
 |  Repository: https://github.com/Santuybe/                |
 +----------------------------------------------------------+
"
    guest_write "/etc/wikilow-banner" "$BANNER"

    if [ "$INSTALL_MODE" = "chroot" ]; then
        if ! su -c "grep -q 'wikilow-banner' $FS_DIR/etc/profile 2>/dev/null"; then
            su -c "echo 'cat /etc/wikilow-banner' >> $FS_DIR/etc/profile"
        fi
    else
        if ! grep -q "wikilow-banner" "$FS_DIR/etc/profile" 2>/dev/null; then
            echo "cat /etc/wikilow-banner" >> "$FS_DIR/etc/profile"
        fi
    fi

    # 2. Hardware Mock (Proot only, Chroot uses real hardware info usually)
    if [ "$INSTALL_MODE" = "proot" ]; then
        MOCK_DIR="$FS_DIR/etc/wikilow-mock"
        mkdir -p "$MOCK_DIR"
        cat > "$MOCK_DIR/cpuinfo" << 'EOF'
processor	: 0
BogoMIPS	: 100.00
Features	: fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics fphp asimdhp cpuid asimdrdm jscvt fcma lrcpc dcpop sha3 sm3 sm4 asimdfhm dit uscat ilrcpc flagm sb paca pacg dcpodp sv2
CPU implementer	: 0x41
CPU architecture: 8
CPU variant	: 0x0
CPU part	: 0xd03
CPU revision	: 4
EOF
        cat > "$MOCK_DIR/meminfo" << 'EOF'
MemTotal:        8192000 kB
MemFree:         4096000 kB
MemAvailable:    5120000 kB
Buffers:          200000 kB
Cached:          1000000 kB
EOF
    fi

    # 3. Create storage mount points
    if [ "$INSTALL_MODE" = "chroot" ]; then
        su -c "mkdir -p $FS_DIR/sdcard $FS_DIR/storage $FS_DIR/mnt $FS_DIR/host-rootfs"
    else
        mkdir -p "$FS_DIR/sdcard" "$FS_DIR/storage" "$FS_DIR/mnt" "$FS_DIR/host-rootfs"
    fi

    # 4. Sudo stub (Only if not exists)
    if [ "$INSTALL_MODE" = "chroot" ]; then
        if ! su -c "test -f $FS_DIR/usr/bin/sudo"; then
            su -c "mkdir -p $FS_DIR/usr/bin"
            printf "#!/bin/sh\nexec \"\$@\"\n" | su -c "cat > $FS_DIR/usr/bin/sudo"
            su -c "chmod +x $FS_DIR/usr/bin/sudo"
        fi
    else
        if [ ! -f "$FS_DIR/usr/bin/sudo" ]; then
            mkdir -p "$FS_DIR/usr/bin"
            printf "#!/bin/sh\nexec \"\$@\"\n" > "$FS_DIR/usr/bin/sudo"
            chmod +x "$FS_DIR/usr/bin/sudo"
        fi
    fi

    # 5. System Monitor Setup
    log_info "Setting up system monitor (tmux)..."

    # Try to install tmux and dependencies inside guest
    case "$SELECTED" in
        ubuntu|debian|kali) guest_run "apt update && apt install -y tmux curl bc" ;;
        alpine) guest_run "apk add tmux curl bc" ;;
        archlinux) guest_run "pacman -Sy --noconfirm tmux curl bc" ;;
        fedora) guest_run "dnf install -y tmux curl bc" ;;
        void) guest_run "xbps-install -Sy tmux curl bc" ;;
    esac

    SYSINFO_SCRIPT='#!/bin/sh
get_cpu() { grep "cpu " /proc/stat | awk "{usage=(\$2+\$4)*100/(\$2+\$4+\$5)} END {printf \"%.1f%%\", usage}"; }
get_mem() { free -m | awk "/Mem:/ {printf \"%.0f/%.0fMB\", \$3, \$2}"; }
get_temp() {
    for f in /sys/class/thermal/thermal_zone*/temp; do
        [ -f "$f" ] && read -r t < "$f" && printf "%.1f°C" "$(echo "scale=1; $t/1000" | bc)" && break
    done
}
get_bat() {
    for d in /sys/class/power_supply/*; do
        if [ -f "$d/capacity" ]; then
            read -r cap < "$d/capacity"
            read -r stat < "$d/status"
            printf "%d%%(%s)" "$cap" "$(echo "$stat" | cut -c1)"
            break
        fi
    done
}
get_net() {
    R1=$(awk "NR>2 && \$1 != \"lo:\" {sum+=\$2} END {print sum}" /proc/net/dev)
    sleep 1
    R2=$(awk "NR>2 && \$1 != \"lo:\" {sum+=\$2} END {print sum}" /proc/net/dev)
    SPEED=$(( (R2 - R1) / 1024 ))
    if [ "$SPEED" -gt 1024 ]; then
        printf "%.1f MB/s" "$(echo "scale=1; $SPEED/1024" | bc)"
    else
        printf "%d KB/s" "$SPEED"
    fi
}
echo "CPU:$(get_cpu) | RAM:$(get_mem) | TEMP:$(get_temp) | BAT:$(get_bat) | NET:$(get_net)"
'
    guest_write "/usr/local/bin/sysinfo.sh" "$SYSINFO_SCRIPT"
    guest_run "chmod +x /usr/local/bin/sysinfo.sh"

    TMUX_CONF='set -g status-position top
set -g status-interval 2
set -g status-right "#(/usr/local/bin/sysinfo.sh)"
set -g status-right-length 100
set -g status-left "[#S] "
set -g status-bg black
set -g status-fg white
'
    guest_write "/etc/tmux.conf" "$TMUX_CONF"

    # 6. Non-root User
    echo ""
    log_quest "Create a non-root user (e.g. wikilow)? [y/N]: "
    read -r create_user
    if [[ "$create_user" =~ ^[Yy]$ ]]; then
        log_quest "Enter username: "
        read -r UNAME
        if [ -n "$UNAME" ]; then
            log_info "Setting up user $UNAME..."
            # Detect internal shell
            INT_SHELL_GUEST="/bin/sh"
            if [ "$INSTALL_MODE" = "chroot" ]; then
                su -c "test -x $FS_DIR/bin/bash" && INT_SHELL_GUEST="/bin/bash"
            else
                [ -x "$FS_DIR/bin/bash" ] && INT_SHELL_GUEST="/bin/bash"
            fi

            U_SH="U=\$1
S=$INT_SHELL_GUEST
if command -v useradd >/dev/null; then
    useradd -m -s \"\$S\" \"\$U\" 2>/dev/null || :
else
    adduser -D -s \"\$S\" \"\$U\" 2>/dev/null || :
fi
mkdir -p /home/\"\$U\" 2>/dev/null
ln -s /sdcard /home/\"\$U\"/storage 2>/dev/null || :
ln -s /sdcard /home/\"\$U\"/sdcard 2>/dev/null || :
chown -R \"\$U\":\"\$U\" /home/\"\$U\" 2>/dev/null || :
mkdir -p /etc/sudoers.d
echo \"\$U ALL=(ALL:ALL) ALL\" > \"/etc/sudoers.d/\$U\" 2>/dev/null || :
"
            guest_write "/tmp/u.sh" "$U_SH"
            guest_run "sh /tmp/u.sh $UNAME"
            guest_run "rm -f /tmp/u.sh"
            LAUNCH_USER="$UNAME"
        fi
    fi
}

# START SCRIPT
show_banner

# Storage Setup Check
if [ ! -d "$HOME/storage" ]; then
    log_warn "Termux storage access not detected."
    log_quest "Run termux-setup-storage? [y/N]: "
    read -r tss
    if [[ "$tss" =~ ^[Yy]$ ]]; then
        termux-setup-storage
        echo "Please grant storage permission and press enter to continue..."
        read -r
    fi
fi

# Dependency Check
log_info "Checking dependencies..."
for pkg in wget proot tar xz-utils curl; do
    p_check=$pkg; [ "$pkg" = "xz-utils" ] && p_check="xz"
    if ! command -v "$p_check" >/dev/null 2>&1; then
        log_warn "$pkg is missing. Install? [y/N]: "
        read -r ic; if [[ "$ic" =~ ^[Yy]$ ]]; then pkg install "$pkg" -y; else exit 1; fi
    fi
done

ARCH=$(dpkg --print-architecture)
log_info "Architecture: $ARCH"

PD_INSTALLED=false; command -v proot-distro >/dev/null && PD_INSTALLED=true

echo ""
echo "Select Action:"
echo " 1. Install Distribution"
echo " 2. Uninstall Distribution"
log_quest "Choice [1-2]: "; read -r action_choice

if [ "$action_choice" = "2" ]; then
    echo ""
    echo "Installed (Proot):"
    manual_list=$(ls -d *-fs 2>/dev/null | sed 's/-fs//')
    [ -z "$manual_list" ] && echo " (None)" || echo "$manual_list"

    echo "Installed (Chroot):"
    chroot_list=$(su -c "ls -d /data/local/chroot/*-fs 2>/dev/null" | sed 's|/data/local/chroot/||;s/-fs//')
    [ -z "$chroot_list" ] && echo " (None)" || echo "$chroot_list"

    if $PD_INSTALLED; then
        echo "Installed (Official Proot):"
        proot-distro list | grep "Status: installed" -B1 | grep "Alias:" | sed 's/.*Alias: //' || echo " (None)"
    fi

    echo ""
    log_quest "Enter distro name to uninstall: "; read -r REMOVE_DISTRO
    if [ -n "$REMOVE_DISTRO" ]; then
        # Remove Proot
        if [ -d "${REMOVE_DISTRO}-fs" ]; then
            log_quest "Remove Proot $REMOVE_DISTRO? [y/N]: "; read -r conf_rem
            if [[ "$conf_rem" =~ ^[Yy]$ ]]; then rm -rf "${REMOVE_DISTRO}-fs" "${REMOVE_DISTRO}.sh"; log_info "Proot $REMOVE_DISTRO removed."; fi
        fi
        # Remove Chroot
        if su -c "test -d /data/local/chroot/${REMOVE_DISTRO}-fs"; then
            log_quest "Remove Chroot $REMOVE_DISTRO? [y/N]: "; read -r conf_rem_ch
            if [[ "$conf_rem_ch" =~ ^[Yy]$ ]]; then
                su -c "rm -rf /data/local/chroot/${REMOVE_DISTRO}-fs"
                rm -f "${REMOVE_DISTRO}-chroot.sh"
                log_info "Chroot $REMOVE_DISTRO removed."
            fi
        fi
        # Remove Official
        if $PD_INSTALLED; then
            if proot-distro list | grep -q "Alias: $REMOVE_DISTRO"; then
                log_quest "Remove official $REMOVE_DISTRO? [y/N]: "; read -r conf_rem_pd
                if [[ "$conf_rem_pd" =~ ^[Yy]$ ]]; then proot-distro remove "$REMOVE_DISTRO"; rm -f "${REMOVE_DISTRO}.sh"; log_info "Official $REMOVE_DISTRO removed."; fi
            fi
        fi
    fi
    exit 0
fi

# INSTALL FLOW
echo ""
echo "Select Installation Mode:"
echo " 1. Proot (No Root Required)"
echo " 2. Chroot (Root Required)"
log_quest "Choice [1-2]: "; read -r mode_choice

INSTALL_MODE="proot"
if [ "$mode_choice" = "2" ]; then
    if ! su -c "id" >/dev/null 2>&1; then
        log_err "Root access denied. Please grant root permission or use Proot mode."
        exit 1
    fi
    INSTALL_MODE="chroot"
    log_info "Chroot mode selected."
fi

echo ""
echo "Available Distributions:"
echo " 1. alpine  2. archlinux  3. debian  4. fedora  5. kali  6. ubuntu  7. void"
log_quest "Select distro [1-7]: "; read -r choice
case "$choice" in
    1) SELECTED="alpine";; 2) SELECTED="archlinux";; 3) SELECTED="debian";;
    4) SELECTED="fedora";; 5) SELECTED="kali";; 6) SELECTED="ubuntu";; 7) SELECTED="void";;
    *) log_err "Invalid selection"; exit 1;;
esac

METHOD="manual"
if [ "$INSTALL_MODE" = "proot" ] && $PD_INSTALLED; then
    IS_PD_INSTALLED=false
    proot-distro list | grep "Status: installed" -B1 | grep -q "Alias: $SELECTED" && IS_PD_INSTALLED=true

    if $IS_PD_INSTALLED; then
        echo ""
        log_warn "Official $SELECTED is already installed."
        echo " 1. Use existing installation  2. Reinstall official  3. Install manual (External)"
        log_quest "Choice [1-3]: "; read -r mc
        case "$mc" in
            1) METHOD="official";;
            2) proot-distro remove "$SELECTED"; proot-distro install "$SELECTED"; METHOD="official";;
            3) METHOD="manual";;
        esac
    else
        echo ""
        echo "Choose method for $SELECTED:"
        echo " 1. Official proot-distro (Recommended)  2. Manual installation"
        log_quest "Choice [1-2]: "; read -r mc
        [ "$mc" = "1" ] && METHOD="official" || METHOD="manual"
    fi
fi

if [ "$METHOD" = "official" ]; then
    proot-distro list | grep "Status: installed" -B1 | grep -q "Alias: $SELECTED" || proot-distro install "$SELECTED"
    FS_DIR="/data/data/com.termux/files/usr/var/lib/proot-distro/installed-rootfs/$SELECTED"
else
    if [ "$INSTALL_MODE" = "chroot" ]; then
        FS_DIR="/data/local/chroot/${SELECTED}-fs"
        if su -c "test -d $FS_DIR"; then
            log_warn "Chroot $FS_DIR exists. Reinstall? [y/N]: "; read -r c
            if [[ "$c" =~ ^[Yy]$ ]]; then su -c "rm -rf $FS_DIR"; else exit 0; fi
        fi
    else
        FS_DIR="$HOME/${SELECTED}-fs"
        if [ -d "$FS_DIR" ]; then
            log_warn "Proot $FS_DIR exists. Reinstall? [y/N]: "; read -r c
            if [[ "$c" =~ ^[Yy]$ ]]; then rm -rf "$FS_DIR"; else exit 0; fi
        fi
    fi

    # Download
    case "$ARCH" in aarch64) PARCH="aarch64";; arm) PARCH="arm";; x86_64|amd64) PARCH="x86_64";; i686|x86) PARCH="i686";; *) exit 1;; esac
    log_info "Fetching download URL for $SELECTED ($ARCH)..."
    URL=$(curl -s https://api.github.com/repos/termux/proot-distro/releases | grep -o 'https://github.com/termux/proot-distro/releases/download/[^"]*' | grep "${SELECTED}" | grep "${PARCH}" | head -n 1)

    if [ -z "$URL" ]; then
        log_err "Could not find a download URL for $SELECTED on $ARCH."
        exit 1
    fi

    log_info "Downloading rootfs..."
    wget "$URL" -O "${SELECTED}.tar.xz" || exit 1

    if [ "$INSTALL_MODE" = "chroot" ]; then
        su -c "mkdir -p $FS_DIR"
        log_info "Extracting (Chroot mode)..."
        su -c "tar -xJf ${SELECTED}.tar.xz -C $FS_DIR --exclude='dev' || :"
    else
        mkdir -p "$FS_DIR"
        log_info "Extracting (Proot mode)..."
        proot --link2symlink tar -xJf "${SELECTED}.tar.xz" -C "$FS_DIR" --exclude='dev' || :
    fi

    # Hoisting logic: detect and fix nested rootfs structure
    if [ "$INSTALL_MODE" = "chroot" ]; then
        # For chroot, we need to run these commands as root
        if [ "$(su -c "ls -1 $FS_DIR | wc -l")" -eq 1 ]; then
            nested_path=$(su -c "find $FS_DIR -maxdepth 1 -type d | grep -v \"^$FS_DIR$\" | head -n 1")
            if [ -n "$nested_path" ]; then
                log_info "Correcting nested rootfs structure..."
                su -c "mv $nested_path/* $FS_DIR/ 2>/dev/null || :"
                su -c "mv $nested_path/.* $FS_DIR/ 2>/dev/null || :"
                su -c "rmdir $nested_path 2>/dev/null || :"
            fi
        fi
        su -c "printf 'nameserver 8.8.8.8\n' > $FS_DIR/etc/resolv.conf"
    else
        if [ "$(ls -1 "$FS_DIR" | wc -l)" -eq 1 ]; then
            nested_path=$(find "$FS_DIR" -maxdepth 1 -type d | grep -v "^$FS_DIR$" | head -n 1)
            if [ -n "$nested_path" ]; then
                log_info "Correcting nested rootfs structure..."
                mv "$nested_path"/* "$FS_DIR/" 2>/dev/null || :
                mv "$nested_path"/.* "$FS_DIR/" 2>/dev/null || :
                rmdir "$nested_path" 2>/dev/null || :
            fi
        fi
        printf "nameserver 8.8.8.8\n" > "$FS_DIR/etc/resolv.conf"
    fi
    rm -f "${SELECTED}.tar.xz"
fi

# Setup guest environment
setup_guest_env

# Launcher creation
L_USER="${LAUNCH_USER:-root}"
L_HOME="/root"; [ "$L_USER" != "root" ] && L_HOME="/home/$L_USER"

# Detect shell for launcher
INT_SHELL="/bin/sh"
if [ "$INSTALL_MODE" = "chroot" ]; then
    su -c "test -x $FS_DIR/bin/bash" && INT_SHELL="/bin/bash"
else
    [ -x "$FS_DIR/bin/bash" ] && INT_SHELL="/bin/bash"
fi

if [ "$INSTALL_MODE" = "chroot" ]; then
    LAUNCHER_NAME="${SELECTED}-chroot.sh"
    cat > "$LAUNCHER_NAME" << EOF
#!/data/data/com.termux/files/usr/bin/bash
# Chroot Launcher for $SELECTED
FS_DIR="$FS_DIR"
L_USER="$L_USER"
L_HOME="$L_HOME"
INT_SHELL="$INT_SHELL"

# Mount Function
do_mount() {
    su -c "
        mkdir -p \$FS_DIR/dev \$FS_DIR/proc \$FS_DIR/sys \$FS_DIR/dev/pts \$FS_DIR/sdcard \$FS_DIR/host-rootfs
        mount -o bind /dev \$FS_DIR/dev
        mount -o bind /dev/pts \$FS_DIR/dev/pts
        mount -t proc proc \$FS_DIR/proc
        mount -t sysfs sysfs \$FS_DIR/sys
        mount -o bind / \$FS_DIR/host-rootfs
        # Internal Storage
        mount -o bind /sdcard \$FS_DIR/sdcard
        # External Storage Detection
        for ext in /storage/*; do
            if [[ \"\\\$ext\" =~ /[0-9A-Z]{4}-[0-9A-Z]{4} ]]; then
                mkdir -p \"\$FS_DIR/storage/\\\$(basename \"\\\$ext\")\"
                mount -o bind \"\\\$ext\" \"\$FS_DIR/storage/\\\$(basename \"\\\$ext\")\"
            fi
        done
    "
}

# Unmount Function
do_unmount() {
    su -c "
        umount -l \$FS_DIR/dev/pts 2>/dev/null
        umount -l \$FS_DIR/dev 2>/dev/null
        umount -l \$FS_DIR/proc 2>/dev/null
        umount -l \$FS_DIR/sys 2>/dev/null
        umount -l \$FS_DIR/host-rootfs 2>/dev/null
        umount -l \$FS_DIR/sdcard 2>/dev/null
        for m in \$FS_DIR/storage/*; do umount -l \"\\\$m\" 2>/dev/null; done
    "
}

trap do_unmount EXIT
do_mount

# Check for tmux
GUEST_TMUX="/usr/bin/tmux"
su -c "test -x \$FS_DIR/usr/bin/tmux" || GUEST_TMUX="/bin/tmux"

if su -c "test -x \$FS_DIR\$GUEST_TMUX"; then
    LAUNCH_CMD="\$GUEST_TMUX new-session -A -s wikilow \$INT_SHELL --login"
else
    LAUNCH_CMD="\$INT_SHELL --login"
fi

if [ "\$L_USER" = "root" ]; then
    su -c "chroot \$FS_DIR /usr/bin/env -i HOME=\$L_HOME TERM=\$TERM USER=\$L_USER LANG=C.UTF-8 \$LAUNCH_CMD"
else
    su -c "chroot \$FS_DIR /usr/bin/env -i HOME=\$L_HOME TERM=\$TERM USER=\$L_USER LANG=C.UTF-8 su - \$L_USER -c \"\$LAUNCH_CMD\""
fi
EOF
else
    LAUNCHER_NAME="${SELECTED}.sh"
    cat > "$LAUNCHER_NAME" << EOF
#!/data/data/com.termux/files/usr/bin/bash
# Proot Launcher for $SELECTED
FS_DIR="$FS_DIR"
L_USER="$L_USER"
L_HOME="$L_HOME"
INT_SHELL="$INT_SHELL"

unset LD_PRELOAD
# Binds
MOCK=""
[ -d "\$FS_DIR/etc/wikilow-mock" ] && MOCK="-b \$FS_DIR/etc/wikilow-mock/cpuinfo:/proc/cpuinfo -b \$FS_DIR/etc/wikilow-mock/meminfo:/proc/meminfo"

# Storage Binds
STORAGE="-b /sdcard -b /storage -b /mnt -b /:/host-rootfs"

# Check for tmux
GUEST_TMUX="/usr/bin/tmux"
[ ! -x "\$FS_DIR/usr/bin/tmux" ] && GUEST_TMUX="/bin/tmux"

if [ -x "\$FS_DIR\$GUEST_TMUX" ]; then
    CMD="\$GUEST_TMUX new-session -A -s wikilow \$INT_SHELL --login"
else
    CMD="\$INT_SHELL --login"
fi

# Check for env binary
GUEST_ENV="/usr/bin/env"
[ ! -x "\$FS_DIR/usr/bin/env" ] && GUEST_ENV="/bin/env"

if [ -x "\$FS_DIR\$GUEST_ENV" ]; then
    LAUNCH_CMD="\$GUEST_ENV -i HOME=\$L_HOME PATH=/usr/local/sbin:/usr/local/bin:/bin:/usr/bin:/sbin:/usr/sbin:/usr/games:/usr/local/games TERM=\$TERM USER=\$L_USER LANG=C.UTF-8"
else
    LAUNCH_CMD=""
fi

command="proot --link2symlink -0 -r \$FS_DIR \$MOCK \$STORAGE -b /dev -b /proc -b /sys -b /data/data/com.termux -w \$L_HOME \$LAUNCH_CMD \$CMD"
if [ -z "\$1" ]; then exec \$command; else \$command -c "\$@"; fi
EOF
fi

chmod +x "$LAUNCHER_NAME"
command -v termux-fix-shebang >/dev/null && termux-fix-shebang "$LAUNCHER_NAME"
log_info "Done. Run ./$LAUNCHER_NAME"
