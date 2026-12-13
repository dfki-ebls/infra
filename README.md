# DFKI EBLS Infrastructure

NixOS configurations of the hosts in `hosts/<name>`, built on the option modules in `options` and the base config in `modules`.

| Host     | Purpose                                                           |
| -------- | ----------------------------------------------------------------- |
| `raise`  | Proxmox VM serving the RAISE website, Rauthy, Hivegent and RAGold |
| `pythia` | Bare-metal vLLM inference server                                  |

```bash
# local VM of a host for testing, connect with ssh
nix run .#raise-vm
ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -A -p 2222 127.0.0.1
# raise's Proxmox image
nix build .#raise-image
# installer ISO for bare-metal hosts
nix build .#legacyPackages.x86_64-linux.installer.iso-installer
# rebuild on a host, which picks the configuration of its hostname
sudo nixos-rebuild --flake github:dfki-ebls/infra --refresh switch
```

On macOS, the VM of raise needs `sandbox = false`, since its sandbox profile exceeds 64 KiB.
Every host upgrades itself nightly and reboots between 04:00 and 05:00 if needed.

## Secrets

Secrets are systemd credentials in `/etc/credstore`, readable by root only.
Those listed in `custom.credstore` are generated on first start, provision any other one by hand and restart its service:

```bash
sudo sh -c 'umask 077; systemd-ask-password -n "secret:" > /etc/credstore/<name>'
```

Back up the generated keys, since losing them loses data:
`rauthy.secrets` encrypts Rauthy's data, `hivegent.TRANSPARENCY__SECRET_KEY` signs Hivegent's reports, and pythia's `llmhop.watermark-key.vllm` is needed to detect watermarked text.

## raise

### VPN allowlist

The `vpnOnly` vhosts (`rauthy`, `hivegent`) answer 403 to everyone but loopback and the `client_ip` entries in `/etc/caddy/vpn.d/*.caddy`, which live only on the server:

```caddy
client_ip 192.0.2.0/24
client_ip 198.51.100.7
```

Apply changes with `sudo systemctl restart caddy`.

### Rauthy

The SMTP password is kept in `/etc/rauthy/rauthy.env`:

```bash
sudo sh -c 'umask 077; printf "SMTP_PASSWORD=%s\n" "$(systemd-ask-password -n "SMTP password:")" > /etc/rauthy/rauthy.env'
sudo systemctl restart rauthy
```

### Hivegent

The backend reaches only local services at `127.0.0.1` and the Pythia address.
The systemd allowlist covers whole addresses, including every port on each.
Keep forwarding proxies off those addresses.
The separate downloader uses its own proxy at `127.0.0.2` and the backend sees the downloaded models read-only.
Pythia handles prompts, images and retrieval requests.
Signed-in clients receive replies and can export them to RAGold.
Keep logs on the hosts and restrict access to authorized operators.

Hivegent uses the models of pythia with its own llmhop key:

```bash
# on pythia
sudo llmhop key create hivegent
# on raise
sudo sh -c 'umask 077; systemd-ask-password -n "pythia key:" > /etc/credstore/hivegent.LLM__PROVIDERS__PYTHIA__API_KEY'
sudo systemctl restart hivegent-backend
```

Take a [backup](#backup) before upgrading, since its migrations cannot be reverted.
`sudo hivegent-manage reset factory` wipes all data, `workspace`, `database`, `user <id>`, and `group <id>` reset parts of it.

For machine access, create a confidential Rauthy client `hivegent-integration` with only the `client_credentials` flow, EdDSA tokens, and the scope `openid`.
Its tokens act on the namespace `user:hivegent-integration`:

```bash
token=$(xh -f POST https://sso.<domain>/auth/v1/oidc/token grant_type=client_credentials client_id=hivegent-integration client_secret=<secret> | jq -r .access_token)
xh https://hivegent.<domain>/api/v1/directories/~ -A bearer -a "$token"
```

### Backup

```bash
sudo systemctl stop hivegent-backend
sudo systemctl start postgresqlBackup-{hivegent,rauthy}
sudo install -d -m 0700 /root/backups
sudo tar --zstd -cpf /root/backups/raise.tar.zst --exclude=.cache --exclude=.transient -C / \
  var/backup/postgresql var/lib/private etc/credstore etc/rauthy etc/caddy/vpn.d
sudo systemctl start hivegent-backend
```

The archive contains user data and secrets.
Encrypt it on Raise before transferring it to approved, organization-controlled backup storage.
Keep the decryption key separate.
To restore, stop the services, extract the archive to `/`, and load each dump:

```bash
sudo -u postgres sh -c 'zstdcat /var/backup/postgresql/hivegent.sql.zstd | psql -v ON_ERROR_STOP=1'
```

## pythia

### Installation

Write the installer ISO to a USB stick, boot pythia from it, and connect with `ssh root@<ip>`.
Set the SSD paths in `hosts/pythia/disk.nix` (`/dev/disk/by-path/*-nvme-1`) and the GPU indices in `hosts/pythia/vllm.nix` (PCI bus order of `nvidia-smi --query-gpu=pci.bus_id,name --format=csv,noheader | sort`).
Then install, entering the LUKS passphrase when asked:

```bash
sudo nix run github:nix-community/disko/latest -- --mode destroy,format,mount --flake github:dfki-ebls/infra#pythia
sudo nixos-install --flake github:dfki-ebls/infra#pythia --no-root-passwd
sudo nix run github:nix-community/disko/latest -- --mode unmount --flake github:dfki-ebls/infra#pythia
```

After the first boot, and after the TPM was cleared (add `--wipe-slot=tpm2`), enroll the TPM for both LUKS devices:

```bash
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/disk/by-partlabel/disk-{a,b}-luks
```

### Disk replacement

The two SSDs form a ZFS mirror that boots degraded if one fails.
After replacing the second SSD (use `crypt-a`, `disk-a-luks`, and `/boot` for the first), run:

```bash
sudo nix run github:nix-community/disko/latest -- --mode format --flake .#pythia
sudo zpool replace zroot <missing-vdev> /dev/mapper/crypt-b
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/disk/by-partlabel/disk-b-luks
sudo mount /boot-fallback && sudo nixos-rebuild boot --install-bootloader
```

### Certificate

Caddy serves the university-issued certificate and does not start until both files exist:

```bash
sudo install -m 600 pythia.crt /etc/credstore/caddy.tls.cert
sudo install -m 600 pythia.key /etc/credstore/caddy.tls.key
sudo systemctl restart caddy
```

### Clients

llmhop serves the models of `hosts/pythia/vllm.nix` at `https://<rootDomain>/v1`, and BearChat a chat UI at `/chat`.
Each client authenticates with its own key:

```bash
sudo llmhop key list
sudo llmhop key create <client> # --expires 30d
sudo llmhop key rotate <client>
sudo llmhop key revoke <client>
```

Admins can skip the key via `ssh -L 8080:/run/llmhop/wheel.sock pythia` and `http://localhost:8080`.
