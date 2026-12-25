# Implementation Tasks: extra-data-disk

**Track**: `extra-data-disk-20261225-112952`
**Generated**: 2026-12-25
**Source Plan**: `.infrakit_tracks/tracks/extra-data-disk-20261225-112952/plan.md`

## Phase 1: versions.tf
- [x] T1.1: Write `terraform {}` block with `required_version = ">= 1.7, < 2.0"` from plan.md
- [x] T1.2: Write `required_providers {}` block with `external = { source = "hashicorp/external", version = "~> 2.4" }`

## Phase 2: variables.tf
- [x] T2.1: Declare variable `disk_serial` (type: `string`, required: yes, no default; validation: non-empty trimmed, must not match `^/dev/`)
- [x] T2.2: Declare variable `mount_point` (type: `string`, required: yes, no default; validation: absolute path, not `/`, no `..`, no whitespace)
- [x] T2.3: Declare variable `filesystem_type` (type: `string`, required: no, default: `"btrfs"`; validation: `contains(["btrfs", "ext4", "xfs"], var.filesystem_type)`)
- [x] T2.4: Declare variable `mount_options` (type: `string`, required: no, default: `null`; validation: `null` or matches `^[A-Za-z0-9_=.,:\-]+$`)
- [x] T2.5: Declare variable `pool_path` (type: `string`, required: no, default: `"/mnt/pool"`; validation: absolute path, not `/`, no `..`)
- [x] T2.6: Declare variable `services_to_stop` (type: `list(string)`, required: no, default: `["transmission", "nfs"]`; validation: non-empty list, each item non-empty and service/container name characters only)
- [x] T2.7: Declare variable `snapraid_config_path` (type: `string`, required: no, default: `"/etc/snapraid.conf"`; validation: absolute path, no `..`)

## Phase 3: scripts/resolve-disk.sh
- [x] T3.1: Create read-only Bash resolver using `jq`; read JSON query (`disk_serial`, `mount_options`, `snapraid_config_path`) from stdin
- [x] T3.2: Resolve the single stable `/dev/disk/by-id/*` device matching `disk_serial` via `ID_SERIAL`/`ID_SERIAL_SHORT`/UUID (`udevadm`/`blkid`), excluding partition symlinks; fail clearly on zero or ambiguous matches
- [x] T3.3: When `mount_options` is empty, derive mount options from existing SnapRAID data-disk mount entries (`snapraid_config_path` + `findmnt`/`/etc/fstab`); fail clearly if no reference entry exists
- [x] T3.4: Emit JSON with string values `device_path` and `mount_options` on stdout; errors to stderr with non-zero exit; no side effects

## Phase 4: scripts/provision-disk.sh
- [x] T4.1: Create Bash script with `set -euo pipefail`; accept inputs via environment variables
- [x] T4.2: Preflight checks: root privileges; resolved device still matches `disk_serial`; device not mounted/in use; refuse reformat when filesystem already exists unless idempotent state already matches
- [x] T4.3: Capture service running state (`transmission` via Docker container state, `nfs` via `systemctl is-active`) and install `EXIT` trap to restore only previously-running services
- [x] T4.4: Stop previously-running services before remounting `pool_path`
- [x] T4.5: Create filesystem only when needed using `filesystem_type`, create mount point, add persistent `/etc/fstab` entry using stable device path and resolved mount options
- [x] T4.6: Atomically update mergerfs configuration for `pool_path` to add the new mount point; register the data disk in `snapraid_config_path` without disturbing existing entries
- [x] T4.7: Verify new mount is visible inside `pool_path` before restoring services
- [x] T4.8: Implement ordered rollback of mount/fstab/mergerfs/SnapRAID edits made in the current run on any failure, with clear non-zero error
- [x] T4.9: After restore, verify previously-running services are active; ensure re-runs are idempotent with no duplicate entries or reformatting

## Phase 5: main.tf
- [x] T5.1: Confirm no `provider {}` or `backend {}` block in the module
- [x] T5.2: Write `data "external" "resolve_disk"` with `program = ["bash", "${path.module}/scripts/resolve-disk.sh"]`, `query`, and `working_dir = path.module`
- [x] T5.3: Write `resource "terraform_data" "provision"` with `triggers_replace = sha256(jsonencode({...}))`, `depends_on = [data.external.resolve_disk]`, and `provisioner "local-exec"` with `command`, `working_dir`, and `environment` mapping; no destroy-time provisioner

## Phase 6: outputs.tf
- [x] T6.1: Declare output `device_path` sourced from `data.external.resolve_disk.result["device_path"]`
- [x] T6.2: Declare output `mount_point` sourced from `var.mount_point`
- [x] T6.3: Declare output `filesystem_type` sourced from `var.filesystem_type`
- [x] T6.4: Declare output `mount_options` sourced from `data.external.resolve_disk.result["mount_options"]`
- [x] T6.5: Declare output `pool_path` sourced from `var.pool_path`
- [x] T6.6: Declare output `services_restarted` sourced from `var.services_to_stop`

## Phase 7: README.md
- [x] T7.1: Document all input variables in a table (name, type, required, default, description)
- [x] T7.2: Document all output values in a table (name, description)
- [x] T7.3: Add a usage example showing the module call with required variables (`disk_serial`, `mount_point`)
- [x] T7.4: Document host prerequisites, security/idempotency behavior, and validation commands (`tofu fmt -check`, `tofu init -backend=false`, `tofu validate`)

## Phase 8: Validation
- [x] T8.1: Run `tofu -chdir=./modules/extra-data-disk fmt -check`
- [x] T8.2: Run `tofu -chdir=./modules/extra-data-disk init -backend=false`
- [x] T8.3: Run `tofu -chdir=./modules/extra-data-disk validate`
