# Agent Server

Secure Hetzner Cloud servers provisioned with OpenTofu. Supports multiple named servers from a single config. Zero exposed ports except WireGuard VPN. All web traffic routes through a Cloudflare Tunnel. Runs Claude Code with optional Telegram plugin as a persistent service via tmux.

## Architecture

```
Telegram ──► Claude Code (Telegram plugin) ──► tools / local services
Internet  ──► Cloudflare Tunnel ──► cloudflared container ──► local services
You       ──► WireGuard VPN (UDP 51820) ──► SSH (VPN-only)
```

- **Server**: Hetzner CAX11 (ARM64), 2 vCPU, 4GB RAM, 40GB SSD, Ubuntu 24.04
- **Region**: nbg1 (Nuremberg, eu-central)
- **Firewall**: All inbound blocked except WireGuard UDP/51820
- **SSH**: Bound to WireGuard interface only, root login disabled, password auth off
- **Users**: `deploy` (admin: sudo, rootful Docker) and `agent` (no sudo, no docker group)
- **Docker**: Rootful daemon for `deploy` (cloudflared stack); rootless daemon for `agent`, containers run in a user namespace
- **Claude Code**: Native install (`/home/agent/.local/bin/claude`), runs unprivileged in tmux via systemd with Telegram channel
- **fail2ban**: Enabled with SSH jail
- **Automatic security updates**: Enabled via unattended-upgrades

## Prerequisites

- [OpenTofu](https://opentofu.org/) >= 1.6
- [WireGuard](https://www.wireguard.com/install/) client and tools (`brew install wireguard-tools`)
- [Mosh](https://mosh.org/) (`brew install mosh`)
- Hetzner Cloud API token ([generate one](https://console.hetzner.cloud/projects))

## Quick reference

All commands accept `SERVER=name` (defaults to `agent`).

```
make help
```

| Command | Description |
|---|---|
| `make keys SERVER=name` | Generate WireGuard and SSH keys |
| `make init` | Initialize OpenTofu providers |
| `make plan` | Preview infrastructure changes |
| `make deploy SERVER=name` | Deploy a single server |
| `make deploy-all` | Deploy all servers |
| `make wg-conf SERVER=name` | Generate WireGuard client config |
| `make destroy SERVER=name` | Tear down a single server |
| `make destroy-all` | Tear down all infrastructure |
| `make vpn-up SERVER=name` | Connect WireGuard VPN |
| `make vpn-down SERVER=name` | Disconnect WireGuard VPN |
| `make vpn-status` | Show WireGuard connection status |
| `make mosh SERVER=name` | Mosh into the server as `deploy` (admin) |
| `make ssh SERVER=name` | SSH into the server as `agent` (forwards SSH agent) |
| `make reset-hostkey` | Remove stale SSH host key (after rebuild) |
| `make status SERVER=name` | Check cloud-init provisioning status |
| `make logs SERVER=name` | View Claude service logs |
| `make orca-status SERVER=name` | Check the Orca runtime service |
| `make orca-logs SERVER=name` | Tail Orca runtime logs |
| `make orca-pair SERVER=name` | Show the Orca mobile pairing QR/link |
| `make backup-setup SERVER=name` | Install restic and the daily backup timer |
| `make backup SERVER=name` | Run a backup now |
| `make backup-list SERVER=name` | List backup snapshots |

## Setup

### 1. Generate keys

```bash
make keys SERVER=myserver
```

Generates WireGuard key pairs (in `keys/`) and an SSH key (`~/.ssh/id_server_myserver`). Prints the values to paste into `terraform.tfvars`.

### 2. Configure variables

```bash
cp terraform.tfvars.example terraform.tfvars
```

Add your server to the `servers` map in `terraform.tfvars`:

```hcl
hcloud_token          = "your-hetzner-api-token"
cloudflare_api_token  = "your-cloudflare-api-token"
cloudflare_account_id = "your-cloudflare-account-id"
dns_zone              = "example.com"

servers = {
  myserver = {
    ssh_public_key        = "ssh-ed25519 AAAA... deploy@myserver"
    wg_server_private_key = "<from make keys output>"
    wg_client_public_key  = "<from make keys output>"
    telegram_bot_token    = "123456789:AAHfiqksKZ8..."  # optional, leave "" to skip
    server_type           = "cax11"
    location              = "nbg1"
    dns_name              = "myserver.example.com"
  }
}
```

Each server uses WireGuard address `10.0.0.1/24` by default. Override per server with `wg_server_address` and `wg_client_allowed_ip` if needed.

`dns_name` creates a DNS-only A and AAAA record in `dns_zone`. The WireGuard configs use this name as the endpoint, so a move to a new server changes the record and not the configs on your devices. The Cloudflare token needs DNS Edit on that zone and Workers R2 Storage Edit for the backup bucket.

A server reads `cloud-init.yaml` only on its first boot. OpenTofu ignores later changes to it, because applying them would replace the server and delete its disk. Rebuild on purpose with `tofu apply -replace='hcloud_server.server["myserver"]'`, after a backup.

### 3. Deploy

```bash
make init
make deploy SERVER=myserver
make wg-conf SERVER=myserver
```

### 4. Connect

```bash
make vpn-up SERVER=myserver
make status SERVER=myserver   # wait for cloud-init to finish (~3-4 min)
make mosh SERVER=myserver
```

If you get a host key warning after a rebuild, run `make reset-hostkey` first.

Since all servers share the same WireGuard IP (`10.0.0.1`), disconnect from one before connecting to another:

```bash
make vpn-down SERVER=oldserver
make vpn-up SERVER=newserver
```

### 5. Authenticate Claude Code (on server)

Connect as the agent user and run Claude once interactively:

```bash
make ssh SERVER=myserver
claude
```

Claude prints an OAuth URL — open it in your local browser and authorize. The token is saved to `~/.claude/` and persists across sessions. Exit Claude after authenticating (`/exit`).


### 7. Start Cloudflare Tunnel (on server, optional)

```bash
cp ~/.env.example ~/.env
# Edit ~/.env with your Cloudflare Tunnel token
docker compose up -d
```

### 8. Start Claude service (on server)

The service runs Claude in a tmux session (as the `agent` user) so it has a TTY. Start it as `deploy` (`make mosh`):

```bash
sudo systemctl start claude
sudo systemctl status claude
```

Attach to see the running session (as the `agent` user, via `make ssh`):

```bash
TERM=xterm-256color tmux attach -t claude
```

Detach with `Ctrl+B` then `D`.

### 9. Pair Telegram (optional)

Requires a `telegram_bot_token` in `terraform.tfvars`.

1. DM your bot on Telegram — it replies with a 6-character pairing code
2. In a separate session (`make ssh`), run `claude` then `/telegram:access pair <code>`
3. Lock down access: `/telegram:access policy allowlist`

## Managing the Claude service

```bash
# View logs locally
make logs SERVER=myserver

# On the server as deploy (make mosh):
sudo systemctl start claude
sudo systemctl stop claude
sudo systemctl restart claude

# Attach to the tmux session as agent (make ssh):
TERM=xterm-256color tmux attach -t claude
# Detach: Ctrl+B then D
```

## Agent privileges

The `agent` user runs without sudo or docker group membership; `deploy` is the admin account. What the agent can do without root:

- Install language-level dependencies — Node (nvm), Bun, npm/bun/pip packages — all under `/home/agent`
- Run containers via its rootless Docker daemon (`DOCKER_HOST=unix:///run/user/1001/docker.sock`); the daemon and all containers run in a user namespace with no root on the host

Common build tools (`build-essential`, `python3-venv`, `sqlite3`) are pre-installed by cloud-init. Everything root-level — apt packages, systemd units, UFW, WireGuard, the cloudflared stack — is admin work as `deploy` via `make mosh`.

## Orca remote runtime (mobile pairing)

cloud-init installs [Orca](https://www.onorca.dev/docs/remote-servers) from the latest GitHub release `.deb` and runs a headless runtime as the `agent` user (`orca-serve.service`), bound to `10.0.0.1:6768` — reachable only over WireGuard.

Pair a device:

1. Enable WireGuard on the device.
2. `make orca-pair` — restarts the runtime and tails its log with the mobile pairing QR/URL.
3. In the Orca app: **Pair** → scan the QR (or paste the URL).

The pairing code is deterministic (derived from `~/.config/orca/orca-e2ee-keypair.json` on the server), so it stays constant across restarts. A server rebuild regenerates the keypair — devices must re-pair.

Orca-spawned terminals run as `agent`, with rootless Docker available via the `DOCKER_HOST` set in the unit.

## Adding a new server

1. `make keys SERVER=newserver`
2. Paste the output into `terraform.tfvars` as a new entry in the `servers` map
3. `make deploy SERVER=newserver`
4. `make wg-conf SERVER=newserver`
5. `make vpn-up SERVER=newserver`
6. `make ssh SERVER=newserver` — authenticate Claude (`claude`, then the OAuth URL)

## Backups

The state that cloud-init cannot recreate is backed up every night at about 03:30 UTC to a restic repository in the R2 bucket `agent-server-backups` (EU jurisdiction). Restic encrypts it with the password in `keys/SERVER_restic_password`. Store that password in a password manager: without it, the backups cannot be read.

`backup/agent-backup` backs up:

- `/home`, without caches, `node_modules`, and installed toolchains
- a `pg_dumpall` of every running Postgres container
- the Docker volumes, without Postgres data files and the monitoring stack's metrics and logs
- `/etc/wireguard`, `/etc/systemd/system`, and the crontabs

It keeps 7 daily, 4 weekly, and 6 monthly snapshots.

To set up backups on a server, create `keys/SERVER_backup.env`:

```bash
RESTIC_REPOSITORY=s3:https://<account-id>.eu.r2.cloudflarestorage.com/agent-server-backups/SERVER
RESTIC_PASSWORD=<contents of keys/SERVER_restic_password>
AWS_ACCESS_KEY_ID=<R2 API token access key ID>
AWS_SECRET_ACCESS_KEY=<R2 API token secret access key>
```

The R2 API token needs Object Read & Write on `agent-server-backups` only. Then run `make backup-setup SERVER=name` and `make backup SERVER=name`.

## Moving to another server

These parts of the server stay the same on a rebuild, so devices keep working without changes:

- the WireGuard endpoint name (`dns_name`)
- the WireGuard peers that `make add-device` added (`keys/SERVER-peers.json`)
- the SSH host key (`keys/SERVER_ssh_host_ed25519_key`)

`cloud-init.yaml` installs the right Orca package for arm64 and amd64.

A new server for `agent` gets its own name, because Hetzner server names are unique. It sets `identity = "agent"`, so it uses the keys, peers, host key, and backups of `agent`. Run its make targets with `SERVER=agent2 IDENTITY=agent`.

The order of the move:

1. Copy the `agent` entry in `terraform.tfvars` to `agent2`. Set `identity = "agent"`, the new `server_type` and `location`, and remove `dns_name`.
2. `make deploy SERVER=agent2`, then `make wg-conf SERVER=agent2 IDENTITY=agent`. This config points at the new server's IP.
3. On `agent`, stop `claude` and `orca-serve`, then run `make backup SERVER=agent`.
4. `make vpn-down SERVER=agent`, `make vpn-up SERVER=agent2`, then `make status SERVER=agent2 IDENTITY=agent` until cloud-init is done.
5. `make backup-setup SERVER=agent2 IDENTITY=agent`. On `agent2`, as root, restore the files with `restic restore latest --host agent --tag files --include /home --target /`, after you load `/etc/agent-backup.env` as `make backup-list` does. Restore the Postgres dumps (tag `postgres`) into their containers by hand.
6. Check the files, then start `orca-serve` and `claude` on `agent2`.
7. Move `dns_name` from `agent` to `agent2` in `terraform.tfvars` and run `tofu apply`. Reconnect with `make vpn-up SERVER=agent`, which uses the DNS name.
8. Power off `agent` and keep it for a week, then `make destroy SERVER=agent`.

The restore in step 5 has not been tested yet.

## Private additions

The Makefile includes `private/Makefile` if it exists. Git ignores `private/`, so you can keep services there that you do not want in this repository, such as a file sync service or personal cron jobs. Install them after cloud-init with scripts that run over SSH, as `make backup-setup` does. `private/` can be its own private git repository.

## Giving Claude access to a GitHub repo

Forward your laptop's SSH agent so the server authenticates to GitHub with your local key. Nothing is stored server-side.

1. Make sure your GitHub key is loaded in your local agent:

   ```bash
   ssh-add -l                 # list loaded keys
   ssh-add ~/.ssh/id_ed25519  # load if missing
   ```

2. Connect as the agent user with forwarding enabled:

   ```bash
   make ssh SERVER=myserver
   # runs: ssh -A -i ~/.ssh/id_server_myserver agent@10.0.0.1
   ```

3. Verify on the server:

   ```bash
   ssh -T git@github.com
   ```

Use SSH remotes (`git@github.com:user/repo.git`) — forwarding doesn't authenticate the `gh` CLI or HTTPS remotes.

Caveats:

- The forwarded agent socket exists only for the duration of the SSH session. `claude.service` runs without a forwarded agent, so unattended git operations require a deploy key or PAT on the server.
- `make mosh` does not carry the agent: mosh uses SSH only to bootstrap, then switches to its own UDP transport, which closes the forwarded socket. `make ssh` is a plain SSH session and does.
- While a forwarded session is open, processes running as `agent` (including the unattended agent service) or as root can use the socket to authenticate with your key. Disconnect when finished.

## Files

| File | Purpose |
|---|---|
| `Makefile` | Setup, connect, and teardown commands (`SERVER=name`) |
| `main.tf` | Servers, firewalls, SSH keys, DNS records, and the backup bucket |
| `variables.tf` | Input variables (`servers` map) |
| `outputs.tf` | Server IPs and WireGuard endpoints (per server) |
| `cloud-init.yaml` | Server provisioning (WireGuard, Docker, Claude Code, GitHub CLI, Bun, SSH, fail2ban, UFW) |
| `terraform.tfvars` | Server configurations and API tokens (gitignored) |
| `keys/` | WireGuard keys and client configs, peers, SSH host key, backup credentials (gitignored) |
| `backup/` | Backup script, systemd units, and installer for `make backup-setup` |
| `private/` | Your own Makefile targets and scripts (gitignored, optional) |

## Teardown

```bash
make vpn-down SERVER=myserver
make destroy SERVER=myserver

# Or tear down everything:
make destroy-all
```
