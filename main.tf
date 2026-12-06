terraform {
  required_providers {
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "~> 1.49"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "5.28.1"
    }
  }
  required_version = ">= 1.6.0"
}

provider "hcloud" {
  token = var.hcloud_token
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

locals {
  server_keys = nonsensitive(toset(keys(var.servers)))
  # The key files a server uses. A replacement server sets identity to the
  # name of the server it replaces, so it keeps that server's peers and host key.
  identity = { for k in local.server_keys : k => coalesce(nonsensitive(var.servers[k].identity), k) }
  dns_names = {
    for k in local.server_keys : k => nonsensitive(var.servers[k].dns_name)
    if nonsensitive(var.servers[k].dns_name) != null
  }
}

resource "hcloud_ssh_key" "deploy" {
  for_each   = local.server_keys
  name       = "${each.key}-deploy"
  public_key = var.servers[each.key].ssh_public_key
}

resource "hcloud_firewall" "server" {
  for_each = local.server_keys
  name     = "${each.key}-fw"

  # WireGuard UDP
  rule {
    direction  = "in"
    protocol   = "udp"
    port       = "51820"
    source_ips = ["0.0.0.0/0", "::/0"]
  }

  # Allow all outbound (needed for Cloudflare tunnel, apt, etc.)
  rule {
    direction       = "out"
    protocol        = "tcp"
    port            = "any"
    destination_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction       = "out"
    protocol        = "udp"
    port            = "any"
    destination_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction       = "out"
    protocol        = "icmp"
    destination_ips = ["0.0.0.0/0", "::/0"]
  }
}

resource "hcloud_server" "server" {
  for_each     = local.server_keys
  name         = each.key
  server_type  = nonsensitive(var.servers[each.key].server_type)
  image        = "ubuntu-24.04"
  location     = nonsensitive(var.servers[each.key].location)
  firewall_ids = [hcloud_firewall.server[each.key].id]
  ssh_keys     = [hcloud_ssh_key.deploy[each.key].id]

  user_data = templatefile("${path.module}/cloud-init.yaml", {
    wg_server_private_key = var.servers[each.key].wg_server_private_key
    wg_server_address     = var.servers[each.key].wg_server_address
    wg_client_public_key  = var.servers[each.key].wg_client_public_key
    wg_client_allowed_ip  = var.servers[each.key].wg_client_allowed_ip
    telegram_bot_token    = var.servers[each.key].telegram_bot_token
    ssh_public_key        = var.servers[each.key].ssh_public_key
    wg_peers              = try(jsondecode(file("${path.module}/keys/${local.identity[each.key]}-peers.json")), {})
    ssh_host_key          = try(file("${path.module}/keys/${local.identity[each.key]}_ssh_host_ed25519_key"), "")
    ssh_host_key_public   = try(trimspace(file("${path.module}/keys/${local.identity[each.key]}_ssh_host_ed25519_key.pub")), "")
  })

  # A server reads cloud-init only on its first boot, and a change to user_data
  # replaces the server and deletes its disk. Rebuild on purpose with
  # `tofu apply -replace='hcloud_server.server["NAME"]'` after a backup.
  lifecycle {
    ignore_changes = [user_data]
  }
}

# A stable name for the WireGuard endpoint, so a move to a new server changes
# this record and not the configs on every device.
data "cloudflare_zone" "dns" {
  filter = {
    account = {
      id = var.cloudflare_account_id
    }
    name = var.dns_zone
  }
}

resource "cloudflare_dns_record" "server_ipv4" {
  for_each = local.dns_names

  zone_id = data.cloudflare_zone.dns.id
  name    = each.value
  type    = "A"
  content = hcloud_server.server[each.key].ipv4_address
  proxied = false
  ttl     = 60
}

resource "cloudflare_dns_record" "server_ipv6" {
  for_each = local.dns_names

  zone_id = data.cloudflare_zone.dns.id
  name    = each.value
  type    = "AAAA"
  content = hcloud_server.server[each.key].ipv6_address
  proxied = false
  ttl     = 60
}

# Restic repositories of the servers, one prefix per server. Restic deletes old
# snapshots itself, so the bucket has no lifecycle rule.
resource "cloudflare_r2_bucket" "backups" {
  account_id   = var.cloudflare_account_id
  name         = var.backup_bucket
  jurisdiction = "eu"
  location     = "weur"
}
