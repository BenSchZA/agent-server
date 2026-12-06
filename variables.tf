variable "hcloud_token" {
  description = "Hetzner Cloud API token"
  type        = string
  sensitive   = true
}

variable "servers" {
  description = "Map of server configurations keyed by server name"
  type = map(object({
    ssh_public_key        = string
    wg_server_private_key = string
    wg_server_address     = optional(string, "10.0.0.1/24")
    wg_client_public_key  = string
    wg_client_allowed_ip  = optional(string, "10.0.0.2/32")
    telegram_bot_token    = optional(string, "")
    server_type           = optional(string, "cax11")
    location              = optional(string, "nbg1")
    dns_name              = optional(string)
    identity              = optional(string)
  }))
  sensitive = true
}

variable "cloudflare_api_token" {
  description = "Cloudflare API token with Account: Workers R2 Storage Edit; Zone: DNS Edit, Zone Read on dns_zone."
  type        = string
  sensitive   = true
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID that owns dns_zone and the backup bucket."
  type        = string
}

variable "dns_zone" {
  description = "Cloudflare zone of the servers' dns_name records, such as example.com."
  type        = string
}

variable "backup_bucket" {
  description = "R2 bucket, in the EU jurisdiction, for the restic repositories."
  type        = string
  default     = "agent-server-backups"
}
