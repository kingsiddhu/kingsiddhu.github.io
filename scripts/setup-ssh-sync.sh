#!/usr/bin/env bash
set -euo pipefail

INSTALL_VERSION="1.2.0"
GITHUB_USER="kingsiddhu"
SYNC_INTERVAL=15

TARGET_USER="${SUDO_USER:-$(id -un)}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"

SSH_DIR="$TARGET_HOME/.ssh"
VERSION_FILE="$SSH_DIR/.github-sync-version"
SCRIPT_DIR="$TARGET_HOME/.local/bin"
SYNC_SCRIPT="$SCRIPT_DIR/sync-ssh-keys"
CONFIG="/etc/ssh/sshd_config.d/00-github-keys.conf"

#if [[ "$TARGET_USER" == "root" ]]; then
#    echo "Run this script as your regular user using sudo."
#    exit 1
#fi

if [[ "$EUID" -ne 0 ]]; then
    echo "Please run this script with sudo."
    exit 1
fi
# Detect installed services
if command -v apt-get >/dev/null; then
    CRON_SERVICE="cron"
    SSH_SERVICE="ssh"
elif command -v pacman >/dev/null; then
    CRON_SERVICE="cronie"
    SSH_SERVICE="sshd"
elif command -v dnf >/dev/null; then
    CRON_SERVICE="crond"
    SSH_SERVICE="sshd"
else
    echo "Unsupported distribution."
    exit 1
fi

SSHD="$(command -v sshd || true)"
SSHD="${SSHD:-/usr/sbin/sshd}"

EXPECTED_CRON="*/$SYNC_INTERVAL * * * * \"$SYNC_SCRIPT\" >> \"$SSH_DIR/github-sync.log\" 2>&1 # github-ssh-sync"

installation_healthy() {
    [[ -x "$SYNC_SCRIPT" ]] || return 1
    [[ -f "$CONFIG" ]] || return 1
    [[ -f "$SSH_DIR/github_keys" ]] || return 1
    [[ -f "$VERSION_FILE" ]] || return 1
    [[ -x "$SSHD" ]] || return 1

    [[ "$(cat "$VERSION_FILE")" == "$INSTALL_VERSION" ]] \
        || return 1

    systemctl is-active --quiet "$CRON_SERVICE" \
        || return 1

    systemctl is-enabled --quiet "$CRON_SERVICE" \
        || return 1

    systemctl is-active --quiet "$SSH_SERVICE" \
        || return 1

    "$SSHD" -t || return 1

    "$SSHD" -T \
        -C "user=$TARGET_USER,host=localhost,addr=127.0.0.1" \
        | grep -i 'authorizedkeysfile.*\.ssh/github_keys' \
        >/dev/null || return 1

    crontab -u "$TARGET_USER" -l 2>/dev/null \
        | grep -Fx "$EXPECTED_CRON" \
        >/dev/null || return 1

    return 0
}


if [[ "${1:-}" != "--force" ]]; then
    if installation_healthy; then
        echo "SSH key synchronization is already installed."
        echo "Version: $INSTALL_VERSION"
        echo "User: $TARGET_USER"
        echo "All health checks passed."
        echo "No changes made."
        exit 0
    fi
fi

echo "Installing, repairing or upgrading SSH synchronization..."

# Install dependencies
echo "[1/6] Installing dependencies..."

if command -v apt-get >/dev/null; then
    apt-get update
    apt-get install -y curl cron openssh-server
    CRON_SERVICE="cron"
    SSH_SERVICE="ssh"
elif command -v pacman >/dev/null; then
    pacman -S --needed --noconfirm curl cronie openssh
    CRON_SERVICE="cronie"
    SSH_SERVICE="sshd"
elif command -v dnf >/dev/null; then
    dnf install -y curl cronie openssh-server
    CRON_SERVICE="crond"
    SSH_SERVICE="sshd"
else
    echo "Unsupported distribution."
    exit 1
fi

# Create directories
echo "[2/6] Preparing directories..."

sudo -u "$TARGET_USER" mkdir -p "$SSH_DIR" "$SCRIPT_DIR"
sudo -u "$TARGET_USER" chmod 700 "$SSH_DIR"
sudo -u "$TARGET_USER" touch "$SSH_DIR/authorized_keys"
sudo -u "$TARGET_USER" chmod 600 "$SSH_DIR/authorized_keys"

# Create synchronization script
echo "[3/6] Creating synchronization script..."

cat > "$SYNC_SCRIPT" <<EOF
#!/usr/bin/env bash
set -euo pipefail
umask 077

DEST="\$HOME/.ssh/github_keys"
TMP=\$(mktemp "\$HOME/.ssh/github_keys.XXXXXX")

trap 'rm -f "\$TMP"' EXIT

curl -fsSL --max-time 30 --retry 2 \
    https://github.com/${GITHUB_USER}.keys \
    -o "\$TMP"

if [[ -s "\$TMP" ]]; then
    ssh-keygen -lf "\$TMP" >/dev/null
fi

chmod 600 "\$TMP"
mv -f "\$TMP" "\$DEST"

echo "GitHub SSH keys synchronized: \$(date -Is)"
EOF

chown "$TARGET_USER:$(id -gn "$TARGET_USER")" "$SYNC_SCRIPT"
chmod 700 "$SYNC_SCRIPT"

# Initial synchronization
echo "[4/6] Downloading GitHub public keys..."

sudo -u "$TARGET_USER" -H "$SYNC_SCRIPT"

if [[ ! -s "$SSH_DIR/github_keys" ]]; then
    echo "No GitHub public keys found. Aborting setup."
    exit 1
fi

# Configure SSH
echo "[5/6] Configuring SSH..."

mkdir -p /etc/ssh/sshd_config.d

BACKUP=$(mktemp)
HAD_CONFIG=0

if [[ -f "$CONFIG" ]]; then
    cp -p "$CONFIG" "$BACKUP"
    HAD_CONFIG=1
fi

cat > "$CONFIG" <<EOF
Match User $TARGET_USER
    AuthorizedKeysFile .ssh/authorized_keys .ssh/github_keys
Match all
EOF

SSHD="$(command -v sshd || true)"
SSHD="${SSHD:-/usr/sbin/sshd}"

VALIDATION_ERROR=""

if ! VALIDATION_OUTPUT=$("$SSHD" -t 2>&1); then
    VALIDATION_ERROR="SSH syntax validation failed: $VALIDATION_OUTPUT"

elif ! EFFECTIVE_CONFIG=$("$SSHD" -T \
    -C "user=$TARGET_USER,host=localhost,addr=127.0.0.1" 2>&1); then
    VALIDATION_ERROR="Cannot read effective SSH configuration: $EFFECTIVE_CONFIG"

elif ! grep -Ei '^authorizedkeysfile[[:space:]].*\.ssh/github_keys([[:space:]]|$)' \
    <<< "$EFFECTIVE_CONFIG" >/dev/null; then
    VALIDATION_ERROR="GitHub key file is not active."
    echo "$EFFECTIVE_CONFIG" | grep -i authorizedkeysfile
fi

if [[ -n "$VALIDATION_ERROR" ]]; then
    echo "$VALIDATION_ERROR"
    echo "Restoring previous SSH configuration..."

    if [[ "$HAD_CONFIG" -eq 1 ]]; then
        cp -p "$BACKUP" "$CONFIG"
    else
        rm -f "$CONFIG"
    fi

    rm -f "$BACKUP"
    exit 1
fi

if ! systemctl reload "$SSH_SERVICE"; then
    if [[ "$HAD_CONFIG" -eq 1 ]]; then
        cp -p "$BACKUP" "$CONFIG"
    else
        rm -f "$CONFIG"
    fi

    rm -f "$BACKUP"
    echo "SSH reload failed. Configuration restored."
    exit 1
fi

VALIDATION_ERROR=""

if ! VALIDATION_OUTPUT=$("$SSHD" -t 2>&1); then
    VALIDATION_ERROR="SSH syntax validation failed: $VALIDATION_OUTPUT"

elif ! EFFECTIVE_CONFIG=$("$SSHD" -T \
    -C "user=$TARGET_USER,host=localhost,addr=127.0.0.1" 2>&1); then
    VALIDATION_ERROR="Cannot read effective SSH configuration: $EFFECTIVE_CONFIG"

elif ! grep -Ei '^authorizedkeysfile[[:space:]].*\.ssh/github_keys([[:space:]]|$)' \
    <<< "$EFFECTIVE_CONFIG" >/dev/null; then
    VALIDATION_ERROR="GitHub key file is not active."
    echo "$EFFECTIVE_CONFIG" | grep -i authorizedkeysfile
fi

if [[ -n "$VALIDATION_ERROR" ]]; then
    echo "$VALIDATION_ERROR"
    echo "Restoring previous SSH configuration..."

    if [[ "$HAD_CONFIG" -eq 1 ]]; then
        cp -p "$BACKUP" "$CONFIG"
    else
        rm -f "$CONFIG"
    fi

    rm -f "$BACKUP"
    exit 1
fi
rm -f "$BACKUP"

# Configure cron
echo "[6/6] Configuring automatic synchronization..."

(
    crontab -u "$TARGET_USER" -l 2>/dev/null \
        | grep -vF '# github-ssh-sync' || true

    echo "*/$SYNC_INTERVAL * * * * \"$SYNC_SCRIPT\" >> \"$SSH_DIR/github-sync.log\" 2>&1 # github-ssh-sync"
) | crontab -u "$TARGET_USER" -

systemctl enable --now "$CRON_SERVICE"

echo
echo "========================================"
echo " SSH KEY SYNCHRONIZATION CONFIGURED"
echo "========================================"
echo " User:       $TARGET_USER"
echo " GitHub:     $GITHUB_USER"
echo " Interval:   $SYNC_INTERVAL minutes"
echo " Key file:   $SSH_DIR/github_keys"
echo " Log file:   $SSH_DIR/github-sync.log"
echo "========================================"


printf '%s\n' "$INSTALL_VERSION" > "$VERSION_FILE"
chown "$TARGET_USER:$(id -gn "$TARGET_USER")" "$VERSION_FILE"
chmod 600 "$VERSION_FILE"


