#!/usr/bin/env bash
set -euo pipefail
umask 022

log() {
  printf '[extra-data-disk] %s\n' "$*" >&2
}

die() {
  printf '[extra-data-disk] ERROR: %s\n' "$*" >&2
  exit 1
}

DISK_SERIAL="${DISK_SERIAL:-}"
DEVICE_PATH="${DEVICE_PATH:-}"
MOUNT_POINT="${MOUNT_POINT:-}"
FILESYSTEM_TYPE="${FILESYSTEM_TYPE:-}"
MOUNT_OPTIONS="${MOUNT_OPTIONS:-}"
POOL_PATH="${POOL_PATH:-}"
SNAPRAID_CONFIG_PATH="${SNAPRAID_CONFIG_PATH:-}"
SERVICES_TO_STOP="${SERVICES_TO_STOP:-[]}"

[ -n "$DISK_SERIAL" ] || die "DISK_SERIAL environment variable is required"
[ -n "$DEVICE_PATH" ] || die "DEVICE_PATH environment variable is required"
[ -n "$MOUNT_POINT" ] || die "MOUNT_POINT environment variable is required"
[ -n "$FILESYSTEM_TYPE" ] || die "FILESYSTEM_TYPE environment variable is required"
[ -n "$MOUNT_OPTIONS" ] || die "MOUNT_OPTIONS environment variable is required"
[ -n "$POOL_PATH" ] || die "POOL_PATH environment variable is required"
[ -n "$SNAPRAID_CONFIG_PATH" ] || die "SNAPRAID_CONFIG_PATH environment variable is required"

MOUNT_POINT="${MOUNT_POINT%/}"
POOL_PATH="${POOL_PATH%/}"
[ -n "$MOUNT_POINT" ] && [ "$MOUNT_POINT" != "/" ] || die "MOUNT_POINT must not be '/'"
[ -n "$POOL_PATH" ] && [ "$POOL_PATH" != "/" ] || die "POOL_PATH must not be '/'"

[ "$(id -u)" -eq 0 ] || die "This module must be applied with root privileges on the host"

for cmd in jq udevadm blkid findmnt lsblk mount umount systemctl mkfs; do
  command -v "$cmd" >/dev/null 2>&1 || die "Required command '$cmd' is not available"
done
command -v "mkfs.${FILESYSTEM_TYPE}" >/dev/null 2>&1 || die "Required mkfs.${FILESYSTEM_TYPE} command is not available"

mapfile -t SERVICES < <(jq -er '.[]' <<<"$SERVICES_TO_STOP")
[ "${#SERVICES[@]}" -gt 0 ] || die "SERVICES_TO_STOP must contain at least one service"

declare -A SERVICE_WAS_ACTIVE=()

service_kind() {
  case "$1" in
    transmission) printf 'docker\n' ;;
    nfs) printf 'nfs\n' ;;
    *) printf 'systemd\n' ;;
  esac
}

service_unit() {
  case "$1" in
    nfs) printf 'nfs-server.service\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}

backup_file() {
  local f="$1" i dest
  for i in "${!BACKUP_TARGETS[@]}"; do
    if [ "${BACKUP_TARGETS[$i]}" = "$f" ]; then
      return 0
    fi
  done
  dest="$ROLLBACK_DIR/backup_$(( ${#BACKUP_TARGETS[@]} + 1 ))"
  cp -a -- "$f" "$dest"
  BACKUP_TARGETS+=("$f")
  BACKUP_COPIES+=("$dest")
}

rollback_files() {
  local i
  for i in "${!BACKUP_TARGETS[@]}"; do
    cp -a -- "${BACKUP_COPIES[$i]}" "${BACKUP_TARGETS[$i]}" 2>/dev/null || true
  done
}

write_file_preserve() {
  local dest="$1" tmp
  tmp="$(mktemp "$(dirname -- "$dest")/.$(basename -- "$dest").XXXXXX")"
  cat > "$tmp"
  chmod --reference="$dest" "$tmp" 2>/dev/null || chmod 0644 "$tmp"
  chown --reference="$dest" "$tmp" 2>/dev/null || true
  mv -f -- "$tmp" "$dest"
}

restore_services() {
  local svc kind unit rc=0
  for svc in "${SERVICES[@]}"; do
    if [ "${SERVICE_WAS_ACTIVE[$svc]:-false}" != "true" ]; then
      continue
    fi
    kind="$(service_kind "$svc")"
    case "$kind" in
      docker)
        if [ "$(docker inspect -f '{{.State.Running}}' transmission 2>/dev/null || printf 'false')" != "true" ]; then
          docker start transmission >/dev/null 2>&1 || rc=1
        fi
        ;;
      nfs|systemd)
        unit="$(service_unit "$svc")"
        if ! systemctl is-active --quiet "$unit"; then
          systemctl start "$unit" || rc=1
        fi
        ;;
    esac
  done
  return "$rc"
}

verify_services_active() {
  local svc kind unit attempt active
  for svc in "${SERVICES[@]}"; do
    if [ "${SERVICE_WAS_ACTIVE[$svc]:-false}" != "true" ]; then
      log "Service '$svc' was not running before provisioning; leaving it stopped"
      continue
    fi
    active=false
    kind="$(service_kind "$svc")"
    unit="$(service_unit "$svc")"
    for attempt in $(seq 1 15); do
      if [ "$kind" = "docker" ]; then
        if [ "$(docker inspect -f '{{.State.Running}}' transmission 2>/dev/null || printf 'false')" = "true" ]; then
          active=true
          break
        fi
      else
        if systemctl is-active --quiet "$unit"; then
          active=true
          break
        fi
      fi
      sleep 1
    done
    [ "$active" = "true" ] || die "Service '$svc' did not become active after remounting $POOL_PATH"
  done
}

# ---------------- Preflight (read-only) ----------------

target="$(readlink -f -- "$DEVICE_PATH" 2>/dev/null || true)"
[ -n "$target" ] && [ -b "$target" ] || die "Resolved device path '$DEVICE_PATH' is not a block device"

props="$(udevadm info --query=property --name="$target" 2>/dev/null || true)"
serial="$(printf '%s\n' "$props" | sed -n 's/^ID_SERIAL=//p' | head -n1)"
serial_short="$(printf '%s\n' "$props" | sed -n 's/^ID_SERIAL_SHORT=//p' | head -n1)"
wwn="$(printf '%s\n' "$props" | sed -n 's/^ID_WWN=//p' | head -n1)"
fs_uuid="$(printf '%s\n' "$props" | sed -n 's/^ID_FS_UUID=//p' | head -n1)"
if [ "$DISK_SERIAL" != "$serial" ] && [ "$DISK_SERIAL" != "$serial_short" ] && [ "$DISK_SERIAL" != "$wwn" ] && [ "$DISK_SERIAL" != "$fs_uuid" ]; then
  die "Resolved device '$DEVICE_PATH' ($target) no longer matches disk_serial '$DISK_SERIAL'"
fi

for svc in "${SERVICES[@]}"; do
  kind="$(service_kind "$svc")"
  case "$kind" in
    docker)
      command -v docker >/dev/null 2>&1 || die "docker is required for service 'transmission'"
      docker inspect transmission >/dev/null 2>&1 || die "Docker container 'transmission' was not found"
      SERVICE_WAS_ACTIVE["$svc"]="$(docker inspect -f '{{.State.Running}}' transmission 2>/dev/null || printf 'false')"
      ;;
    nfs|systemd)
      unit="$(service_unit "$svc")"
      state="$(systemctl show -p LoadState --value "$unit" 2>/dev/null || true)"
      [ "$state" = "loaded" ] || die "systemd unit '$unit' was not found for service '$svc'"
      if systemctl is-active --quiet "$unit"; then
        SERVICE_WAS_ACTIVE["$svc"]="true"
      else
        SERVICE_WAS_ACTIVE["$svc"]="false"
      fi
      ;;
  esac
done

[ -r /etc/fstab ] || die "/etc/fstab is not readable"
[ -r "$SNAPRAID_CONFIG_PATH" ] || die "SnapRAID config '$SNAPRAID_CONFIG_PATH' is not readable"

mergerfs_line="$(awk -v mp="$POOL_PATH" '$0 !~ /^[[:space:]]*#/ && NF >= 4 && $2 == mp && ($3 == "fuse.mergerfs" || $3 == "mergerfs") { print; exit }' /etc/fstab)"
[ -n "$mergerfs_line" ] || die "No mergerfs /etc/fstab entry found for pool_path '$POOL_PATH'"

existing_fs="$(blkid -o value -s TYPE -- "$target" 2>/dev/null | head -n1 || true)"
if [ -n "$existing_fs" ] && [ "$existing_fs" != "$FILESYSTEM_TYPE" ]; then
  die "Device $DEVICE_PATH already contains filesystem '$existing_fs' (expected '$FILESYSTEM_TYPE'); refusing to overwrite"
fi

pttype="$(blkid -o value -s PTTYPE -- "$target" 2>/dev/null | head -n1 || true)"
if [ -n "$pttype" ]; then
  die "Device $DEVICE_PATH contains partition table '$pttype'; refusing to overwrite"
fi

child_count="$(lsblk -rn -o NAME -- "$target" 2>/dev/null | wc -l)"
if [ "$child_count" -gt 1 ]; then
  die "Device $DEVICE_PATH has partitions or child devices; refusing to overwrite"
fi

holders_path="/sys/class/block/$(basename -- "$target")/holders"
if [ -d "$holders_path" ] && [ -n "$(ls -A -- "$holders_path" 2>/dev/null)" ]; then
  die "Device $DEVICE_PATH is in use (holders: $(ls -A -- "$holders_path" | tr '\n' ' '))"
fi

if swapon --show=NAME --noheadings 2>/dev/null | sed 's/[[:space:]]//g' | grep -Fxq "$target"; then
  die "Device $DEVICE_PATH is currently used as swap"
fi

ALREADY_MOUNTED=0
mapfile -t DISK_MOUNTS < <(lsblk -rn -o MOUNTPOINT -- "$target" 2>/dev/null | sed '/^$/d')
for mounted_mp in "${DISK_MOUNTS[@]}"; do
  if [ "$mounted_mp" != "$MOUNT_POINT" ]; then
    die "Device $DEVICE_PATH is already mounted at '$mounted_mp' (expected destination '$MOUNT_POINT')"
  fi
  ALREADY_MOUNTED=1
done

mp_source="$(findmnt -rn -o SOURCE --mountpoint "$MOUNT_POINT" 2>/dev/null | head -n1 || true)"
if [ -n "$mp_source" ]; then
  mp_real="$(readlink -f -- "$mp_source" 2>/dev/null || true)"
  if [ "$mp_real" != "$target" ]; then
    die "Mount point $MOUNT_POINT is already used by '$mp_source'"
  fi
  ALREADY_MOUNTED=1
fi

if [ "$ALREADY_MOUNTED" -eq 0 ] && [ -d "$MOUNT_POINT" ] && [ -n "$(ls -A -- "$MOUNT_POINT" 2>/dev/null)" ]; then
  die "Mount point $MOUNT_POINT exists and is not empty; refusing to hide its contents"
fi

fstab_source="$(awk -v mp="$MOUNT_POINT" '$0 !~ /^[[:space:]]*#/ && NF >= 4 && $2 == mp { print $1; exit }' /etc/fstab)"
if [ -n "$fstab_source" ]; then
  if [[ "$fstab_source" == UUID=* ]]; then
    fstab_real="$(readlink -f -- "/dev/disk/by-uuid/${fstab_source#UUID=}" 2>/dev/null || true)"
  else
    fstab_real="$(readlink -f -- "$fstab_source" 2>/dev/null || true)"
  fi
  if [ -z "$fstab_real" ] || [ "$fstab_real" != "$target" ]; then
    die "/etc/fstab already has an entry for $MOUNT_POINT pointing to a different or unresolved device ('$fstab_source')"
  fi
  fstab_type="$(awk -v mp="$MOUNT_POINT" '$0 !~ /^[[:space:]]*#/ && NF >= 4 && $2 == mp { print $3; exit }' /etc/fstab)"
  if [ -n "$fstab_type" ] && [ "$fstab_type" != "$FILESYSTEM_TYPE" ]; then
    die "/etc/fstab already mounts $MOUNT_POINT as '$fstab_type' (expected '$FILESYSTEM_TYPE')"
  fi
fi

# ---------------- Transaction state ----------------

ROLLBACK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/extra-data-disk.XXXXXX")"
BACKUP_TARGETS=()
BACKUP_COPIES=()
MOUNTED_BY_RUN=0
MOUNTPOINT_CREATED=0
POOL_WAS_MOUNTED=0
POOL_UMOUNTED=0
SUCCESS=0

cleanup() {
  local status=$?
  trap - EXIT
  set +e
  if [ "$SUCCESS" -ne 1 ]; then
    log "Provisioning failed (exit $status); restoring previous configuration and service state"
    if [ "$POOL_UMOUNTED" -eq 1 ]; then
      umount "$POOL_PATH" 2>/dev/null || true
    fi
    if [ "$MOUNTED_BY_RUN" -eq 1 ]; then
      umount "$MOUNT_POINT" 2>/dev/null || true
    fi
    rollback_files
    systemctl daemon-reload 2>/dev/null || true
    if [ "$POOL_UMOUNTED" -eq 1 ] && [ "$POOL_WAS_MOUNTED" -eq 1 ]; then
      mount "$POOL_PATH" 2>/dev/null || true
    fi
    if [ "$MOUNTPOINT_CREATED" -eq 1 ]; then
      rmdir "$MOUNT_POINT" 2>/dev/null || true
    fi
    restore_services || true
  fi
  rm -rf -- "$ROLLBACK_DIR"
  exit "$status"
}
trap cleanup EXIT

# ---------------- Filesystem and mount configuration ----------------

if [ -z "$existing_fs" ]; then
  log "Creating $FILESYSTEM_TYPE filesystem on $DEVICE_PATH ($target)"
  mkfs -t "$FILESYSTEM_TYPE" -- "$target" >&2
else
  log "Existing $existing_fs filesystem detected on $DEVICE_PATH; skipping format (idempotent)"
fi

if [ ! -d "$MOUNT_POINT" ]; then
  log "Creating mount point $MOUNT_POINT"
  mkdir -p -- "$MOUNT_POINT"
  MOUNTPOINT_CREATED=1
fi

backup_file /etc/fstab

fstab_needs_update=1
if [ -n "$fstab_source" ]; then
  fstab_type="$(awk -v mp="$MOUNT_POINT" '$0 !~ /^[[:space:]]*#/ && NF >= 4 && $2 == mp { print $3; exit }' /etc/fstab)"
  fstab_opts="$(awk -v mp="$MOUNT_POINT" '$0 !~ /^[[:space:]]*#/ && NF >= 4 && $2 == mp { print $4; exit }' /etc/fstab)"
  if [ "$fstab_source" = "$DEVICE_PATH" ] && [ "$fstab_type" = "$FILESYSTEM_TYPE" ] && [ "$fstab_opts" = "$MOUNT_OPTIONS" ]; then
    fstab_needs_update=0
  fi
fi

if [ "$fstab_needs_update" -eq 1 ]; then
  log "Updating /etc/fstab entry for $MOUNT_POINT"
  awk -v mp="$MOUNT_POINT" -v src="$DEVICE_PATH" -v fs="$FILESYSTEM_TYPE" -v opts="$MOUNT_OPTIONS" '
    BEGIN { found = 0 }
    /^[[:space:]]*#/ || NF == 0 { print; next }
    $2 == mp {
      found = 1
      print src, mp, fs, opts, 0, 2
      next
    }
    { print }
    END {
      if (!found) {
        print src, mp, fs, opts, 0, 2
      }
    }
  ' /etc/fstab | write_file_preserve /etc/fstab
fi

# ---------------- Mergerfs configuration ----------------

read -r mergerfs_src mergerfs_mp mergerfs_type mergerfs_opts mergerfs_dump mergerfs_pass <<<"$mergerfs_line"

branch_covered=0
new_mergerfs_src="$mergerfs_src"
IFS=':' read -r -a branches <<<"$mergerfs_src"
for branch in "${branches[@]}"; do
  branch="${branch%/}"
  [ -n "$branch" ] || continue
  if [ "$branch" = "$MOUNT_POINT" ]; then
    branch_covered=1
    break
  fi
  case "$MOUNT_POINT" in
    $branch)
      branch_covered=1
      break
      ;;
  esac
done
if [ "$branch_covered" -eq 0 ]; then
  new_mergerfs_src="${mergerfs_src}:${MOUNT_POINT}"
fi

new_mergerfs_opts="$mergerfs_opts"
requires_item="x-systemd.requires-mounts-for=${MOUNT_POINT}"
if [[ ",${mergerfs_opts}," != *",${requires_item},"* ]]; then
  new_mergerfs_opts="${mergerfs_opts},${requires_item}"
fi

mergerfs_needs_update=0
if [ "$new_mergerfs_src" != "$mergerfs_src" ] || [ "$new_mergerfs_opts" != "$mergerfs_opts" ]; then
  mergerfs_needs_update=1
fi

if [ "$mergerfs_needs_update" -eq 1 ]; then
  log "Updating /etc/fstab mergerfs entry for $POOL_PATH"
  awk -v mp="$POOL_PATH" -v src="$new_mergerfs_src" -v opts="$new_mergerfs_opts" '
    /^[[:space:]]*#/ || NF == 0 { print; next }
    $2 == mp && ($3 == "fuse.mergerfs" || $3 == "mergerfs") {
      print src, $2, $3, opts, (NF >= 5 ? $5 : 0), (NF >= 6 ? $6 : 0)
      found = 1
      next
    }
    { print }
    END { if (!found) exit 42 }
  ' /etc/fstab | write_file_preserve /etc/fstab
fi

# ---------------- Stop services before remount ----------------

for svc in "${SERVICES[@]}"; do
  if [ "${SERVICE_WAS_ACTIVE[$svc]:-false}" != "true" ]; then
    log "Service '$svc' is already inactive; leaving it stopped"
    continue
  fi
  kind="$(service_kind "$svc")"
  if [ "$kind" = "docker" ]; then
    log "Stopping Docker container 'transmission'"
    docker stop transmission >/dev/null || die "Failed to stop Docker container 'transmission'"
  else
    unit="$(service_unit "$svc")"
    log "Stopping systemd unit '$unit'"
    systemctl stop "$unit" || die "Failed to stop systemd unit '$unit'"
  fi
done

# ---------------- Mount new disk and remount pool ----------------

if [ "$ALREADY_MOUNTED" -eq 0 ]; then
  log "Mounting $DEVICE_PATH at $MOUNT_POINT"
  mount -- "$MOUNT_POINT" || die "Failed to mount new data disk at $MOUNT_POINT"
  MOUNTED_BY_RUN=1
fi

systemctl daemon-reload || die "systemctl daemon-reload failed"

if findmnt --mountpoint "$POOL_PATH" >/dev/null 2>&1; then
  POOL_WAS_MOUNTED=1
  log "Unmounting mergerfs pool $POOL_PATH"
  umount -- "$POOL_PATH" || die "Failed to unmount mergerfs pool $POOL_PATH"
  POOL_UMOUNTED=1
fi

log "Mounting mergerfs pool $POOL_PATH"
mount -- "$POOL_PATH" || die "Failed to mount mergerfs pool $POOL_PATH"

# Verify the new mount is present and the pool configuration includes it.
findmnt --mountpoint "$MOUNT_POINT" >/dev/null 2>&1 || die "New data disk is not mounted at $MOUNT_POINT after mount step"
findmnt --mountpoint "$POOL_PATH" >/dev/null 2>&1 || die "mergerfs pool $POOL_PATH is not mounted after remount"

fstab_mergerfs_src="$(awk -v mp="$POOL_PATH" '$0 !~ /^[[:space:]]*#/ && NF >= 4 && $2 == mp && ($3 == "fuse.mergerfs" || $3 == "mergerfs") { print $1; exit }' /etc/fstab)"
pool_covered=0
IFS=':' read -r -a active_branches <<<"$fstab_mergerfs_src"
for branch in "${active_branches[@]}"; do
  branch="${branch%/}"
  [ -n "$branch" ] || continue
  if [ "$branch" = "$MOUNT_POINT" ]; then
    pool_covered=1
    break
  fi
  case "$MOUNT_POINT" in
    $branch)
      pool_covered=1
      break
      ;;
  esac
done
[ "$pool_covered" -eq 1 ] || die "New data disk $MOUNT_POINT is not included in mergerfs pool configuration for $POOL_PATH"
[ -d "$POOL_PATH" ] || die "mergerfs pool path $POOL_PATH is not accessible"
log "Verified new data disk $MOUNT_POINT is mounted and included in mergerfs pool $POOL_PATH"

# ---------------- SnapRAID data-disk registration ----------------

snapraid_existing="$(awk -v mp="$MOUNT_POINT" '
  /^[[:space:]]*#/ { next }
  $1 == "data" || $1 == "disk" {
    p = $3
    sub(/\/+$/, "", p)
    if (p == mp) { print $2; exit }
  }
' "$SNAPRAID_CONFIG_PATH")"

if [ -n "$snapraid_existing" ]; then
  log "SnapRAID data disk '$snapraid_existing' already registered for $MOUNT_POINT; skipping"
else
  max_index=0
  while read -r name; do
    [ -n "$name" ] || continue
    if [[ "$name" =~ ^d([0-9]+)$ ]]; then
      n="${BASH_REMATCH[1]}"
      if [ "$n" -gt "$max_index" ]; then
        max_index="$n"
      fi
    fi
  done < <(awk '/^[[:space:]]*#/ { next } ($1 == "data" || $1 == "disk") { print $2 }' "$SNAPRAID_CONFIG_PATH")

  next_index=$((max_index + 1))
  snapraid_name="d${next_index}"
  while awk -v n="$snapraid_name" '/^[[:space:]]*#/ { next } ($1 == "data" || $1 == "disk") && $2 == n { found = 1 } END { exit !found }' "$SNAPRAID_CONFIG_PATH"; do
    next_index=$((next_index + 1))
    snapraid_name="d${next_index}"
  done

  snapraid_line="data ${snapraid_name} ${MOUNT_POINT}/"
  backup_file "$SNAPRAID_CONFIG_PATH"
  log "Registering SnapRAID data disk '$snapraid_name' at $MOUNT_POINT"
  awk -v line="$snapraid_line" '
    { lines[++n] = $0; if ($0 ~ /^[[:space:]]*(data|disk)[[:space:]]+/) last = n }
    END {
      for (i = 1; i <= n; i++) {
        print lines[i]
        if (i == last) print line
      }
      if (last == 0) print line
    }
  ' "$SNAPRAID_CONFIG_PATH" | write_file_preserve "$SNAPRAID_CONFIG_PATH"
fi

# ---------------- Restore services and verify ----------------

log "Restoring previously-running services"
restore_services || die "Failed to restore one or more dependent services"
verify_services_active

SUCCESS=1
log "Provisioning complete: $DEVICE_PATH mounted at $MOUNT_POINT and added to $POOL_PATH"
