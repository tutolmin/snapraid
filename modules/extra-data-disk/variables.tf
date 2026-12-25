variable "disk_serial" {
  description = "Stable unique disk identifier (serial or UUID) used to locate the disk instead of a kernel device letter."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.:-]+$", var.disk_serial)) && !startswith(var.disk_serial, "/dev/")
    error_message = "disk_serial must be a non-empty serial or UUID and must not be a /dev/ device path."
  }
}

variable "mount_point" {
  description = "Directory where the new data disk is mounted."
  type        = string

  validation {
    condition     = can(regex("^/[A-Za-z0-9_./-]+$", var.mount_point)) && var.mount_point != "/" && !can(regex("\\.\\.", var.mount_point))
    error_message = "mount_point must be an absolute path other than '/', without whitespace or '..' segments."
  }
}

variable "filesystem_type" {
  description = "Filesystem to create on the disk; defaults to the data-disk filesystem btrfs."
  type        = string
  default     = "btrfs"

  validation {
    condition     = contains(["btrfs", "ext4", "xfs"], var.filesystem_type)
    error_message = "filesystem_type must be one of: btrfs, ext4, xfs."
  }
}

variable "mount_options" {
  description = "Mount options applied to the new disk. When null, options are derived from existing data-disk mount entries and the module fails clearly if no reference entry exists."
  type        = string
  default     = null

  validation {
    condition     = var.mount_options == null || (length(trimspace(var.mount_options)) > 0 && can(regex("^[A-Za-z0-9_=.,:-]+$", var.mount_options)))
    error_message = "mount_options must be null or a comma-separated safe mount option string (letters, digits, underscore, equals, dot, comma, colon, hyphen)."
  }
}

variable "pool_path" {
  description = "mergerfs pool path that the new data disk is added to."
  type        = string
  default     = "/mnt/pool"

  validation {
    condition     = can(regex("^/[A-Za-z0-9_./-]+$", var.pool_path)) && var.pool_path != "/" && !can(regex("\\.\\.", var.pool_path))
    error_message = "pool_path must be an absolute path other than '/', without whitespace or '..' segments."
  }
}

variable "services_to_stop" {
  description = "Dependent services stopped before remounting the pool and restored afterwards (transmission is handled as a Docker container, nfs as the host NFS service)."
  type        = list(string)
  default     = ["transmission", "nfs"]

  validation {
    condition     = length(var.services_to_stop) > 0 && alltrue([for s in var.services_to_stop : can(regex("^[A-Za-z0-9_.@-]+$", s))])
    error_message = "services_to_stop must be a non-empty list of valid service/container names."
  }
}

variable "snapraid_config_path" {
  description = "Existing SnapRAID configuration file where the new data disk is registered."
  type        = string
  default     = "/etc/snapraid.conf"

  validation {
    condition     = can(regex("^/[A-Za-z0-9_./-]+$", var.snapraid_config_path)) && !can(regex("\\.\\.", var.snapraid_config_path))
    error_message = "snapraid_config_path must be an absolute path without whitespace or '..' segments."
  }
}
