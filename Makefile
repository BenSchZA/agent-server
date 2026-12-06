SERVER ?= agent
# The keys, devices, and backups a server uses. A replacement server for agent
# runs with SERVER=agent2 IDENTITY=agent.
IDENTITY ?= $(SERVER)
SSH_KEY := ~/.ssh/id_server_$(IDENTITY)
KEY_DIR := keys
WG_CONF := $(KEY_DIR)/wg-$(SERVER).conf
DEVICE ?=
WG_DEVICE_CONF = $(KEY_DIR)/wg-$(IDENTITY)-$(DEVICE).conf
WG_PEERS := $(KEY_DIR)/$(IDENTITY)-peers.json
BACKUP_ENV := $(KEY_DIR)/$(IDENTITY)_backup.env

# --- Setup ---

.PHONY: keys
keys: ## Generate WireGuard and SSH keys for SERVER
	@mkdir -p $(KEY_DIR)
	wg genkey | tee $(KEY_DIR)/$(IDENTITY)_server_private.key | wg pubkey > $(KEY_DIR)/$(IDENTITY)_server_public.key
	wg genkey | tee $(KEY_DIR)/$(IDENTITY)_client_private.key | wg pubkey > $(KEY_DIR)/$(IDENTITY)_client_public.key
	ssh-keygen -t ed25519 -f $(SSH_KEY) -N "" -C "deploy@$(SERVER)"
	@echo ""
	@echo "Keys generated for $(SERVER). Add to terraform.tfvars:"
	@echo "  ssh_public_key        = \"$$(cat $(SSH_KEY).pub)\""
	@echo "  wg_server_private_key = \"$$(cat $(KEY_DIR)/$(IDENTITY)_server_private.key)\""
	@echo "  wg_client_public_key  = \"$$(cat $(KEY_DIR)/$(IDENTITY)_client_public.key)\""

.PHONY: init
init: ## Initialize OpenTofu providers
	tofu init

.PHONY: plan
plan: ## Preview infrastructure changes
	tofu plan

.PHONY: deploy
deploy: ## Deploy SERVER
	tofu apply -auto-approve -target='hcloud_ssh_key.deploy["$(SERVER)"]' -target='hcloud_firewall.server["$(SERVER)"]' -target='hcloud_server.server["$(SERVER)"]'
	@echo "Done. Now generate WireGuard client config with: make wg-conf SERVER=$(SERVER)"

.PHONY: wg-conf
wg-conf: ## Generate WireGuard client config for SERVER
	@ENDPOINT=$$(tofu output -json wireguard_endpoints | jq -r '.$(SERVER)'); \
	echo "[Interface]" > $(WG_CONF); \
	echo "PrivateKey = $$(cat $(KEY_DIR)/$(IDENTITY)_client_private.key)" >> $(WG_CONF); \
	echo "Address = 10.0.0.2/24" >> $(WG_CONF); \
	echo "DNS = 1.1.1.1" >> $(WG_CONF); \
	echo "" >> $(WG_CONF); \
	echo "[Peer]" >> $(WG_CONF); \
	echo "PublicKey = $$(cat $(KEY_DIR)/$(IDENTITY)_server_public.key)" >> $(WG_CONF); \
	echo "Endpoint = $$ENDPOINT" >> $(WG_CONF); \
	echo "AllowedIPs = 10.0.0.0/24" >> $(WG_CONF); \
	echo "PersistentKeepalive = 25" >> $(WG_CONF)
	@echo "Written to $(WG_CONF)"

.PHONY: deploy-all
deploy-all: ## Deploy all servers
	tofu apply -auto-approve

.PHONY: destroy
destroy: ## Tear down SERVER
	tofu destroy -auto-approve -target='hcloud_server.server["$(SERVER)"]' -target='hcloud_firewall.server["$(SERVER)"]' -target='hcloud_ssh_key.deploy["$(SERVER)"]'

.PHONY: destroy-all
destroy-all: ## Tear down all infrastructure
	tofu destroy -auto-approve

# --- Devices ---

.PHONY: add-device
add-device: ## Add WireGuard peer device (DEVICE=name, e.g. DEVICE=phone)
	@test -n "$(DEVICE)" || (echo "Usage: make add-device SERVER=$(SERVER) DEVICE=<name>" && exit 1)
	@test -f $(WG_CONF) || (echo "Error: $(WG_CONF) not found. Run 'make wg-conf' first." && exit 1)
	@test ! -f $(WG_DEVICE_CONF) || (echo "Error: $(WG_DEVICE_CONF) already exists." && exit 1)
	@NEXT_IP=$$(ls $(KEY_DIR)/wg-$(IDENTITY)*.conf 2>/dev/null | \
		xargs grep -h '^Address' | \
		sed 's/.*= *10\.0\.0\.\([0-9]*\).*/\1/' | \
		sort -n | tail -1); \
	NEXT_IP=$$((NEXT_IP + 1)); \
	echo "Generating keys for $(DEVICE)..."; \
	wg genkey | tee $(KEY_DIR)/$(IDENTITY)_$(DEVICE)_private.key | wg pubkey > $(KEY_DIR)/$(IDENTITY)_$(DEVICE)_public.key; \
	PUB=$$(cat $(KEY_DIR)/$(IDENTITY)_$(DEVICE)_public.key); \
	SERVER_PUB=$$(cat $(KEY_DIR)/$(IDENTITY)_server_public.key); \
	SERVER_IP=$$(grep '^Endpoint' $(WG_CONF) | sed 's/.*= *\(.*\):.*/\1/'); \
	echo "Adding peer to server (10.0.0.$$NEXT_IP)..."; \
	ssh -o ServerAliveInterval=15 -i $(SSH_KEY) deploy@10.0.0.1 \
		"sudo wg set wg0 peer $$PUB allowed-ips 10.0.0.$$NEXT_IP/32 && \
		 sudo bash -c 'echo -e \"\n[Peer]\nPublicKey = $$PUB\nAllowedIPs = 10.0.0.$$NEXT_IP/32\" >> /etc/wireguard/wg0.conf'"; \
	[ -f $(WG_PEERS) ] || echo '{}' > $(WG_PEERS); \
	jq --arg d "$(DEVICE)" --arg k "$$PUB" --arg ip "10.0.0.$$NEXT_IP/32" '. + {($$d): {public_key: $$k, allowed_ip: $$ip}}' \
		$(WG_PEERS) > $(WG_PEERS).tmp && mv $(WG_PEERS).tmp $(WG_PEERS); \
	echo "[Interface]" > $(WG_DEVICE_CONF); \
	echo "PrivateKey = $$(cat $(KEY_DIR)/$(IDENTITY)_$(DEVICE)_private.key)" >> $(WG_DEVICE_CONF); \
	echo "Address = 10.0.0.$$NEXT_IP/24" >> $(WG_DEVICE_CONF); \
	echo "DNS = 1.1.1.1" >> $(WG_DEVICE_CONF); \
	echo "" >> $(WG_DEVICE_CONF); \
	echo "[Peer]" >> $(WG_DEVICE_CONF); \
	echo "PublicKey = $$SERVER_PUB" >> $(WG_DEVICE_CONF); \
	echo "Endpoint = $$SERVER_IP:51820" >> $(WG_DEVICE_CONF); \
	echo "AllowedIPs = 10.0.0.0/24" >> $(WG_DEVICE_CONF); \
	echo "PersistentKeepalive = 25" >> $(WG_DEVICE_CONF)
	@echo ""
	@echo "Written to $(WG_DEVICE_CONF)"
	@echo ""
	@if command -v qrencode >/dev/null 2>&1; then \
		qrencode -t ansiutf8 < $(WG_DEVICE_CONF); \
	else \
		echo "Install qrencode to display QR code: brew install qrencode"; \
	fi

.PHONY: remove-device
remove-device: ## Remove WireGuard peer device (DEVICE=name)
	@test -n "$(DEVICE)" || (echo "Usage: make remove-device SERVER=$(SERVER) DEVICE=<name>" && exit 1)
	@test -f $(KEY_DIR)/$(IDENTITY)_$(DEVICE)_public.key || (echo "Error: device keys not found." && exit 1)
	@PUB=$$(cat $(KEY_DIR)/$(IDENTITY)_$(DEVICE)_public.key); \
	echo "Removing peer from server..."; \
	ssh -o ServerAliveInterval=15 -i $(SSH_KEY) deploy@10.0.0.1 \
		"sudo wg set wg0 peer $$PUB remove && \
		 sudo sed -i '/$$PUB/,+1d' /etc/wireguard/wg0.conf"
	@if [ -f $(WG_PEERS) ]; then jq 'del(.["$(DEVICE)"])' $(WG_PEERS) > $(WG_PEERS).tmp && mv $(WG_PEERS).tmp $(WG_PEERS); fi
	@rm -f $(KEY_DIR)/$(IDENTITY)_$(DEVICE)_private.key $(KEY_DIR)/$(IDENTITY)_$(DEVICE)_public.key $(WG_DEVICE_CONF)
	@echo "Device $(DEVICE) removed."

.PHONY: show-qr
show-qr: ## Show QR code for device config (DEVICE=name)
	@test -n "$(DEVICE)" || (echo "Usage: make show-qr SERVER=$(SERVER) DEVICE=<name>" && exit 1)
	@test -f $(WG_DEVICE_CONF) || (echo "Error: $(WG_DEVICE_CONF) not found." && exit 1)
	@qrencode -t ansiutf8 < $(WG_DEVICE_CONF)

# --- Connect ---

.PHONY: vpn-up
vpn-up: ## Connect WireGuard VPN for SERVER
	sudo wg-quick up $(CURDIR)/$(WG_CONF)

.PHONY: vpn-down
vpn-down: ## Disconnect WireGuard VPN for SERVER
	sudo wg-quick down $(CURDIR)/$(WG_CONF)

.PHONY: vpn-status
vpn-status: ## Show WireGuard connection status
	sudo wg show

.PHONY: mosh
mosh: ## Mosh into SERVER as deploy (admin)
	mosh --ssh="ssh -i $(SSH_KEY)" deploy@10.0.0.1

.PHONY: ssh
ssh: ## SSH into SERVER as the agent user (forwards SSH agent)
	ssh -A -i $(SSH_KEY) agent@10.0.0.1

.PHONY: status
status: ## Check cloud-init status on SERVER
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "cloud-init status"

.PHONY: logs
logs: ## View Claude service logs on SERVER
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "sudo journalctl -u claude -f"

.PHONY: reset-hostkey
reset-hostkey: ## Remove old SSH host key (after rebuild)
	ssh-keygen -R 10.0.0.1

# --- Backups ---

.PHONY: backup-setup
backup-setup: ## Install restic and the daily backup timer on SERVER
	@test -f $(BACKUP_ENV) || (echo "Error: $(BACKUP_ENV) not found. See README, Backups." && exit 1)
	scp -i $(SSH_KEY) backup/agent-backup backup/agent-backup.service backup/agent-backup.timer deploy@10.0.0.1:/tmp/
	scp -i $(SSH_KEY) $(BACKUP_ENV) deploy@10.0.0.1:/tmp/backup.env
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "sudo bash -s" < backup/install.sh

.PHONY: backup
backup: ## Run a backup on SERVER now and show its log
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "sudo systemctl start agent-backup.service; sudo journalctl -u agent-backup.service -n 40 --no-pager"

.PHONY: backup-list
backup-list: ## List the backup snapshots of SERVER
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "sudo bash -c 'set -a; . /etc/agent-backup.env; RESTIC_CACHE_DIR=/var/cache/restic restic snapshots'"

# --- Monitoring ---

.PHONY: deploy-monitoring
deploy-monitoring: ## Sync Grafana/Prometheus stack to the server and start it
	rsync -av --delete -e "ssh -i $(SSH_KEY)" \
		docker-compose.monitoring.yaml monitoring \
		deploy@10.0.0.1:/home/deploy/monitoring-stack/
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "\
		mkdir -p /home/deploy/monitoring-stack && \
		cd /home/deploy/monitoring-stack && \
		[ -f .env ] || cp /home/deploy/.env .env 2>/dev/null || true && \
		docker compose -f docker-compose.monitoring.yaml pull && \
		docker compose -f docker-compose.monitoring.yaml up -d"

.PHONY: monitoring-logs
monitoring-logs: ## Tail logs from the monitoring stack
	ssh -i $(SSH_KEY) deploy@10.0.0.1 \
		"cd /home/deploy/monitoring-stack && docker compose -f docker-compose.monitoring.yaml logs -f --tail=100"

.PHONY: monitoring-restart
monitoring-restart: ## Restart the monitoring stack (pick up config changes)
	ssh -i $(SSH_KEY) deploy@10.0.0.1 \
		"cd /home/deploy/monitoring-stack && docker compose -f docker-compose.monitoring.yaml restart"

.PHONY: monitoring-down
monitoring-down: ## Stop the monitoring stack
	ssh -i $(SSH_KEY) deploy@10.0.0.1 \
		"cd /home/deploy/monitoring-stack && docker compose -f docker-compose.monitoring.yaml down"

.PHONY: grafana
grafana: ## Open Grafana over the WireGuard tunnel (http://localhost:3030)
	@echo "Grafana binds to 127.0.0.1:3030 on the server."
	@echo "Over WireGuard, reach it via SSH port-forward:"
	@echo "  ssh -i $(SSH_KEY) -L 3030:127.0.0.1:3030 deploy@10.0.0.1"
	@echo "Then open http://localhost:3030 (user: admin)."

# --- Orca ---

.PHONY: orca-status
orca-status: ## Check the Orca runtime service status
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "systemctl status orca-serve --no-pager"

.PHONY: orca-logs
orca-logs: ## Tail Orca runtime logs
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "sudo journalctl -u orca-serve -f"

.PHONY: orca-pair
orca-pair: ## Restart Orca runtime and show the mobile pairing QR/link
	ssh -i $(SSH_KEY) deploy@10.0.0.1 "sudo systemctl restart orca-serve && sudo journalctl -u orca-serve -f -n 50"

# Targets for services kept out of this repository, if private/ exists.
-include private/Makefile

# --- Help ---

.PHONY: help
help: ## Show this help (use SERVER=name to target a server)
	@grep -hE '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "  Current SERVER=$(SERVER)"

.DEFAULT_GOAL := help
