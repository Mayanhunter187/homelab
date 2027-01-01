locals {
  k8s_servers = {
    k8s01 = { number = 1, vm_id = 110, ip = "172.16.250.11" }
    k8s02 = { number = 2, vm_id = 111, ip = "172.16.250.12" }
    k8s03 = { number = 3, vm_id = 112, ip = "172.16.250.13" }
  }
}

# The VM used to be a single resource named k8s01; this tells Terraform it's
# the same VM under its new address, so it isn't destroyed and recreated.
moved {
  from = proxmox_virtual_environment_vm.k8s01
  to   = proxmox_virtual_environment_vm.k8s["k8s01"]
}

resource "proxmox_virtual_environment_vm" "k8s" {
  for_each = local.k8s_servers

  node_name     = "pve01"
  vm_id         = each.value.vm_id
  name          = each.key
  description   = "k3s server ${each.value.number} - managed by Terraform"
  tags          = ["terraform", "k3s", "server"]
  bios          = "ovmf"
  scsi_hardware = "virtio-scsi-single"
  on_boot       = true

  # Never reboot the nodes as part of an apply: it would take all three etcd
  # members down together. Restart them one at a time instead.
  reboot_after_update = false

  clone {
    vm_id = 9000
    full  = true
  }

  cpu {
    cores = 4
    type  = "host"
  }

  memory {
    dedicated = 8192
  }

  agent {
    enabled = true
    trim    = true
  }

  # System disk (holds etcd) on the NVMe pool since 2026-12-03; the SATA SSD
  # was too slow for etcd while other VMs wrote to it.
  disk {
    datastore_id = "nvme0"
    interface    = "scsi0"
    size         = 40
    iothread     = true
    discard      = "on"
    ssd          = true
  }

  # Longhorn's data disk, on the HDD pool (pool0) through the k8s-bulk storage.
  # Left out of Proxmox backups; Longhorn volumes get their own backups.
  disk {
    datastore_id = "k8s-bulk"
    interface    = "scsi1"
    size         = 80
    iothread     = true
    discard      = "on"
    backup       = false
  }
  # Longhorn's fast disk, on the NVMe pool, for volumes that need quick writes
  # (Prometheus). Storage class longhorn-nvme picks it by its tag "nvme".
  # Capped (MB/s) because it shares one NVMe with etcd: after a node reboot
  # Longhorn resyncs its copies, and at full speed that stalled etcd's writes
  # for 8s+ and made k3s exit.
  disk {
    datastore_id = "nvme0"
    interface    = "scsi2"
    size         = 80
    iothread     = true
    discard      = "on"
    ssd          = true
    backup       = false

    speed {
      read  = 50
      write = 30
    }
  }

  network_device {
    bridge  = "vmbr0"
    vlan_id = 250
  }

  initialization {
    datastore_id = "local-zfs"

    ip_config {
      ipv4 {
        address = "${each.value.ip}/24"
        gateway = "172.16.250.1"
      }
    }

    dns {
      servers = ["172.16.250.1"]
      domain  = "lunartech.cloud"
    }
  }
}