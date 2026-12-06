output "server_ips" {
  description = "Public IPs of the servers (use for WireGuard endpoints)"
  value       = { for k, v in hcloud_server.server : k => v.ipv4_address }
}

output "server_ipv6s" {
  description = "IPv6 addresses of the servers"
  value       = { for k, v in hcloud_server.server : k => v.ipv6_address }
}

output "wireguard_endpoints" {
  description = "WireGuard endpoints for client configs: the dns_name if the server has one, else its IP"
  value       = { for k, v in hcloud_server.server : k => "${lookup(local.dns_names, k, v.ipv4_address)}:51820" }
}
