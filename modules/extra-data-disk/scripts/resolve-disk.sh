#!/usr/bin/env bash
set -euo pipefail

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || die "jq is required to resolve disk metadata"

query="$(cat)"
DISK_SERIAL="$(jq -r '.disk_serial // empty' <<<"$query")"
MOUNT_POINT="$(jq -r '.mount_point // empty' <<<"$query")"
MOUNT_OPTIONS="$(jq -r '.mount_options // empty' <<<"$query")"
SNAPRAID_CONFIG_PATH="$(jq -r '.snapraid_config_path // empty' <<<"$query")"

[ -n "$DISK_SERIAL" ] || die "disk_serial query value is required"

declare -A MATCH_LINKS=()

collect_link() {
  local link="$1" target props serial short wwn fs_uuid dtype
  [ -b "$link" ] || return 0
  target="$(readlink -f -- "$link" 2>/dev/null || true)"
  [ -n "$target" ] && [ -b "$target" ] || return 0

  if command -v lsblk >/dev/null 2>&1; then
    dtype="$(lsblk -dno TYPE -- "$target" 2>/dev/null | head -n1 | tr -d '[:space:]' || true)"
    [ "$dtype" = "disk" ] || return 0
  fi

  props="$(udevadm info --query=property --name="$target" 2>/dev/null || true)"
  serial="$(printf '%s\n' "$props" | sed -n 's/^ID_SERIAL=//p' | head -n1)"
  short="$(printf '%s\n' "$props" | sed -n 's/^ID_SERIAL_SHORT=//p' | head -n1)"
  wwn="$(printf '%s\n' "$props" | sed -n 's/^ID_WWN=//p' | head -n1)"
  fs_uuid="$(printf '%s\n' "$props" | sed -n 's/^ID_FS_UUID=//p' | head -n1)"

  if [ "$DISK_SERIAL" = "$serial" ] || [ "$DISK_SERIAL" = "$short" ] || [ "$DISK_SERIAL" = "$wwn" ] || [ "$DISK_SERIAL" = "$fs_uuid" ]; then
    if [ -z "${MATCH_LINKS[$target]:-}" ]; then
      MATCH_LINKS["$target"]="$link"
    fi
  fi
}

if [ -d /dev/disk/by-id ]; then
  while IFS= read -r link; do
    collect_link "$link"
  done < <(find /dev/disk/by-id -maxdepth 1 -mindepth 1 \( -type l -o -type b \) 2>/dev/null | sort)
fi

if [ -e "/dev/disk/by-uuid/$DISK_SERIAL" ]; then
  collect_link "/dev/disk/by-uuid/$DISK_SERIAL"
fi

mapfile -t MATCH_TARGETS < <(printf '%s\n' "${!MATCH_LINKS[@]}" | sed '/^$/d' | sort)

if [ "${#MATCH_TARGETS[@]}" -eq 0 ]; then
  die "No block device found matching serial/UUID '$DISK_SERIAL'"
fi

if [ "${#MATCH_TARGETS[@]}" -gt 1 ]; then
  die "Ambiguous disk_serial '$DISK_SERIAL': matches multiple block devices (${MATCH_TARGETS[*]})"
fi

device_path="${MATCH_LINKS[${MATCH_TARGETS[0]}]}"

if [ -z "$MOUNT_OPTIONS" ]; then
  [ -n "$SNAPRAID_CONFIG_PATH" ] || die "mount_options is unset and snapraid_config_path is empty; cannot derive existing data-disk mount options"
  [ -r "$SNAPRAID_CONFIG_PATH" ] || die "mount_options is unset and SnapRAID config '$SNAPRAID_CONFIG_PATH' is not readable"
  command -v findmnt >/dev/null 2>&1 || die "findmnt is required to derive mount options from existing data disks"

  mapfile -t DATA_MOUNTS < <(
    awk '
      /^[[:space:]]*#/ { next }
      $1 == "data" || $1 == "disk" {
        p = $3
        sub(/\/+$/, "", p)
        if (p != "") print p
      }
    ' "$SNAPRAID_CONFIG_PATH" | sort -u
  )

  [ "${#DATA_MOUNTS[@]}" -gt 0 ] || die "No existing SnapRAID data disks found in '$SNAPRAID_CONFIG_PATH'; cannot derive mount_options"

  declare -A DERIVED_OPTIONS=()
  new_mp="${MOUNT_POINT%/}"
  for mp in "${DATA_MOUNTS[@]}"; do
    mp="${mp%/}"
    [ -n "$mp" ] || continue
    if [ -n "$new_mp" ] && [ "$mp" = "$new_mp" ]; then
      continue
    fi

    opt=""
    if [ -r /etc/fstab ]; then
      opt="$(awk -v mp="$mp" '$0 !~ /^[[:space:]]*#/ && NF >= 4 && $2 == mp { print $4; exit }' /etc/fstab)"
    fi
    if [ -z "$opt" ]; then
      opt="$(findmnt -n -o OPTIONS --target "$mp" 2>/dev/null || true)"
    fi
    if [ -n "$opt" ]; then
      DERIVED_OPTIONS["$opt"]=1
    fi
  done

  mapfile -t OPTION_LIST < <(printf '%s\n' "${!DERIVED_OPTIONS[@]}" | sed '/^$/d' | sort)
  if [ "${#OPTION_LIST[@]}" -eq 0 ]; then
    die "Unable to derive mount_options: none of the existing SnapRAID data disks has a readable mount entry"
  fi
  if [ "${#OPTION_LIST[@]}" -gt 1 ]; then
    die "Ambiguous mount_options: existing data disks use differing options (${OPTION_LIST[*]}); set mount_options explicitly"
  fi
  MOUNT_OPTIONS="${OPTION_LIST[0]}"
fi

jq -n --arg device_path "$device_path" --arg mount_options "$MOUNT_OPTIONS" \
  '{device_path: $device_path, mount_options: $mount_options}'
