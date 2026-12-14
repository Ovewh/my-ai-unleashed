#!/usr/bin/env bash
# Back up and restore the KI development VM home directory over SSH using rsync.
# Runs on your laptop, using the same hardened SSH settings as startKIVM.sh.
#
# Usage: ./backupKIVM.sh [OPTIONS]
#   (default)         Back up VM $HOME into ~/kivm_backup/current/ (additive, no --delete;
#                     overwritten files are preserved in ~/kivm_backup/_replaced/<timestamp>/)
#   --restore         Restore ~/kivm_backup/current/ onto the VM (asks for confirmation)
#   -n, --dry-run     Preview changes without modifying any files (works with backup or --restore)
#   --inspect         List top-level VM home entries and whether they are included or excluded
#   --dest DIR        Override backup root directory (default: ~/kivm_backup or $KI_BACKUP_DIR)
#   --filters FILE    Override rsync filter file (default: ./backup-filters.rsync)
#   --yes             Skip confirmation prompt for --restore
#   -h, --help        Show this help
#
# Env overrides: KI_BACKUP_DIR, KI_BACKUP_FILTERS, KI_VM_USER
set -euo pipefail
shopt -s nullglob

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
KEY="$HOME/.ssh/ostack_vm_ki"
DEV_DAT="$HOME/.config/ki_utvikling_ip.dat"
DEFAULT_FILTERS="$SCRIPT_DIR/backup-filters.rsync"
USER_FILTERS="$HOME/.config/ki_backup_filters.rsync"

BACKUP_DIR="${KI_BACKUP_DIR:-$HOME/kivm_backup}"
FILTERS_FILE="${KI_BACKUP_FILTERS:-$DEFAULT_FILTERS}"
VM_USER="${KI_VM_USER:-$USER}"

MODE="backup"
DRY_RUN=false
ASSUME_YES=false

while (( $# > 0 )); do
    case "$1" in
        --restore) MODE="restore" ;;
        --inspect) MODE="inspect" ;;
        -n|--dry-run) DRY_RUN=true ;;
        --yes) ASSUME_YES=true ;;
        --dest)
            (( $# >= 2 )) || { echo "Missing argument for --dest" >&2; exit 2; }
            BACKUP_DIR="$2"
            shift
            ;;
        --filters)
            (( $# >= 2 )) || { echo "Missing argument for --filters" >&2; exit 2; }
            FILTERS_FILE="$2"
            shift
            ;;
        -h|--help)
            sed -n '2,16p' "$0"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
    shift
done

info() { printf '>>> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Output from the VM is untrusted: drop control characters except tab and newline.
sanitize() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }

port_open() {
    timeout 5 bash -c ">/dev/tcp/$1/$2" 2>/dev/null
}

# Same hardened SSH options as startKIVM.sh: the VM must never be able to act on this machine.
SSH_SAFE_OPTS=(-F /dev/null -a -x -o ForwardAgent=no -o ForwardX11=no -o ForwardX11Trusted=no -o PermitLocalCommand=no
  -o ControlMaster=no -o ControlPath=none -o UpdateHostKeys=no -o StrictHostKeyChecking=yes)
KEY_OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o ConnectTimeout=10)
DEV_OPTS=("${SSH_SAFE_OPTS[@]}" "${KEY_OPTS[@]}" -o HostKeyAlgorithms=ssh-ed25519)

dev() { ssh -n "${DEV_OPTS[@]}" "$VM_USER@$VM_KI_IP" "$@"; }

load_vm_ip() {
    [[ -f "$DEV_DAT" ]] || die "$DEV_DAT not found. Run ./startKIVM.sh first to connect to your VM"
    # shellcheck source=/dev/null
    source "$DEV_DAT"
    if [[ ! "${VM_KI_IP:-}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
        die "VM_KI_IP in $DEV_DAT is not a valid IPv4 address"
    fi
}

check_local_prereqs() {
    command -v rsync >/dev/null || die "rsync is not installed locally (sudo apt install rsync)"
    command -v ssh >/dev/null || die "ssh is not installed locally"
    [[ -f "$KEY" ]] || die "SSH key $KEY not found"
    if [[ "$MODE" != "restore" ]]; then
        [[ -f "$FILTERS_FILE" ]] || die "Filter file not found: $FILTERS_FILE"
    fi
}

ensure_key_loaded() {
    local fp=""
    if [[ -f "$KEY.pub" ]]; then
        fp=$(ssh-keygen -lf "$KEY.pub" | awk '{print $2}')
    fi
    if [[ -n "$fp" ]] && ssh-add -l 2>/dev/null | grep -qF "$fp"; then
        return 0
    fi
    ssh-add "$KEY" || warn "Could not add key to ssh-agent; you may be asked for the passphrase repeatedly"
}

check_vm_ready() {
    if ! port_open "$VM_KI_IP" 22; then
        die "Cannot reach $VM_KI_IP:22. Are you on MET VPN and is the VM running? Run ./startKIVM.sh if the VM was recreated"
    fi
    if ! ssh-keygen -F "$VM_KI_IP" >/dev/null 2>&1; then
        die "Host key of $VM_KI_IP is not in ~/.ssh/known_hosts. Run ./startKIVM.sh first to verify its fingerprint"
    fi
    local shell_out
    shell_out=$(dev 'printf "KIVM_SHELL_OK\n"' 2>&1) || true
    if ! grep -Fxq 'KIVM_SHELL_OK' <<<"$shell_out"; then
        die "Could not open a normal shell on $VM_KI_IP (VM may still need first-login setup). Run ./startKIVM.sh first"
    fi
    if ! dev 'command -v rsync >/dev/null 2>&1'; then
        die "rsync is not installed on the VM. Install it on the VM with: sudo apt install -y rsync"
    fi
}

build_ssh_cmd() {
    local word ssh_words
    ssh_words=(ssh "${DEV_OPTS[@]}" -o ServerAliveInterval=15 -o ServerAliveCountMax=3)
    for word in "${ssh_words[@]}"; do
        if [[ "$word" =~ [[:space:]] ]]; then
            die "SSH option '$word' contains whitespace, which rsync -e cannot safely split"
        fi
    done
    SSH_CMD="${ssh_words[*]}"
}

validate_backup_dir() {
    local resolved_dest resolved_home
    [[ -n "$BACKUP_DIR" ]] || die "Backup directory cannot be empty"
    [[ ! -L "$BACKUP_DIR" ]] || die "Backup directory $BACKUP_DIR must not be a symlink"
    resolved_dest=$(realpath -m "$BACKUP_DIR")
    resolved_home=$(realpath -m "$HOME")
    if [[ "$resolved_dest" == "/" || "$resolved_dest" == "$resolved_home" ]]; then
        die "Refusing to use $resolved_dest as backup directory (VM content must stay isolated from \$HOME)"
    fi
    BACKUP_DIR="$resolved_dest"
    CURRENT_DIR="$BACKUP_DIR/current"
    REPLACED_ROOT="$BACKUP_DIR/_replaced"
}

build_filter_opts() {
    FILTER_OPTS=()
    if [[ -f "$USER_FILTERS" ]]; then
        info "Applying personal filter overrides from $USER_FILTERS"
        FILTER_OPTS+=(--filter="merge $USER_FILTERS")
    fi
    FILTER_OPTS+=(--filter="merge $FILTERS_FILE")
}

run_rsync_checked() {
    local rc=0
    rsync "$@" || rc=$?
    if (( rc == 0 )); then
        return 0
    elif (( rc == 24 )); then
        warn "Some temporary source files vanished during transfer (rsync exit 24); backup otherwise completed"
        return 0
    else
        die "rsync failed with exit code $rc"
    fi
}

do_backup() {
    local timestamp replaced_dir dry_opts=()
    validate_backup_dir
    build_filter_opts

    timestamp=$(date +%Y-%m-%d_%H%M%S)
    replaced_dir="$REPLACED_ROOT/$timestamp"

    if $DRY_RUN; then
        dry_opts=(--dry-run)
        info "DRY RUN: previewing backup from $VM_USER@$VM_KI_IP:~/ -> $CURRENT_DIR/"
    else
        (
            umask 077
            mkdir -p "$BACKUP_DIR" "$CURRENT_DIR" "$REPLACED_ROOT"
            chmod 700 "$BACKUP_DIR" "$CURRENT_DIR" "$REPLACED_ROOT"
        )
        info "Backing up $VM_USER@$VM_KI_IP:~/ -> $CURRENT_DIR/"
        info "Overwritten files (if any) will be saved to $replaced_dir/"
    fi

    # Untrusted-VM safety:
    # - --safe-links: ignore symlinks pointing outside the VM home tree
    # - --no-devices --no-specials: ignore device nodes and FIFOs/sockets
    # - --chmod=ugo-s: strip setuid/setgid bits on transferred files
    # - No --delete: accumulates files & conversations continuously across weekly VM wipes
    run_rsync_checked \
        -rlptz \
        --protect-args \
        --safe-links \
        --no-devices --no-specials \
        --chmod=ugo-s \
        --backup --backup-dir="$replaced_dir" \
        --human-readable \
        --itemize-changes \
        --stats \
        "${dry_opts[@]}" \
        "${FILTER_OPTS[@]}" \
        -e "$SSH_CMD" \
        "$VM_USER@$VM_KI_IP:./" \
        "$CURRENT_DIR/"

    if ! $DRY_RUN; then
        if [[ -d "$replaced_dir" ]]; then
            info "Previous versions of overwritten files were saved in: $replaced_dir"
        fi
        info "Backup complete: $CURRENT_DIR"
    fi
}

do_restore() {
    local answer dry_opts=()
    validate_backup_dir

    [[ -d "$CURRENT_DIR" && ! -L "$CURRENT_DIR" ]] || die "No backup found at $CURRENT_DIR"
    if [[ -z "$(ls -A "$CURRENT_DIR")" ]]; then
        die "Backup directory $CURRENT_DIR is empty; nothing to restore"
    fi

    if ! dev 'test -f ~/.setup_done'; then
        warn "VM does not have ~/.setup_done (provisioning via main.sh may not be finished)"
        if ! $DRY_RUN && ! $ASSUME_YES; then
            read -rp "Continue restore anyway? Type 'yes': " answer
            [[ "$answer" == "yes" ]] || die "Restore aborted"
        fi
    fi

    if $DRY_RUN; then
        dry_opts=(--dry-run)
        info "DRY RUN: previewing restore from $CURRENT_DIR/ -> $VM_USER@$VM_KI_IP:~/"
    else
        info "Restore source: $CURRENT_DIR/"
        info "Restore target: $VM_USER@$VM_KI_IP:~/"
        info "VM-managed files (~/.config/ki/, ~/.config/code-server/config.yaml, ~/.setup_done) will NOT be overwritten."
        if ! $ASSUME_YES; then
            [[ -t 0 ]] || die "Run from a terminal or pass --yes to confirm restore"
            read -rp "Proceed with restore onto $VM_KI_IP? Type 'yes': " answer
            [[ "$answer" == "yes" ]] || die "Restore aborted"
        fi
    fi

    # Additive restore (no --delete): leaves main.sh-installed software intact.
    run_rsync_checked \
        -rlptz \
        --protect-args \
        --safe-links \
        --no-devices --no-specials \
        --human-readable \
        --itemize-changes \
        --stats \
        "${dry_opts[@]}" \
        --exclude='/.config/ki/' \
        --exclude='/.config/code-server/config.yaml' \
        --exclude='/.setup_done' \
        --exclude='/.setup_failed' \
        --exclude='/user_setup.log' \
        -e "$SSH_CMD" \
        "$CURRENT_DIR/" \
        "$VM_USER@$VM_KI_IP:./"

    if ! $DRY_RUN; then
        # shellcheck disable=SC2016
        if ! dev 'grep -qxF ". \"\$HOME/.config/ki/env.sh\"" ~/.bashrc 2>/dev/null'; then
            warn "Restored ~/.bashrc does not source ~/.config/ki/env.sh; add '. \"\$HOME/.config/ki/env.sh\"' if PATH/GH_TOKEN are missing"
        fi
        info "Restore complete."
        info "Tip: if code-server is open in your browser, reload the tab (or run 'sudo systemctl restart code-server@\$USER' on the VM) so restored User settings take effect."
    fi
}

do_inspect() {
    local all_entries included_raw entry name
    local -A included_map=()
    local included_list=() excluded_list=()

    build_filter_opts
    info "Inspecting top-level entries on $VM_USER@$VM_KI_IP:~/ using $FILTERS_FILE"

    all_entries=$(dev 'ls -1Ap' | sanitize)
    included_raw=$(rsync --list-only --protect-args "${FILTER_OPTS[@]}" -e "$SSH_CMD" "$VM_USER@$VM_KI_IP:./" | sanitize)

    while IFS= read -r line; do
        # rsync --list-only format: "drwxr-xr-x          4,096 2026/12/14 15:40:00 name"
        name=$(awk '{ $1=$2=$3=$4=""; sub(/^[[:space:]]+/, ""); print }' <<<"$line")
        [[ -z "$name" || "$name" == "." ]] && continue
        # Strip symlink target suffix if present ("link -> target")
        name="${name%% -> *}"
        included_map["$name"]=1
    done <<<"$included_raw"

    while IFS= read -r entry; do
        [[ -z "$entry" ]] && continue
        name="${entry%/}"
        if [[ -n "${included_map[$name]:-}" ]]; then
            included_list+=("$entry")
        else
            excluded_list+=("$entry")
        fi
    done <<<"$all_entries"

    echo
    echo "Included top-level entries (${#included_list[@]}):"
    for entry in "${included_list[@]}"; do
        if [[ "$entry" == ".local/" ]]; then
            printf '  [INCLUDE] %s  (only .local/share/code-server/User/)\n' "$entry"
        elif [[ "$entry" == ".config/" ]]; then
            printf '  [INCLUDE] %s  (excludes ki/, code-server/config.yaml, caches)\n' "$entry"
        else
            printf '  [INCLUDE] %s\n' "$entry"
        fi
    done

    echo
    echo "Excluded top-level entries (${#excluded_list[@]}):"
    for entry in "${excluded_list[@]}"; do
        printf '  [EXCLUDE] %s\n' "$entry"
    done
    echo
    info "To customize rules without editing $FILTERS_FILE, add rules to $USER_FILTERS"
}

main() {
    check_local_prereqs
    load_vm_ip
    ensure_key_loaded
    check_vm_ready
    build_ssh_cmd

    case "$MODE" in
        backup)  do_backup ;;
        restore) do_restore ;;
        inspect) do_inspect ;;
    esac
}

main
