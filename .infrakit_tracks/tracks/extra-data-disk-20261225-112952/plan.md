# Implementation Plan: extra-data-disk

## Summary
Implement a single-host, on-premise Terraform module that adds a new physical HDD to an existing SnapRAID data-disk configuration. Because Terraform has no first-class provider for local block devices, mounts, mergerfs, or host services, the module combines read-only discovery through the `hashicorp/external` data source with an idempotent host provisioning script executed by the built-in `terraform_data` resource and a `local-exec` provisioner.

The module resolves the disk strictly by serial/UUID, inherits `btrfs` filesystem and mount options from existing data disks, creates and persistently mounts the filesystem, adds it to the mergerfs pool at `/mnt/pool`, registers it in the SnapRAID configuration, and safely stops/restores transmission (Docker) and NFS (host service) while remounting the pool. All preflight checks and validation happen before any destructive action, and partial failures are rolled back.

## Infrastructure Context

| Property | Value |
|----------|-------|
| **Track** | `extra-data-disk-20261225-112952` |
| **Cloud Provider** | On-premise / None (Terraform-managed local host infrastructure) |
| **Module Directory** | `./modules/extra-data-disk` |

## Tech Stack

| Component | Version |
|-----------|---------|
| Terraform | `>= 1.7, < 2.0` |
| Provider | `hashicorp/external ~> 2.4` (latest verified: v2.4.2) |
| Built-in resource | `terraform_data` (Terraform v1.4+; included, no provider declaration) |
| Host prerequisites | `bash`, `jq`, `util-linux`, `e2fsprogs`/`btrfs-progs`, `mergerfs`, `snapraid`, `systemctl`, `docker` (for transmission container) |

## File Structure

```text
modules/extra-data-disk/
├── main.tf                    # Data discovery + terraform_data provisioning resource
├── variables.tf               # Input variable declarations, defaults, validations
├── outputs.tf                 # Output value declarations
├── versions.tf                # Terraform and required_providers constraints
├── README.md                  # Usage documentation, variables, outputs, validation commands
└── scripts/
    ├── resolve-disk.sh        # Read-only discovery: stable device path + inherited mount options
    └── provision-disk.sh      # Idempotent provisioning with preflight, rollback, service restore
```

## Input Variables Design

| Variable | Type | Required | Default | Description | Validation |
|----------|------|----------|---------|-------------|------------|
| `disk_serial` | `string` | yes | — | Stable unique disk identifier (serial/UUID) used to locate the disk instead of a kernel device letter | Non-empty, trimmed; must not match `^/dev/` |
| `mount_point` | `string` | yes | — | Directory where the new data disk is mounted | Absolute path, not `/`, no `..`, no whitespace |
| `filesystem_type` | `string` | no | `"btrfs"` | Filesystem to create on the disk; defaults to the data-disk filesystem `btrfs` | `contains(["btrfs", "ext4", "xfs"], var.filesystem_type)` |
| `mount_options` | `string` | no | `null` (derived) | Mount options applied to the new disk; when `null`, derived from existing data-disk mount entries and fails clearly if no reference entry exists | `null` or matches safe option regex `^[A-Za-z0-9_=.,:\-]+$` |
| `pool_path` | `string` | no | `"/mnt/pool"` | mergerfs pool path that the new data disk is added to | Absolute path, not `/`, no `..` |
| `services_to_stop` | `list(string)` | no | `["transmission", "nfs"]` | Dependent services stopped before remounting the pool and restored afterwards | Non-empty list; each item non-empty and matches service/container name characters |
| `snapraid_config_path` | `string` | no | `"/etc/snapraid.conf"` | Existing SnapRAID configuration file where the new data disk is registered | Absolute path, no `..` |

## Resources to Provision

| # | Resource Type | Name | Arguments | Purpose |
|---|---------------|------|-----------|---------|
| 1 | `data.external` (`hashicorp/external`) | `resolve_disk` | `program = ["bash", "${path.module}/scripts/resolve-disk.sh"]`; `query = { disk_serial, mount_options (or ""), snapraid_config_path }`; `working_dir = path.module` | Read-only, side-effect-free discovery at plan time. Resolves the single stable `/dev/disk/by-id/*` device for `disk_serial` (fails on zero or ambiguous matches), derives `mount_options` from existing SnapRAID data-disk entries when unset, and returns both as strings in `result`. |
| 2 | `terraform_data` (built-in) | `provision` | `triggers_replace = sha256(jsonencode({...all inputs..., device_path, resolved_mount_options}))`; `depends_on = [data.external.resolve_disk]`; `provisioner "local-exec"` with `command`, `working_dir = path.module`, `environment = { ... }`; no destroy-time provisioner | Runs `scripts/provision-disk.sh` once per unique input set to apply the idempotent host change: preflight checks (in-use/mounted/already provisioned), mkfs only when blank, persistent mount, mergerfs pool registration, SnapRAID data-disk registration, and service stop/restore with rollback. |

### Verified provider arguments
- `data.external`: required `program` (list of strings); optional `query` (map of strings), `working_dir` (string); read-only `id`, `result` (map of strings). The external program reads query JSON on stdin, writes a JSON object of string values to stdout, prints errors to stderr, and exits non-zero on failure (verified from `hashicorp/terraform-provider-external` docs).
- `terraform_data`: arguments `input`, `triggers_replace`; attributes `id`, `output`; supports `provisioner` blocks and `depends_on` (verified from Terraform language docs).
- `provisioner "local-exec"`: supports `command`, `working_dir`, `environment`, `when`, `on_failure` (verified from Terraform provisioners docs).

## Output Values Design

| Output | Source | Description |
|--------|--------|-------------|
| `device_path` | `data.external.resolve_disk.result["device_path"]` | Stable resolved device path for the disk (e.g. `/dev/disk/by-id/...`) |
| `mount_point` | `var.mount_point` | Mount point of the new data disk |
| `filesystem_type` | `var.filesystem_type` | Filesystem type provisioned on the disk (default `btrfs`) |
| `mount_options` | `data.external.resolve_disk.result["mount_options"]` | Mount options applied to the new data disk |
| `pool_path` | `var.pool_path` | mergerfs pool path (`/mnt/pool`) |
| `services_restarted` | `var.services_to_stop` | Services stopped and restored to their prior running state around the remount |

All outputs include `description`.

## Tagging Strategy

No taggable cloud resources are created: the module targets a single on-premise host and manages a block device, filesystem, mount, mergerfs/SnapRAID config, and host services through `external` data and `terraform_data`. Neither `terraform_data` nor `local-exec` supports tags, and a block device/mount has no cloud tag API. Therefore the required tags from `.infrakit/tagging-standard.md` (`managed-by`, `environment`) are **not applicable** to any resource in this module; no `tags` variable is introduced because it would be a no-op.

## Implementation Phases

1. **versions.tf** — `required_version = ">= 1.7, < 2.0"`; `required_providers` pinning `external = { source = "hashicorp/external", version = "~> 2.4" }`.
2. **variables.tf** — Declare the seven variables above with `description`, explicit `type`, defaults where applicable, and validations. No secrets involved; no `sensitive` inputs needed.
3. **scripts/resolve-disk.sh** — Bash + `jq`; reads JSON query from stdin; enumerates `/dev/disk/by-id/*` (excluding partition symlinks), matches `ID_SERIAL`, `ID_SERIAL_SHORT`, or UUID via `udevadm`/`blkid`; requires exactly one match; derives mount options from existing SnapRAID data-disk entries (`snapraid_config_path` + `findmnt`/fstab) when not supplied, failing clearly if none exist; emits JSON with `device_path` and `mount_options`.
4. **scripts/provision-disk.sh** — Bash (`set -euo pipefail`); receives inputs via `environment`; preflight: root check, verify resolved device still matches serial and is not mounted/in use, refuse reformat if filesystem already exists and mount is not the same idempotent state; capture service state (`transmission` via `docker inspect` running state, `nfs` via `systemctl is-active`), install `EXIT` trap to restore only previously-running services; perform ordered steps (mkfs when needed, create mountpoint, persistent mount via `/etc/fstab` with stable device path/options, atomic mergerfs config update for `pool_path`, SnapRAID data-disk entry update without disturbing existing entries); verify new mount is visible inside `pool_path`; on error roll back mount/fstab/mergerfs/SnapRAID changes made in this run and return non-zero with a clear error; verify services active after restart.
5. **main.tf** — Define `data.external.resolve_disk` and `terraform_data.provision` with `triggers_replace`, `depends_on`, and `local-exec` environment mapping. No `provider` block and no `backend` block.
6. **outputs.tf** — Declare the six outputs with `description` and mapped sources.
7. **README.md** — Usage example with minimum required variables, full inputs/outputs tables, host prerequisites, security/idempotency behavior, and validation commands (`tofu fmt -check`, `tofu init -backend=false`, `tofu validate`).
8. **Validate** — Run `tofu fmt -check`, `tofu init -backend=false`, and `tofu validate`; do not mark the track planned/done unless validation passes.

## Constraints from coding-style.md

- File separation: resources in `main.tf`, variables in `variables.tf`, outputs in `outputs.tf`, version/provider constraints in `versions.tf`.
- No inline variables, no inline outputs, no `provider` block, no `backend` block in the module.
- Every variable and output must have `description` and explicit `type` / value source.
- Provider pinning must use pessimistic `~>` constraints; Terraform version must include an upper bound.
- Validation blocks required for constrained inputs (paths, filesystem type, service list, mount options).
- **Never** hardcode secrets, passwords, or credentials in any `.tf` file or script.
- Public network access / encryption-at-rest provider fields are not applicable to on-prem host disk resources; safe-by-default disk targeting (fail-closed serial/UUID resolution) is enforced instead.
- All provider arguments/attributes verified against official docs; no guessed names.
- Must pass `tofu fmt -check`, `tofu init -backend=false`, and `tofu validate`.

## Notes

### Known Challenges
- **Device stability**: `/dev/sdX` letters change as disks are added. Resolution must use `/dev/disk/by-id/*` plus `udevadm`/`blkid` evidence, ignore partition symlinks, and fail if zero or multiple devices match the serial/UUID.
- **Derived mount options**: When `mount_options` is unset, the resolver must inspect existing SnapRAID data-disk mount entries (from `snapraid_config_path` and `findmnt`/`/etc/fstab`) and fail clearly if no reference entry exists — never silently guess `defaults`.
- **Service state fidelity**: transmission is a Docker container while NFS is a host systemd service; state capture/restoration must handle both, restore only previously-running services, and must run on any error path via a shell trap.
- **Partial-failure rollback**: `mkfs` is irreversible, so preflight must prevent formatting in-use or already-formatted-in-use disks. Post-format steps (mountpoint, fstab, mergerfs, SnapRAID) must be transactional: keep backup copies and roll back edits made in the current run on failure.
- **Provisioner limitations**: `local-exec` runs only when `terraform_data` is created or replaced. Drift outside Terraform is not detected automatically; the provisioning script remains idempotent if re-triggered. `external` data sources re-run on refresh and must have no side effects and require `jq`/`bash` on the host running Terraform.
- **Privileges**: applying the module requires root privileges on the target host (e.g. via a privileged runner); failures due to insufficient privileges must surface a clear error before changes.
- **Configured output semantics**: `services_restarted` reports the services the module manages and restores to their prior state; per-service pre-run state (e.g. a previously stopped container staying stopped) is handled by the script and covered by acceptance tests.

### Design Decisions
- Use built-in `terraform_data` + `local-exec` because there is no official Terraform provider for local block devices, mounts, mergerfs, or SnapRAID; a single idempotent script keeps ordering, rollback, and service traps coherent.
- Use `hashicorp/external` for plan-time read-only resolution so `device_path`/`mount_options` are validated before apply and exposed as outputs.
- Keep the module backend-agnostic (local state per project context) and provider-block-free so live configurations control execution.
- No destroy-time cleanup: decommissioning a data disk (removing it from mergerfs/SnapRAID/mounts) is outside this spec's scope and is safer as an explicit manual/separate operation.
