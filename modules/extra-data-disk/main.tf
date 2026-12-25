locals {
  disk_serial         = trimspace(var.disk_serial)
  mount_point         = var.mount_point == "/" ? var.mount_point : trimsuffix(var.mount_point, "/")
  pool_path           = trimsuffix(var.pool_path, "/")
  mount_options_input = var.mount_options != null ? trimspace(var.mount_options) : ""
  services_json       = jsonencode(var.services_to_stop)

  triggers = sha256(jsonencode({
    disk_serial          = local.disk_serial
    mount_point          = local.mount_point
    filesystem_type      = var.filesystem_type
    mount_options        = local.mount_options_input
    pool_path            = local.pool_path
    services_to_stop     = var.services_to_stop
    snapraid_config_path = var.snapraid_config_path
  }))
}

data "external" "resolve_disk" {
  program = ["bash", "${path.module}/scripts/resolve-disk.sh"]

  query = {
    disk_serial          = local.disk_serial
    mount_point          = local.mount_point
    mount_options        = local.mount_options_input
    snapraid_config_path = var.snapraid_config_path
  }

  working_dir = path.module
}

resource "terraform_data" "provision" {
  triggers_replace = sha256(jsonencode([
    local.triggers,
    data.external.resolve_disk.result["device_path"],
    data.external.resolve_disk.result["mount_options"],
  ]))

  depends_on = [data.external.resolve_disk]

  provisioner "local-exec" {
    command     = "bash \"${path.module}/scripts/provision-disk.sh\""
    working_dir = path.module

    environment = {
      DISK_SERIAL          = local.disk_serial
      DEVICE_PATH          = data.external.resolve_disk.result["device_path"]
      MOUNT_POINT          = local.mount_point
      FILESYSTEM_TYPE      = var.filesystem_type
      MOUNT_OPTIONS        = data.external.resolve_disk.result["mount_options"]
      POOL_PATH            = local.pool_path
      SNAPRAID_CONFIG_PATH = var.snapraid_config_path
      SERVICES_TO_STOP     = local.services_json
    }
  }
}
