# Proxmox VE Hybrid Virtualization & Isolated Lab Architecture

![Proxmox VE](https://img.shields.io/badge/Proxmox%20VE-8.x%20Hybrid-E57000?style=for-the-badge&logo=proxmox&logoColor=white)
![ZFS](https://img.shields.io/badge/Storage-ZFS%20Snapshots%20%26%20DR-0F172A?style=for-the-badge)
![Networking](https://img.shields.io/badge/Networking-802.1Q%20VLAN--Aware-1E3A8A?style=for-the-badge)
![Bash Audit](https://img.shields.io/badge/Audit-Read--Only%20Bash-1B5E20?style=for-the-badge&logo=gnubash&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-green?style=for-the-badge)

Reference design, **802.1Q VLAN-aware bridge matrix**, backup/DR plan, and read-only host hardening audit script for running a **Proxmox VE (`PVE-LAB-01`)** hybrid virtualization platform that cleanly separates core infrastructure VMs from an **isolated security testing lab (`10.40.0.0/24`)**.

---

## Hybrid Virtualization & VLAN Isolation Diagram

```mermaid
flowchart TB
    subgraph WAN["External & Remote Peers (RFC 5737)"]
        INET["Untrusted Internet<br/>203.0.113.10"]
        DR["Off-Site Backup / Remote Peer<br/>198.51.100.20 (Encrypted Sync)"]
    end

    subgraph EDGE["Perimeter Security"]
        FW["FW-HQ-01<br/>NGFW • Inter-VLAN ACLs<br/>No WAN Access to TCP 8006 / 22"]
    end

    subgraph MGMT_ACCESS["Authorized Admin Access"]
        VPN["Remote Admin VPN<br/>10.99.0.0/24 (MFA Required)"]
        LAN["Corporate LAN<br/>10.10.0.0/24 (No Direct PVE Mgmt)"]
    end

    subgraph PVE["Hypervisor Node: PVE-LAB-01 (10.40.0.10 / Lab Mgmt)"]
        direction TB
        subgraph VMBR0["vmbr0 — VLAN-Aware Production Trunk"]
            DC["VM 101: DC-01<br/>10.50.0.10 (VLAN 50 • AD/DNS)"]
            WIN["VM 102: SRV-WIN-01<br/>10.30.0.10 (VLAN 30 • Windows App)"]
            LNX["VM 103: SRV-LNX-02<br/>10.30.0.20 (VLAN 30 • Syslog/SIEM)"]
            RDGW["VM 104: RDGW-01<br/>10.20.0.10 (VLAN 20 • DMZ Gateway)"]
        end

        subgraph VMBR1["vmbr1 — Isolated Lab Bridge (10.40.0.0/24 • VLAN 40)"]
            LAB_DC["Lab Test DC / GPO Clone<br/>Snapshot Rollback Enabled"]
            LAB_WS["Win11 Pilot / EDR Sandbox<br/>No Prod Domain Credentials"]
            LAB_PATCH["Patch & Qualys Staging VM<br/>Pre-Prod Validation"]
        end

        ZFS["ZFS Storage Pool & Encrypted Backups<br/>Scheduled Snapshots • 3-2-1 Backup Policy"]
    end

    INET -. "TCP 8006 / 22 BLOCKED" .-> FW
    VPN -- "HTTPS 8006 (TOTP/MFA) • SSH Key" --> FW
    LAN -. "Lateral to Lab/PVE Blocked" .-> FW
    FW -- "VLAN 20 / 30 / 50 Tagged" --> VMBR0
    FW -- "Strict One-Way Fence" --> VMBR1
    VMBR0 --- ZFS
    VMBR1 --- ZFS
    ZFS -- "Encrypted Off-Site Sync (IPsec/TLS)" --> DR

    style FW fill:#0f172a,color:#ffffff,stroke:#38bdf8,stroke-width:2px
    style VMBR1 fill:#7c2d12,color:#ffffff,stroke:#f97316,stroke-width:2px
    style DC fill:#7f1d1d,color:#ffffff,stroke:#ef4444,stroke-width:2px
    style ZFS fill:#14532d,color:#ffffff,stroke:#22c55e,stroke-width:2px
```

---

## Architecture & Security Controls Summary

| Layer | Design / Control | Implementation | Target Segment / Asset | Operational Objective |
| :--- | :--- | :--- | :--- | :--- |
| **Network Segmentation** | Separate VLAN-aware trunk (`vmbr0`) from isolated lab bridge (`vmbr1`) | 802.1Q tagging via `FW-HQ-01` | VLANs `10/20/30/40/50/99` | Prevent lab misconfigurations or malware from reaching prod |
| **Hypervisor Mgmt Plane** | Restrict Proxmox Web UI (`TCP 8006`) & SSH (`TCP 22`) strictly to Admin VPN | `FW-HQ-01` + Host Firewall + TOTP/MFA | `PVE-LAB-01` (`10.40.0.10`) | Eliminate exposed management surface |
| **Storage & Snapshots** | ZFS mirror/redundant pool with pre-change snapshots before patching/GPO tests | ZFS + Snapshot Lifecycle | All Lab & Core VMs | Rapid rollback during GPO/LAPS/OS testing |
| **Backup & DR (3-2-1)** | Nightly encrypted VM backups + off-site sync to remote peer placeholder | `vzdump` / PBS + `198.51.100.20` | `DC-01`, `SRV-WIN-01`, `SRV-LNX-02` | Ransomware resilience & verified RPO/RTO |
| **Credential Separation** | Zero production AD credentials or keys inside isolated lab VMs | Local/disposable lab forest | `10.40.0.0/24` (`vmbr1`) | Prevent credential theft from sandbox testing |
| **Host Hardening Audit** | Non-destructive Linux/PVE audit verifying SSH, firewall, VLANs, certs, ports | `scripts/check-pve-hardening.sh` | `PVE-LAB-01` | Repeatable configuration drift detection |

---

## Backup & Recovery Objectives (Sample SLA Table)

| Tier | Workloads | Backup Frequency | Local Retention | Off-Site Copy | Target RPO | Target RTO |
| :--- | :--- | :--- | :--- | :--- | :---: | :---: |
| **Tier 0 – Identity** | `DC-01` (`10.50.0.10`) | Daily (+ AD System State) | 14 days | Encrypted weekly (`198.51.100.20`) | ≤ 24h | ≤ 2h |
| **Tier 1 – Access** | `RDGW-01` (`10.20.0.10`) | Daily | 14 days | Encrypted weekly | ≤ 24h | ≤ 2h |
| **Tier 2 – Servers** | `SRV-WIN-01` (`10.30.0.10`), `SRV-LNX-02` (`10.30.0.20`) | Daily | 14 days | Encrypted weekly | ≤ 24h | ≤ 4h |
| **Tier 3 – Lab** | `PVE-LAB-01` Sandboxes (`10.40.0.0/24`) | Pre-change snapshot / Weekly | 7 days (snapshots purged ≤ 14d) | Config export only | Best Effort | ≤ 8h |

---

## Repository Structure

| Path | Description |
| :--- | :--- |
| [`docs/architecture-and-vlans.md`](docs/architecture-and-vlans.md) | Bridge/VLAN design, ZFS snapshot hygiene, Proxmox firewall hierarchy, management plane hardening, and 3-2-1 backup restore drills. |
| [`configs/network-bridges-matrix.csv`](configs/network-bridges-matrix.csv) | Sanitized matrix mapping Proxmox bridges, VLAN tags, RFC 1918 subnets, VMs, and isolation rules. |
| [`scripts/check-pve-hardening.sh`](scripts/check-pve-hardening.sh) | Read-only Bash script auditing SSH settings, PVE firewall files, VLAN-aware bridge config, TLS cert expiry, listening ports, and backup jobs. |
| [`LICENSE`](LICENSE) | MIT License. |

---

## Quick Start: Read-Only Node Audit

Run [`scripts/check-pve-hardening.sh`](scripts/check-pve-hardening.sh) directly on a Proxmox VE node (read-only; modifies nothing):

```bash
chmod +x scripts/check-pve-hardening.sh
./scripts/check-pve-hardening.sh
```

> On standard Linux hosts without `/etc/pve`, Proxmox-specific checks gracefully report `INFO` so you can preview output safely without errors.

---

## Related Portfolio Repositories

- [`Enterprise-Network-Setup`](https://github.com/Chithu-18/Enterprise-Network-Setup) — Perimeter FortiGate NGFW, dual-WAN SD-WAN, IPsec VPN, and core switching
- [`Endpoint-Hardening-AD-Baselines`](https://github.com/Chithu-18/Endpoint-Hardening-AD-Baselines) — AD DS OU/GPO baselines & native Windows LAPS tested inside this Proxmox lab
- [`Qualys-VMDR-Workflow`](https://github.com/Chithu-18/Qualys-VMDR-Workflow) — Patch & risk staging workflow leveraging `PVE-LAB-01`

---

## Sanitization Disclaimer

> **Notice:** All hostnames (`PVE-LAB-01`, `FW-HQ-01`, `DC-01`, `RDGW-01`, `SRV-WIN-01`, `SRV-LNX-02`), domains (`corp.example.com`), VLAN IDs, RFC 1918 subnets (`10.10.0.0/24`–`10.99.0.0/24`), and RFC 5737 documentation IPs (`203.0.113.10`, `198.51.100.20`) are sanitized placeholders. No live hypervisor credentials, cluster keys, or client data are included.
