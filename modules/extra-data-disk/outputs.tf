output "device_path" {
  description = "Stable resolved device path for the disk (e.g. /dev/disk/by-id/...)."
  value       = data.external.resolve_disk.result["device_path"]
}

output "mount_point" {
  description = "Mount point of the new data disk."
  value       = local.mount_point
}

output "filesystem_type" {
  description = "Filesystem type provisioned on the disk (default btrfs)."
  value       = var.filesystem_type
}

output "mount_options" {
  description = "Mount options applied to the new data disk."
  value       = data.external.resolve_disk.result["mount_options"]
}

output "pool_path" {
  description = "mergerfs pool path (/mnt/pool)."
  value       = local.pool_path
}

output "services_restarted" {
  description = "Services stopped and restored to their prior running state around the remount."
  value       = var.services_to_stop
}
