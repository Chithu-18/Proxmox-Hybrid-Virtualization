#!/usr/bin/env bash
# ==============================================================================
# Read-only Proxmox VE host hardening audit script.
#
# Performs non-destructive checks for:
#   1. SSH daemon hardening (PermitRootLogin, PasswordAuthentication)
#   2. Proxmox firewall configuration (/etc/pve/firewall/cluster.fw, host.fw)
#   3. VLAN-aware Linux bridge configuration (/etc/network/interfaces)
#   4. Web UI (pveproxy) TLS certificate expiration (30-day threshold)
#   5. Exposed listening ports (8006, 22, 3128, 111)
#   6. Scheduled backup job definitions (/etc/pve/jobs.cfg or vzdump.cron)
#
# Safety: Strictly read-only — makes NO system, firewall, or config changes.
# Author: Chithu-18 | License: MIT
# ==============================================================================

set -u

WARN_DAYS="${1:-30}"
PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0
INFO_COUNT=0

print_row() {
    local category="$1"
    local check="$2"
    local status="$3"
    local detail="$4"
    printf "%-14s | %-28s | %-6s | %s\n" "$category" "$check" "$status" "$detail"
    case "$status" in
        PASS) PASS_COUNT=$((PASS_COUNT + 1)) ;;
        WARN) WARN_COUNT=$((WARN_COUNT + 1)) ;;
        FAIL) FAIL_COUNT=$((FAIL_COUNT + 1)) ;;
        INFO) INFO_COUNT=$((INFO_COUNT + 1)) ;;
    esac
}

echo
echo "=== Proxmox VE Read-Only Hardening Audit: $(hostname 2>/dev/null || echo 'unknown-host') ==="
printf "%-14s | %-28s | %-6s | %s\n" "CATEGORY" "CHECK" "STATUS" "DETAILS"
printf -- "---------------+------------------------------+--------+---------------------------------------------\n"

# 1. SSH Hardening
get_sshd_setting() {
    local key="$1"
    local files="/etc/ssh/sshd_config"
    if [[ -d /etc/ssh/sshd_config.d ]]; then
        for f in /etc/ssh/sshd_config.d/*.conf; do
            [[ -r "$f" ]] && files="$files $f"
        done
    fi
    # shellcheck disable=SC2086
    grep -ihsE "^[[:space:]]*${key}[[:space:]]+" $files 2>/dev/null | tail -n 1 | awk '{print tolower($2)}'
}

if [[ -r /etc/ssh/sshd_config ]]; then
    root_login="$(get_sshd_setting PermitRootLogin)"
    if [[ "$root_login" == "no" || "$root_login" == "prohibit-password" ]]; then
        print_row "SSH" "PermitRootLogin" "PASS" "Configured as '${root_login}'"
    elif [[ -z "$root_login" ]]; then
        print_row "SSH" "PermitRootLogin" "WARN" "Not explicitly set (verify distro default)"
    else
        print_row "SSH" "PermitRootLogin" "FAIL" "Configured as '${root_login}' (recommend 'no' or 'prohibit-password')"
    fi

    pwd_auth="$(get_sshd_setting PasswordAuthentication)"
    if [[ "$pwd_auth" == "no" ]]; then
        print_row "SSH" "PasswordAuthentication" "PASS" "Disabled (key-based SSH enforced)"
    elif [[ -z "$pwd_auth" ]]; then
        print_row "SSH" "PasswordAuthentication" "WARN" "Not explicitly set (recommend 'no')"
    else
        print_row "SSH" "PasswordAuthentication" "FAIL" "Enabled ('${pwd_auth}'); enforce SSH keys"
    fi
else
    print_row "SSH" "sshd_config" "INFO" "/etc/ssh/sshd_config not readable or absent"
fi

# 2. Proxmox Firewall Files
if [[ -d /etc/pve ]]; then
    if [[ -r /etc/pve/firewall/cluster.fw ]] && grep -qiE '^enable:[[:space:]]*1' /etc/pve/firewall/cluster.fw; then
        print_row "PVE-Firewall" "Datacenter cluster.fw" "PASS" "Cluster firewall explicitly enabled"
    else
        print_row "PVE-Firewall" "Datacenter cluster.fw" "FAIL" "Missing or enable != 1 in /etc/pve/firewall/cluster.fw"
    fi

    if [[ -r /etc/pve/local/host.fw ]] && grep -qiE '^enable:[[:space:]]*1' /etc/pve/local/host.fw; then
        print_row "PVE-Firewall" "Node host.fw" "PASS" "Node-level firewall explicitly enabled"
    else
        print_row "PVE-Firewall" "Node host.fw" "WARN" "Missing or enable != 1 in /etc/pve/local/host.fw"
    fi
else
    print_row "PVE-Firewall" "Cluster / Host Firewall" "INFO" "Non-Proxmox host (/etc/pve absent); skipped"
fi

# 3. VLAN-Aware Bridge Config
if [[ -r /etc/network/interfaces ]]; then
    if grep -qiE 'bridge-vlan-aware[[:space:]]+yes' /etc/network/interfaces; then
        print_row "Networking" "VLAN-Aware Linux Bridge" "PASS" "bridge-vlan-aware yes detected"
    else
        print_row "Networking" "VLAN-Aware Linux Bridge" "INFO" "No bridge-vlan-aware directive found (verify segmentation)"
    fi
else
    print_row "Networking" "/etc/network/interfaces" "INFO" "File absent or unreadable"
fi

# 4. Web UI TLS Certificate Expiration
cert_path=""
for candidate in /etc/pve/local/pveproxy-ssl.pem /etc/pve/local/pve-ssl.pem; do
    if [[ -r "$candidate" ]]; then
        cert_path="$candidate"
        break
    fi
done

if [[ -n "$cert_path" ]] && command -v openssl >/dev/null 2>&1; then
    end_date="$(openssl x509 -enddate -noout -in "$cert_path" 2>/dev/null | cut -d= -f2)"
    if [[ -n "$end_date" ]]; then
        end_epoch="$(date -d "$end_date" +%s 2>/dev/null || echo 0)"
        now_epoch="$(date +%s)"
        days_left=$(( (end_epoch - now_epoch) / 86400 ))
        if (( days_left < 0 )); then
            print_row "TLS-Cert" "pveproxy Certificate" "FAIL" "EXPIRED (${days_left}d) — ${cert_path}"
        elif (( days_left <= WARN_DAYS )); then
            print_row "TLS-Cert" "pveproxy Certificate" "WARN" "Expires in ${days_left} day(s) (threshold ${WARN_DAYS}d)"
        else
            print_row "TLS-Cert" "pveproxy Certificate" "PASS" "Valid for ${days_left} day(s) — ${cert_path}"
        fi
    else
        print_row "TLS-Cert" "pveproxy Certificate" "WARN" "Unable to parse end date from ${cert_path}"
    fi
else
    print_row "TLS-Cert" "pveproxy Certificate" "INFO" "No Proxmox TLS certificate present on this host"
fi

# 5. Listening Management Ports
if command -v ss >/dev/null 2>&1; then
    for port in 8006 22 3128 111; do
        listeners="$(ss -tln 2>/dev/null | awk -v p=":${port}$" '$4 ~ p {print $4}' | tr '\n' ' ' | sed 's/ $//')"
        if [[ -n "$listeners" ]]; then
            print_row "Ports" "TCP Port ${port}" "INFO" "Listening on: ${listeners} (restrict via FW-HQ-01 to 10.99.0.0/24)"
        else
            print_row "Ports" "TCP Port ${port}" "PASS" "Not listening"
        fi
    done
else
    print_row "Ports" "ss utility" "INFO" "'ss' command unavailable; port check skipped"
fi

# 6. Backup Schedule Definitions
if [[ -r /etc/pve/jobs.cfg ]] && grep -qE '^vzdump:' /etc/pve/jobs.cfg; then
    job_count="$(grep -cE '^vzdump:' /etc/pve/jobs.cfg)"
    print_row "Backups" "PVE Backup Jobs" "PASS" "${job_count} vzdump job(s) defined in jobs.cfg"
elif [[ -r /etc/pve/vzdump.cron ]] && grep -q 'vzdump' /etc/pve/vzdump.cron; then
    print_row "Backups" "Legacy vzdump.cron" "PASS" "Scheduled backup entry found in vzdump.cron"
elif [[ -d /etc/pve ]]; then
    print_row "Backups" "PVE Backup Jobs" "FAIL" "No scheduled vzdump jobs found in /etc/pve/jobs.cfg"
else
    print_row "Backups" "PVE Backup Jobs" "INFO" "Non-Proxmox host (/etc/pve absent); skipped"
fi

echo "--------------------------------------------------------------------------------------------"
echo "Summary -> PASS: ${PASS_COUNT} | WARN: ${WARN_COUNT} | FAIL: ${FAIL_COUNT} | INFO: ${INFO_COUNT}"
echo "Note: Read-only audit complete. Zero system modifications performed."
echo
