# 1. TorrServer

[TorrServer](https://github.com/YouROK/TorrServer) is the server-side version of
opening a magnet in VLC. You give it a magnet. It fetches pieces in order and
serves an HTTP stream a browser, VLC, or Kodi can open before the torrent is
finished.

What it stores is a **piece cache**, not the original `.mkv`. With **Use disk**
off, that cache is a small RAM window (default 64 MB) and the rest of the file
is never on disk. With **Use disk** on, pieces land under the save path as
TorrServer's own cache files. Neither form is a file Jellyfin can scan. Keep,
in the [next chapter](02-one-door.md), reads the finished title back through
TorrServer's local stream and writes a real file into the library. Drop the
torrent before that copy finishes and the temp data is gone.

This was written against TorrServer **MatriX.152**. The image below is the
upstream tag `latest`, which is the tag the project publishes.

## Docker Compose

The service is on the `extras` profile in
[`docker-compose/compose.yaml`](../../docker-compose/compose.yaml), next to
FlareSolverr and Seerr.

```bash
cd docker-compose
docker compose --profile extras up -d torrserver
```

| | |
|---|---|
| Image | `ghcr.io/yourok/torrserver:latest` |
| UI | `http://<TAILSCALE_IP>:8090` |
| Cache on the host | `${DATA_ROOT}/torrserver` → `/opt/ts` in the container |
| Published address | `${BIND_IP}` only, same as the other services |

`${DATA_ROOT}/torrserver` and `${DATA_ROOT}/media` must be on **one filesystem**.
The Keep copy in the next chapter writes into the media tree. Splitting them
across disks still works, but you pay a full extra write of the file.

Create the directory before the first start, owned by the same `PUID`/`PGID` as
the rest of the stack:

```bash
sudo install -d -o "$(id -u)" -g "$(id -g)" /srv/data/torrserver
```

## Bare metal

```bash
docker run -d --name torrserver --restart unless-stopped \
  -p <TAILSCALE_IP>:8090:8090 \
  -v /srv/data/torrserver:/opt/ts \
  ghcr.io/yourok/torrserver:latest
```

Do not publish `0.0.0.0:8090`. The UI adds magnets and reads the stream.

## Cache settings

In the TorrServer UI: **Settings → Cache**.

| Setting | Value |
|---|---|
| Use disk | on |
| Save path | `/opt/ts/torrents` |
| Remove cache on drop | on, once you understand Keep below |

**Remove cache on drop** means dropping the torrent deletes the temp pieces.
That is what you want for titles you only watched. A title you want in Jellyfin
has to be copied out **before** that drop. TorrServer will not ask you.

Playback starts from the first pieces. The whole file is only in the cache
after TorrServer reports loaded size equal to torrent size. Until then there
is nothing complete to keep.

While a title is playing, this box is in the swarm and it uploads. The
Transmission `ratio-limit=0` setting from chapter 2 does not apply here.
Setting the upload limit to 0 makes peers stall the stream.
