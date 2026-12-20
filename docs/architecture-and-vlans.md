# Proxmox VE Hybrid Virtualization, VLANs & Hardening Guide

This guide details how **`PVE-LAB-01`** cleanly separates production infrastructure workloads from non-production security validation using **802.1Q VLAN-aware Linux bridges**, layered **Proxmox VE firewall rules**, **ZFS snapshot discipline**, and encrypted **3-2-1 backups**.

---

## 1. Linux Bridge & 802.1Q VLAN Architecture

All inter-VLAN routing terminates exclusively on **`FW-HQ-01`** (default-deny between zones). The hypervisor never acts as an uninspected router between production and lab networks.

| Bridge | VLAN Mode | VLAN ID | Subnet | Zone | Example Hosts / VMs | Routing Rule |
| :--- | :--- | :---: | :--- | :--- | :--- | :--- |
| `vmbr0` | VLAN-Aware Trunk | `20` | `10.20.0.0/24` | DMZ | `RDGW-01` (`10.20.0.10`) | Isolated DMZ; HTTPS 443 in, RDP 3389 to `10.30.0.10` only |
| `vmbr0` | VLAN-Aware Trunk | `30` | `10.30.0.0/24` | Servers | `SRV-WIN-01` (`10.30.0.10`), `SRV-LNX-02` (`10.30.0.20`) | No direct internet ingress; direct RDP blocked from LAN/VPN |
| `vmbr0` | VLAN-Aware Trunk | `50` | `10.50.0.0/24` | AD / Proxmox Core | `DC-01` (`10.50.0.10`) | Tier-0 identity segment; strict outbound egress |
| `vmbr1` | Host-Isolated Lab Bridge | `40` | `10.40.0.0/24` | Lab | `PVE-LAB-01` (`10.40.0.10`), test DCs, patch/EDR VMs | Blocked from initiating connections to `10.10/20/30/50.0.0/24` |

> Corporate LAN (`10.10.0.0/24`) and Remote Access VPN (`10.99.0.0/24`) traverse `FW-HQ-01` to reach authorized services only.

---

## 2. Management Plane Hardening Checklist

1. **Zero Public Exposure:** Proxmox Web UI (`TCP 8006`), SSH (`TCP 22`), SPICE proxy (`TCP 3128`), and RPC (`TCP 111`) are strictly unreachable from WAN (`203.0.113.10`) and corporate user workstations (`10.10.0.0/24`).
2. **VPN + MFA Required:** Admin access requires MFA-authenticated VPN (`10.99.0.0/24`) plus dedicated non-root Proxmox RBAC accounts with **TOTP / WebAuthn 2FA** enforced.
3. **SSH Hardening:**
   - Key-based authentication only (`PasswordAuthentication no`).
   - Disable direct root password login (`PermitRootLogin prohibit-password` or `no` with sudo admin account).
   - Forward `/var/log/auth.log` and Proxmox journal events to `SRV-LNX-02` (`10.30.0.20`).
4. **TLS Certificate Hygiene:** Replace self-signed node certificates with an internal/trusted CA certificate covering `pve-lab-01.corp.example.com`; alert when expiration drops below **30 days** (`scripts/check-pve-hardening.sh`).
5. **Subscription / Patch Hygiene:** Apply tested Proxmox security updates regularly (stage inside test VM/lab maintenance window first) and verify kernel reboot plans.

---

## 3. Layered Proxmox Firewall Policy

Proxmox VE evaluates firewall rules at three tiers — enable all three explicitly (`enable: 1`):

| Tier | Config Location | Default Policy | Key Rules |
| :--- | :--- | :--- | :--- |
| **Datacenter** | `/etc/pve/firewall/cluster.fw` | Inbound: `DROP`, Outbound: `ACCEPT` | Enable cluster firewall; define IP sets (`admin_vpn = 10.99.0.0/24`, `syslog_target = 10.30.0.20`) |
| **Node (`PVE-LAB-01`)** | `/etc/pve/local/host.fw` | Inbound: `DROP` | Allow `TCP 8006` and `TCP 22` **only** from `10.99.0.0/24` (and approved jump host); log dropped packets |
| **Guest (VM / LXC)** | `/etc/pve/firewall/<VMID>.fw` | Per-VM least privilege | Block lateral east-west ports on lab VMs; enforce explicit port allowlist for `RDGW-01` & `DC-01` |

---

## 4. ZFS Storage & Snapshot Hygiene

- **Redundancy First:** Use **ZFS Mirror** or **RAIDZ** across enterprise SSD/NVMe drives (avoid single-disk RAID-0 for Tier-0/1 workloads).
- **Snapshots ≠ Backups:** ZFS snapshots protect against bad GPO edits or failed patches (fast rollback), **NOT** hardware failure or ransomware.
- **Snapshot Discipline:**
  - Always create a named pre-change snapshot before AD/GPO/LAPS tests or OS upgrades (e.g., `pre-patch-YYYYMMDD`).
  - Purge validation snapshots older than **14 days** to prevent pool space exhaustion (`< 80%` ZFS pool capacity target).

---

## 5. 3-2-1 Backup Strategy & Restore Drills

- **3 Copies:** Live VM disk + local encrypted backup store + off-site encrypted sync (`198.51.100.20` remote peer placeholder).
- **2 Media / Targets:** Primary NVMe/SSD ZFS pool + dedicated backup datastore / Proxmox Backup Server (PBS).
- **1 Off-Site / Immutable:** Encrypted replication over IPsec VPN (`<REDACTED_PSK>`) with retention locking / immutability where supported.
- **Quarterly Restore Drill:**
  1. Restore a recent `SRV-WIN-01` or `DC-01` backup **strictly onto isolated `vmbr1` (`10.40.0.0/24`)** — never onto production VLANs while the live VM runs.
  2. Validate boot integrity, AD/SYSVOL health (in isolated forest mode), and application startup.
  3. Record actual restore duration vs target **RTO** and securely destroy the test clone after validation.

---

## Sanitization Disclaimer

> All hostnames, domains (`corp.example.com`), placeholders (`<REDACTED_PSK>`), RFC 1918 subnets (`10.10.0.0/24`–`10.99.0.0/24`), and RFC 5737 IPs (`203.0.113.10`, `198.51.100.20`) are synthetic documentation values.
