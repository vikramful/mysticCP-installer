# Installer

One command installs one of the three editions of the control panel on a fresh server. The source code lives in
private repositories, so you need a GitHub token with read access to the edition you bought. This repository holds
only the installer script.

## Requirements

- Ubuntu 22.04 or 24.04, x86_64, a fresh server (VPS or dedicated)
- root, or a user with `sudo`
- 4 vCPU / 8 GB RAM recommended for `erp` (2 GB RAM is enough for `single` and `remote`), 25 GB free disk
- an interactive SSH session for the prompts, or `--yes` plus the flags below

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/vikramful/mysticCP-installer/main/install.sh | sudo bash -s -- erp
```

Replace `erp` with `single` or `remote`, or leave it out to choose from a menu. If you are already root, this form
works too:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/vikramful/mysticCP-installer/main/install.sh) erp
```

> `sudo bash <(curl ...)` does **not** work. sudo closes the `/dev/fd/63` pipe before bash can read it, and you get
> `bash: /dev/fd/63: No such file or directory`. Use the `| sudo bash -s --` form above.

The installer:

1. checks the OS and architecture and installs `curl`, `tar` and `ca-certificates` if they are missing;
2. asks for your GitHub user name and token (the token is hidden while you type) and checks that the token can read
   the edition's repository;
3. downloads the repository (branch `main`, or `--ref`) into `/opt/cp-src/<edition>/<commit>/`. That folder is
   root-only (0700), keeps no `.git` and no token, and `/opt/cp-src/<edition>/current` points at it;
4. runs `onego.sh install` from that folder. It installs Docker and every other dependency, generates all keys and
   passwords, builds everything on the server, opens the needed firewall ports and prints the URLs and where the
   credentials are stored.

### The token is handled safely

The token is passed to `curl` on its standard input. It never appears on a command line (`ps`,
`/proc/<pid>/cmdline`), never goes into a file outside a private 0700 temporary folder that is deleted on exit, and
never goes to a log. The edition's installer does not get it. GitHub's download redirect carries its own short-lived
code, so the token is not forwarded to it.

## Create the GitHub token

Create a fine-grained personal access token that can read **only** the repository you need, and give it a short
expiry:

1. On GitHub, open **Settings**, then **Developer settings**, then **Personal access tokens**, then
   **Fine-grained tokens**, and click **Generate new token**.
2. Fill in the form:
   - **Token name**: for example `install server-01`.
   - **Expiration**: 7 days (or the shortest custom date that covers the install). You need a token again for
     updates, so make a new one then.
   - **Resource owner**: `vikramful`, the owner of the repository.
   - **Repository access**: **Only select repositories**, then pick the one for your edition:

     | Edition | Repository |
     |---|---|
     | `erp` | `vikramful/mysticCP-ERP` |
     | `single` | `vikramful/mysticCP-standalone-single-host` |
     | `remote` | `vikramful/mysticCP-standalone-remote-host` |

   - **Permissions**, then **Repository permissions**, then **Contents**: **Read-only**. GitHub adds
     *Metadata: Read-only* by itself. Leave everything else at *No access*.
3. Click **Generate token** and copy it (`github_pat_...`). Paste it when the installer asks. Revoke it when you are
   done.

Your GitHub account must have access to the repository, or the token sees nothing. If the owner is an organisation,
it may also have to approve fine-grained tokens.

| Message | Meaning |
|---|---|
| `GitHub rejected the token (401)` | wrong, expired or revoked token |
| `no access to ... (404)` | the token does not have that repository with *Contents: Read-only*, or your account has no access |
| `ref '...' not found (404)` | the `--ref` branch, tag or commit does not exist |
| `GitHub refused access (403)` | rate limit, or the organisation requires SSO / token approval |
| `no terminal for the prompt` | no interactive terminal: run it from an SSH session, or pass the edition, set `GH_USER`/`GH_TOKEN` and add `--yes` |
| `unsupported OS` | only Ubuntu 22.04 and 24.04 on x86_64 are supported |

## Non-interactive install

```bash
export GH_USER=your-github-name
read -rs GH_TOKEN && export GH_TOKEN          # paste the token, then press Enter (keeps it out of shell history)
read -rs ADMIN_PASSWORD && export ADMIN_PASSWORD
curl -fsSL https://raw.githubusercontent.com/vikramful/mysticCP-installer/main/install.sh \
  | sudo --preserve-env=GH_USER,GH_TOKEN,ADMIN_PASSWORD bash -s -- erp --yes \
      --admin-email you@example.com --admin-cidrs "203.0.113.7/32"
unset GH_TOKEN ADMIN_PASSWORD
```

## Flags

### Installer flags (every edition)

| Flag | Meaning |
|---|---|
| `erp` / `single` / `remote` | edition (first argument; menu if omitted) |
| `update` | update an existing install (second argument), see below |
| `--ref REF` | branch, tag or commit to install (default `main`) |
| `--tarball FILE` | install from a local `.tar.gz` of the repository (testing, no token) |
| `--source-dir DIR` | run `DIR/onego.sh` directly (testing, no download) |
| `--help` | installer help |

Every other flag goes to the edition's `onego.sh`. Each repository documents its full list in `onego.sh help`.
Every prompt also has a flag, and `--yes` never prompts.

### `erp`: hosted ERP (customer panel + website, admin, billing)

| Flag | Default | Meaning |
|---|---|---|
| `-y`, `--yes` | | never prompt; a random admin password is generated if you give none |
| `--public-ip IPv4` | auto-detected | public IP of the server |
| `--panel-port N` | `8443` (`443` with `--domain`) | customer panel and website, `https://<ip>:8443` |
| `--admin-port N` | `8444` | admin panel, `https://<ip>:8444` |
| `--admin-cidrs "CIDR ..."` | the IP of your SSH session | the only addresses that may open the admin port |
| `--admin-email EMAIL` | prompt | first admin (two-factor enrolment is forced at the first sign-in) |
| `--admin-password-file FILE` / env `ADMIN_PASSWORD` | prompt or generated | first admin's password (min. 12 characters) |
| `--brand-name NAME` | `Control Panel` | product name until branding is set in the admin panel |
| `--brand-prefix NAME` | `cp-agent` | agent and service name on customer servers |
| `--wg-port N` | `51820` | WireGuard UDP port that customer servers connect to |
| `--domain FQDN` | IP mode | domain mode: the panel on `https://FQDN` with Let's Encrypt (DNS must point to the server, ports 80 and 443) |
| `--admin-domain FQDN` | `admin.<domain>` | domain mode: admin host name |
| `--acme-email EMAIL` | admin e-mail | domain mode: Let's Encrypt contact |
| `--ip-mode` | | switch a domain install back to IP mode |
| `--no-ufw` | | do not touch the firewall |
| `--rebuild` | | rebuild the images on a repair run |

Secrets go in `/etc/cp-erp/stack.env` and the first admin's credentials in `/etc/cp-erp/admin-credentials.txt`
(both root, 0600). Keep an offline copy of `stack.env`. Mail (SMTP), PayPal/Razorpay keys and S3 backups are set
later in `stack.env`, then applied with `sudo cp-erp install --yes`. Until SMTP is set, e-mails (for example sign-up
verification links) are written to the panel log: `sudo cp-erp compose logs panel | grep verify`.

In IP mode the panel uses a self-signed certificate (`/etc/cp-erp/tls/panel.crt`). Its key is created once and kept,
so the certificate can be renewed without changing its public key. Browsers show a warning, so compare the SHA-256
fingerprint the installer prints. Customer servers need no CA: the connect command pins the certificate's public key
(`curl -k --pinnedpubkey 'sha256//...'`, and the agent enrolls with `--pin`). Use `--domain` (Let's Encrypt) once you
have a domain.

### `single`: standalone, single host

Main flags (see `onego.sh help` in the repository for the full list): `--yes`, `--stack apache|openlitespeed|litespeed|docker`,
`--db mariadb|postgresql`, `--php VERSION`, `--litespeed-license-file FILE`, `--email EMAIL`, `--name NAME`,
`--password-file FILE` (or env `OWNER_PASSWORD`), `--panel-port N` (default 8443), `--public-ip IPv4`,
`--hostname FQDN`, `--brand-name NAME`, `--prefix NAME`.

### `remote`: standalone panel that manages remote servers

Main flags (see `onego.sh help` in the repository for the full list): `--yes`, `--email EMAIL`, `--name NAME`,
`--password-file FILE` (or env `OWNER_PASSWORD`), `--port N` (default 8443), `--wg-port N` (default 51820),
`--public-ip IPv4`, `--domain NAME`, `--brand-name NAME`, `--env KEY=VALUE`, `--skip-firewall`.

## Update

Run the installer again with `update`. It asks for a token again (create a new short-lived one), downloads the latest
`main` (or `--ref`), and runs `onego.sh update`. That rebuilds from the new source, runs the database migrations and
restarts the services. Data, keys and settings are kept, because they live outside the source folder.

```bash
curl -fsSL https://raw.githubusercontent.com/vikramful/mysticCP-installer/main/install.sh | sudo bash -s -- erp update
```

The previous source tree stays in `/opt/cp-src/<edition>/` so you can roll back. Older ones are deleted.

Running `install` again on an installed server is a **repair**. It checks and fixes everything and never replaces
existing keys or data. For `erp`, `sudo cp-erp install --yes` repairs from the source that is already on the server,
without a new download.
