# Specification: extra-data-disk

## Description
Adds a new physical HDD to an existing SnapRAID data-disk configuration on an on-premise host. The module provisions the disk as an additional data disk: it resolves the disk by a stable unique identifier (serial/UUID) rather than a changing `/dev/sdX` device letter, creates a `btrfs` filesystem using the same filesystem and mount options as the existing data disks, mounts it, and adds it to the existing mergerfs pool at `/mnt/pool`. Because transmission and NFS depend on the pool, the module stops those services before remounting `/mnt/pool` and ensures they are restarted afterwards even if an error occurs.

## Cloud Provider
**Provider**: On-premise / None (Terraform-managed local host infrastructure)
**Service**: Local host storage provisioning — disk identification, btrfs filesystem, mount configuration, mergerfs pool integration, and dependent service management

## Project Type
Greenfield (Create new)

## How It Should Work
1. Caller passes the disk's unique serial/UUID and the desired mount point (plus optional overrides).
2. The module resolves the stable block-device path from the supplied serial/UUID and fails clearly if no unique device matches. It never selects a disk by `/dev/sdX` letter.
3. Before touching the disk, it verifies the target is not already mounted or in use, and does not reformat an already-provisioned disk on re-run.
4. It creates a `btrfs` filesystem using the same filesystem type and mount options as the existing data disks, and configures a persistent mount at the requested mount point.
5. It captures the running state of each dependent service (default: `transmission` and `nfs` — transmission checked as a Docker container, NFS via its host service) before stopping them. The services are stopped before remounting `/mnt/pool`, and afterwards only those that were running beforehand are restarted. Any service that was already stopped before the module ran is left stopped.
6. It adds the new mount point to the mergerfs pool at `/mnt/pool` and, when a SnapRAID config path is configured, registers the new data disk there without disturbing existing entries.
7. Partial failures are handled in order: if any step (mount, mergerfs update, SnapRAID registration) fails, the module completes or rolls back earlier steps so the mount table, fstab, mergerfs config, and SnapRAID config remain consistent, and restores previously-running services. Before restarting services, it verifies the mounted disk is present in the pool at `/mnt/pool`.
8. Re-running the module is idempotent: no duplicate mounts, fstab/mergerfs entries, or reformatting; outputs reflect the resolved state.

## User Inputs (Parameters)
| Parameter | Type | Required | Default | Description |
|-----------|------|----------|---------|-------------|
| `disk_serial` | string | yes | — | Stable unique disk identifier (serial/UUID) used to locate the disk instead of a kernel device letter |
| `mount_point` | string | yes | — | Directory where the new data disk is mounted |
| `filesystem_type` | string | no | `btrfs` | Filesystem to create on the disk; defaults to the data-disk filesystem `btrfs` |
| `mount_options` | string | no | Derived from existing data-disk mount entries | Mount options applied to the new disk; defaults to the options used by existing data disks. If no existing data-disk mount entry can be read, the module fails clearly rather than guessing. |
| `pool_path` | string | no | `/mnt/pool` | mergerfs pool path that the new data disk is added to |
| `services_to_stop` | list(string) | no | `["transmission", "nfs"]` | Dependent services stopped before remounting the pool and restarted afterwards |
| `snapraid_config_path` | string | no | `/etc/snapraid.conf` | Existing SnapRAID configuration file where the new data disk is registered |

## Expected Outputs (Status)
| Field | Type | Description |
|-------|------|-------------|
| `device_path` | string | Stable resolved device path for the disk (e.g. `/dev/disk/by-id/...`) |
| `mount_point` | string | Mount point of the new data disk |
| `filesystem_type` | string | Filesystem type provisioned on the disk (default `btrfs`) |
| `mount_options` | string | Mount options applied to the new data disk |
| `pool_path` | string | mergerfs pool path (`/mnt/pool`) |
| `services_restarted` | list(string) | Services stopped and restarted around the remount |

## Security Requirements
- Disk targeting must be safe-by-default: resolve strictly by the supplied serial/UUID, fail if the identifier cannot be uniquely matched, and abort if the target already contains a mounted filesystem or is otherwise in use.
- No hardcoded secrets, passwords, or credentials anywhere in Terraform code or state.
- Service handling must be failure-safe: capture each service's running state before stopping it, stop transmission and NFS before `/mnt/pool` is remounted, and afterwards restart only services that were running beforehand, even if the mount or remount step fails.
- Partial failures must leave consistent state: complete or roll back each step (format, mount, mergerfs update, SnapRAID registration) so mount/fstab/mergerfs/SnapRAID configuration stays coherent, and restore previously-running services only after verifying the new disk appears in `/mnt/pool`.
- Follow least-privilege and secure-by-default practices where applicable.

## Configuration Constraints
- The module must never rely on `/dev/sdX` device letters, which can change as disks are added.
- The default filesystem for data disks is `btrfs`; mount options must match existing data disks (derived from existing data-disk mount entries; fail clearly if no reference entry exists).
- The new disk is added to the existing mergerfs pool at `/mnt/pool`.
- Services depending on `/mnt/pool` must be stopped before remount and restored to their prior running state after; the new disk must be verified present in the pool before services are restarted.
- Operations require privileged host access on the on-premise host.
- Provisioning must be idempotent: no reformatting of an already-provisioned disk, no duplicate mount, fstab, mergerfs, or SnapRAID entries.
- Disk/device changes are host-level; the module targets a single host and does not manage cloud resources.

## Acceptance Criteria
- [ ] Caller can use the module with the minimum required parameters (`disk_serial`, `mount_point`)
- [ ] Disk is resolved by a stable unique identifier and never by `/dev/sdX` letter
- [ ] New disk uses `btrfs` and mount options matching existing data disks
- [ ] New disk is added to the mergerfs pool at `/mnt/pool`
- [ ] transmission and NFS are stopped before the pool remount and restored to their prior running state afterwards (previously-stopped services stay stopped)
- [ ] Previously-running services are verified active after restart, and the new disk is verified present in `/mnt/pool` before restart
- [ ] Partial failures complete or roll back cleanly, leaving mount/fstab/mergerfs/SnapRAID configuration consistent
- [ ] All required tags from `.infrakit/tagging-standard.md` are applied where applicable
- [ ] No hardcoded secrets anywhere
- [ ] Errors (missing/ambiguous serial, in-use disk) are clearly surfaced
- [ ] Re-running the module is idempotent

## Out of Scope
- Adding or reconfiguring SnapRAID parity disks
- Running `snapraid sync` or scheduling SnapRAID operations
- Changing transmission or NFS configuration or credentials
- Provisioning cloud resources or other hosts
