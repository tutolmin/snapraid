# extra-data-disk

Adds a new physical HDD to an existing SnapRAID data-disk configuration on an on-premise host. The module resolves the disk by a stable unique serial/UUID (never by a changing `/dev/sdX` letter), creates a `btrfs` filesystem using the same mount options as existing data disks, persistently mounts it, adds it to the existing mergerfs pool at `/mnt/pool`, registers it as a SnapRAID data disk, and safely stops/restores transmission (Docker) and NFS (host service) around the pool remount.

## Usage

```hcl
module "extra_data_disk" {
  source = "./modules/extra-data-disk"

  disk_serial = "WD-WCANY2008476" # serial/UUID of the new HDD
  mount_point = "/mnt/disk6"
}
```

Optional overrides:

```hcl
module "extra_data_disk" {
  source = "./modules/extra-data-disk"

  disk_serial          = "WD-WCANY2008476"
  mount_point          = "/mnt/disk6"
  filesystem_type      = "btrfs"
  mount_options        = "defaults,noatime,compress=zstd:1" # omitted => derived from existing data disks
  pool_path            = "/mnt/pool"
  services_to_stop     = ["transmission", "nfs"]
  snapraid_config_path = "/etc/snapraid.conf"
}
```

Apply with root privileges on the target host (the module runs local host commands via `terraform_data` + `local-exec`).

## Inputs

| Name | Type | Required | Default | Description |
|------|------|----------|---------|-------------|
| `disk_serial` | `string` | yes | — | Stable unique disk identifier (serial or UUID) used to locate the disk instead of a kernel device letter. |
| `mount_point` | `string` | yes | — | Directory where the new data disk is mounted. |
| `filesystem_type` | `string` | no | `"btrfs"` | Filesystem to create on the disk; defaults to the data-disk filesystem `btrfs`. |
| `mount_options` | `string` | no | `null` (derived) | Mount options applied to the new disk. When `null`, options are derived from existing data-disk mount entries and the module fails clearly if no reference entry exists. |
| `pool_path` | `string` | no | `"/mnt/pool"` | mergerfs pool path that the new data disk is added to. |
| `services_to_stop` | `list(string)` | no | `["transmission", "nfs"]` | Dependent services stopped before remounting the pool and restored afterwards (transmission is handled as a Docker container, nfs as the host NFS service). |
| `snapraid_config_path` | `string` | no | `"/etc/snapraid.conf"` | Existing SnapRAID configuration file where the new data disk is registered. |

## Outputs

| Name | Description |
|------|-------------|
| `device_path` | Stable resolved device path for the disk (e.g. `/dev/disk/by-id/...`). |
| `mount_point` | Mount point of the new data disk. |
| `filesystem_type` | Filesystem type provisioned on the disk (default `btrfs`). |
| `mount_options` | Mount options applied to the new data disk. |
| `pool_path` | mergerfs pool path (`/mnt/pool`). |
| `services_restarted` | Services stopped and restored to their prior running state around the remount. |

## Requirements

| Component | Version |
|-----------|---------|
| Terraform | `>= 1.7, < 2.0` |
| `hashicorp/external` | `~> 2.4` |

Host prerequisites: root privileges, `bash`, `jq`, `util-linux` (`findmnt`, `lsblk`, `blkid`, `swapon`), `mkfs.btrfs` (or `mkfs.ext4`/`mkfs.xfs` if overriding `filesystem_type`), `systemctl`, and `docker` when `transmission` is managed.

## Behavior and Safety

- Disk resolution is fail-closed: zero or ambiguous matches abort the plan; `/dev/sdX` letters are never used.
- Existing filesystems, partition tables, child devices, holders, swap, or mounted devices are never reformatted or overwritten.
- `mount_options` defaults to the options used by existing SnapRAID data-disk mounts (fstab preference), failing clearly if none are found or if existing disks disagree.
- Services are stopped before the `/mnt/pool` remount; only services that were running beforehand are restarted, and they are verified active.
- Partial failures roll back `/etc/fstab`, mergerfs, and SnapRAID configuration edits, remount the previous pool, and restore previously-running services.
- Re-applying is idempotent: no reformatting of an existing filesystem and no duplicate fstab, mergerfs, or SnapRAID entries.
- No cloud resources are created, so the project's cloud tagging requirements are not applicable.

## Validation

```bash
terraform -chdir=modules/extra-data-disk fmt -check
terraform -chdir=modules/extra-data-disk init -backend=false
terraform -chdir=modules/extra-data-disk validate
```
