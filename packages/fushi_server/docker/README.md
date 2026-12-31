# fushi_server in Docker

Run the headless Fushi server (library, sync, streaming, dictionaries, review,
downloads, WebUI) in a container. Commands below run from this directory
(`packages/fushi_server/docker`). 中文说明见 [../README.md](../README.md#docker)。

## First run

1. **Settings.** Copy the example file and edit it:

   ```bash
   cp .env.example .env
   ```

   | Setting | What to put |
   |---|---|
   | `PUID` / `PGID` | Your user on the host (`id -u`, `id -g`). The container runs as this user, never as root. |
   | `FUSHI_CONFIG_DIR` | Where config, database and logs live (default `./config`). Back this up. |
   | `FUSHI_MEDIA_DIR` | Your media folder; inside the container it is `/media`. |
   | `FUSHI_LANGUAGE` | `en` or `zh`: WebUI, CLI and log language on the first start. |
   | `FUSHI_SYNC_PORT` / `FUSHI_WEBUI_PORT` / `FUSHI_TORRENT_PORT` | Host ports, if the defaults (38765 / 38780 / 6881) are taken. |
   | `TZ` | Your time zone, e.g. `Europe/Berlin`. |

2. **Start.** Create the folders first as your own user. If Docker creates a
   missing folder, root owns it and the server cannot write there.

   ```bash
   mkdir -p config media      # or the folders you set in .env
   docker compose up -d --build
   ```

   This builds the server from this checkout. The first build takes a while
   (30+ minutes: a Linux toolchain image, then libtorrent and the native
   libraries) and needs about 15 GB of disk. Later builds reuse the BuildKit
   cache and only redo what changed.

3. **Admin token.** The first start creates the config and prints a WebUI token:

   ```bash
   docker compose logs fushi-server | grep admin_token
   ```

   It is also the `admin_token:` line in `fushi_server.yaml` in your config
   folder. To make a new one (the server must be stopped for this):

   ```bash
   docker compose stop fushi-server
   docker compose run --rm fushi-server admin reset-token
   docker compose start fushi-server
   ```

4. **WebUI.** Open `https://<host>:38780/` and sign in with the token. The
   certificate is self-signed, so the browser warns once.

5. **Pair a device.** In Fushi: Settings → Interconnect → add device → enter
   `<host>:38765` (or your `FUSHI_SYNC_PORT`). A 6-digit PIN appears on the WebUI
   Pairing page and in the log; type it into the app. The container does not
   show up in the app's LAN list (no mDNS from Docker), so always enter the address.

   **Pair links / QR codes:** WebUI → Pairing → "Create pairing link" skips the PIN.
   In bridge mode the server only sees its container address (`172.x.x.x`), which
   phones cannot reach. First add the address phones use under WebUI → Settings →
   Remote access → Public addresses, e.g. `https://192.168.1.20:38765` (your host and
   `FUSHI_SYNC_PORT`). It takes effect on save, and paired devices learn it too.

6. **Add a library.** WebUI → Libraries → add a path under `/media`, e.g.
   `/media/anime` with type `video`, then Status → Scan.

## Browser extension

The Fushi browser extension can use this server directly for lookups and cards.

1. **Install the extension.** If you have Fushi on your computer, use its Browser
   extension page. Without the app, open `chrome://extensions` in Chrome or Edge, turn
   on "Developer mode", click "Load unpacked" and pick `tools/browser-extension` from
   this checkout. That copy does not update itself: after `git pull`, reload it on the
   extensions page.
2. **Get the address and a token.** WebUI → Pairing → **Connect browser extension**
   shows the address and issues a token for each browser (shown once, revocable on its
   own).
3. **Enter them.** In the extension's settings, open Advanced → Connection and
   diagnostics → Advanced connection settings. Paste the whole address into "Host or
   address" and the token into "Token (API key)", leave the port empty, then press
   "Save and check".

### Address and certificate

Browser extensions only accept certificates the browser trusts, and the server's own
certificate is self-signed, so the extension cannot connect to
`https://<host>:38765` directly. Accepting the certificate warning in a tab does not
change that. Either:

- put a reverse proxy or Tailscale Serve with a trusted certificate in front (proxy to
  `https://<host>:38765` and let the proxy skip verification of the backend
  certificate), then add its `https://…` address under Settings → Remote access →
  Public addresses. The extension needs an address without a path
  (`https://fushi.example.com`, not `https://example.com/fushi`), and an `https://`
  address with an IP does not work either. To check the certificate, open the address
  in a private window: there must be no certificate warning, and the address bar must
  not say "Not secure"; or
- on a trusted home network only, turn TLS off in Settings and restart the container.
  The extension then uses `http://<host>:38765` (or your `FUSHI_SYNC_PORT`). All
  devices talk to the server unencrypted, and features that need TLS stop working.
  The WebUI moves to plain http too: after the restart, open `http://<host>:38780/`
  (or your `FUSHI_WEBUI_PORT`) and sign in again.

### Where cards go

Lookups work right away; cards need a place to go first:

- **Desktop Anki:** WebUI → Anki, sign in with the sync account your desktop Anki uses
  (AnkiWeb or your own sync server), then choose the deck, note type and fields. Cards
  appear in desktop Anki after it syncs.
- **Fushi review:** WebUI → Review, tick a profile to serve.

The server cannot make cards with screenshots, animations or sentence audio. Connect
the extension to Fushi on your computer for those.

The AnkiConnect-compatible interface on the Review page works in the other direction:
it lets tools such as Yomitan add cards to Fushi review on this server. It does not
send cards to desktop Anki, and the Fushi extension does not use it.

## Updating

Source build:

```bash
git pull
docker compose up -d --build
```

Release bundle:

```bash
git pull
docker compose -f docker-compose.bundle.yml build --no-cache
docker compose -f docker-compose.bundle.yml up -d
```

`up -d --build` alone is not enough here: Docker cannot tell that a newer
release exists and reuses the cached download, so the container stays on the old
version without any message. Setting `FUSHI_SERVER_TAG` to the new release, or
putting its tarball in `dist/`, also works; then `up -d --build` is enough.

Prebuilt image: `docker compose pull fushi-server`, then `docker compose up -d`.

The database schema only moves forward: once a newer server has opened your
data, an older image refuses it. Back up first (copy `FUSHI_CONFIG_DIR` with the
container stopped, or `docker compose exec fushi-server fushi_server ctl backup create`). The in-app remote update
is turned off inside the container; update the image instead.

## Two ways to build, plus prebuilt images

| | Command | Good for |
|---|---|---|
| **Source** (default) | `docker compose up -d --build` | The newest code from this checkout. Slow first build. |
| **Release bundle** | `docker compose -f docker-compose.bundle.yml up -d --build` | Packaging a published [fushi-server release](https://github.com/hajisensai/fushi-server/releases) in about a minute. Only as new as the latest release. `FUSHI_SERVER_TAG` pins one; a `fushi_server-*-linux-x64.tar.gz` in `dist/` is used instead of downloading. |
| **Prebuilt** | `FUSHI_IMAGE=ghcr.io/hajisensai/fushi-server:latest` in `.env`, then `docker compose up -d` (no `--build`) | Published automatically with every [fushi-server release](https://github.com/hajisensai/fushi-server/releases); see the tags below. |

Prebuilt image tags (same channels and version numbers as the Fushi app):

| Tag | Channel | Moves when |
|---|---|---|
| `latest`, `<x.y.z>`, `<x.y>`, `<x>` | formal | a Fushi release is published |
| `beta`, `<x.y.z>-beta.<seq>` | beta | a Fushi beta is published |
| `debug`, `debug-<seq>` | debug | `develop` changes something the server ships (checked every 30 minutes) |

Pin a full version (`3.4.0`, `3.4.0-beta.24500`, `debug-24510`) to stay put; a
channel tag follows its channel. `beta` and `debug` builds are prereleases.

Both builds give the same container: same settings, volumes and ports. The
source build runs `packages/fushi_server/tool/build_linux_bundle.sh`, the same
script the Linux release bundle is built with.

Images are **linux/amd64 only**: the release bundles and the native libraries
(libtorrent, the Rust cores, fushidicts, onnxruntime) are built for x64 only,
so there is no arm64 image (Raspberry Pi, ARM NAS) yet.

## Settings that matter later

- **Language.** `FUSHI_LANGUAGE` only applies to the first start. Change it later
  in WebUI → Settings → Language. A one-off CLI command in the other language:
  `docker compose exec fushi-server env FUSHI_CLI_LANGUAGE=zh fushi_server ctl status`.
- **Permissions.** The container runs as `PUID:PGID` from the start and never
  changes file ownership. The config folder must be writable by that user, media
  folders readable (writable for upload targets). If the config folder is not
  writable, the log says so and shows the `chown` command to fix it.
- **API keys.** `FUSHI_*` keys in `.env` (OpenSubtitles, SubDL, Jimaku, AniDB,
  Bangumi, Plex) take precedence over keys saved in the server. `.env` is
  git-ignored; never put keys in a Dockerfile.
- **Host networking** (Linux hosts only): uncomment `network_mode: host` in
  `docker-compose.yml` and remove `ports:`. Still no mDNS; pair by address.
- **CLI.** Any server command runs inside the container as `PUID`:
  `docker compose exec fushi-server fushi_server ctl status`. It uses
  `/config/fushi_server.yaml` unless you pass `-c`. Relative paths mean the
  directory you run it in: `docker compose exec -w /media fushi-server
  fushi_server ctl lib add ./anime` adds `/media/anime`.

## NAS

- **Unraid:** [`unraid/fushi-server.xml`](unraid/fushi-server.xml) is a template
  for a prebuilt image (Docker → Add Container → Template). It runs as
  `nobody:users` (99:100, set in Extra Parameters). Until prebuilt images
  exist, use the Compose Manager plugin with this folder.
- **Synology (Container Manager):** Project → Create → choose this folder as the
  path; it picks up `docker-compose.yml`. Set `PUID`/`PGID` to your DSM user
  (`id` over SSH), and point `FUSHI_CONFIG_DIR` / `FUSHI_MEDIA_DIR` at shared
  folders, e.g. `/volume1/docker/fushi-server` and `/volume1/video`. Check that
  ports 38765, 38780 and 6881 are free (e.g. Download Station settings).
- **TrueNAS SCALE:** Apps → Discover → Custom App (or Install via YAML with this
  compose file). Use host-path storage for `/config` and `/media`, run as the
  dataset owner's UID/GID through `PUID`/`PGID`, and keep the container ports
  38765, 38780 and 6881.

On any NAS the source build needs the disk space and patience above; the release
bundle or a prebuilt image is lighter.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Release-bundle container still runs the old version after `up -d --build` | Docker reused the cached download. Rebuild with `--no-cache`, see [Updating](#updating). |
| `port is already allocated` | Another program (often a desktop Fushi) uses 38765 / 38780. Set `FUSHI_SYNC_PORT` / `FUSHI_WEBUI_PORT` and pair with the new port. |
| `/config is not writable by uid …` | The config folder belongs to another user (often root, when Docker created it). Run `sudo chown -R <PUID>:<PGID> <config folder>`, or set `PUID`/`PGID` in `.env` to the folder's owner, then `docker compose up -d`. |
| Browser extension cannot connect | The server's self-signed certificate is not accepted by extensions, even after you click through the warning. See [Browser extension](#browser-extension). |
| Container `unhealthy` | `docker compose logs fushi-server`. The health check calls `https://127.0.0.1:38765/api/ping` inside the container. |
| Release-bundle build fails in `check_bundle_libs.sh` | The tarball needs a newer glibc than Debian trixie has (CI `linux-server` artifacts are built on a newer Ubuntu). Use a `release-server.yml` release or the source build. |
| Database refused after going back to an older image | Expected (no downgrade). Restore the backup taken before updating. |
