# Project Context

## Project Information

| Property | Value |
|----------|-------|
| **Project Name** | SnapRAID Infrastructure |
| **Cloud Provider** | On-premise / None |
| **Base API Group** | N/A (Terraform project) |
| **Environments** | prod |
| **Last Updated** | 2026-12-25 |

---

## Naming Conventions

| Resource Type | Convention | Example |
|---------------|------------|---------|
| XRD Kind | PascalCase, prefixed with X | `XSQLInstance`, `XRedisCache` |
| Claim Kind | PascalCase (no X prefix) | `SQLInstance`, `RedisCache` |
| Composition Name | kebab-case | `sql-instance-aws` |
| Cloud Resource | kebab-case simple | `snapraid-data`, `snapraid-parity-1`, `snapraid-parity-2` |
| Track Name | kebab-case with timestamp | `sql-instance-20260101-120000` |

---

## API Groups

| Group | Purpose | Example |
|-------|---------|---------|
| N/A | Not applicable — this is a Terraform project with no Crossplane API groups | — |

---

## Cloud Provider Defaults

**Provider**: On-premise / None (Terraform-managed local infrastructure)

| Setting | Default Value |
|---------|---------------|
| Default Region | N/A (on-premise) |
| Provider Package | N/A |
| Provider Config Name | `default` |

---

## Security Standards

- No specific security requirements defined for this project
- Follow least-privilege and secure-by-default practices where applicable

---

## Network Architecture

**Topology**: Simple single-host / flat network

**Account Structure**:
- Single host / no cloud account structure (on-premise)

**VPC Strategy**: N/A — direct-attached disks on a single host; no cloud VPCs or subnets

**Connectivity**: Local host with direct-attached data and parity drives; no dedicated network segmentation or cloud interconnect

---

## DR & HA

| Requirement | Production | Staging | Dev |
|-------------|------------|---------|-----|
| RTO | Best-effort (no formal target) | N/A | N/A |
| RPO | Best-effort (no formal target) | N/A | N/A |
| HA | Disk-level redundancy via two SnapRAID parity drives (tolerates up to two simultaneous drive failures) | N/A | N/A |

**Availability SLOs**: Best-effort — no formal availability SLO defined

**DR Notes**: SnapRAID uses two parity drives, providing protection against up to two simultaneous drive failures.

---

## Architecture Decisions

- **IaC Tool**: Terraform (see `.infrakit/config.yaml`: `iac_tool: terraform`)
- **State Management**: Local Terraform state (simple local workflow)
- **Pipeline / Apply**: Manual `terraform apply`; no CI/CD or GitOps pipeline configured
- **GitOps Workflow**: None — no GitOps engine or automated deployment pipeline

---

## Organization Standards

- All resources must follow the naming conventions above
- All managed resources must include required tags (see `.infrakit/tagging-standard.md`)
- All production resources must meet security requirements above
- Connection secrets must be published for all resources that have endpoints
