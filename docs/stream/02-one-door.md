# 2. One door

Seerr is where you find the title. Seerr has no TorrServer target and no button
that runs after you finish watching, so [`scripts/stream-bridge.py`](../../scripts/stream-bridge.py)
is the handoff.

```
Seerr approve
    → bridge
        → Prowlarr search (every enabled indexer)
        → best magnet
        → TorrServer
    → you watch
    → Keep, if you want the file, before the cache is dropped
        → library file
        → Jellyfin scan
```

1337x is one indexer in that search, not the only one. It still needs the
FlareSolverr tag from [chapter 5](../05-prowlarr.md)
(`http://flaresolverr:8191` on Compose, `http://127.0.0.1:8191` on bare metal).
Indexers without that tag are queried the same way.

## Run the bridge

The bridge is a host script. It uses the Python standard library only. It binds
localhost unless you set `BRIDGE_BIND`.

```bash
export PROWLARR_URL=http://127.0.0.1:9696
export PROWLARR_API_KEY=<PROWLARR_API_KEY>
export TORRSERVER_URL=http://127.0.0.1:8090
export JELLYFIN_URL=http://127.0.0.1:8096
export JELLYFIN_API_KEY=<JELLYFIN_API_KEY>
export MEDIA_ROOT=/srv/media          # Compose: /srv/data/media
export BRIDGE_BIND=127.0.0.1
export BRIDGE_PORT=8765
python3 scripts/stream-bridge.py
```

On Compose, Prowlarr and TorrServer publish on `${BIND_IP}`. Point the URLs at
that address if the bridge is not on the same host. `MEDIA_ROOT` is the host
path Jellyfin already mounts as `/data/media`.

Leave it running under systemd or `tmux`. State is
`${STATE_PATH:-/var/lib/stream-bridge/state.json}` and holds the hash, title,
and type for each request so Keep still knows which file you mean.

## Seerr webhook

**Settings → Notifications → Webhook.**

| Field | Value |
|---|---|
| URL | `http://127.0.0.1:8765/hook` |
| Auth header | empty, unless you set `BRIDGE_TOKEN` (then `Authorization: Bearer <token>`) |

Enable the notification on **Media Approved** and **Media Auto Approved**.
The bridge ignores other events.

From inside the Seerr container, `127.0.0.1` is the container, not the host.
On Compose use `http://<TAILSCALE_IP>:8765/hook` and set `BRIDGE_BIND` to that
same Tailscale address. Do not bind the bridge on the LAN.

Seerr still has its Radarr and Sonarr apps from the main guide. Turn **automatic
search off** on those download clients' Sonarr/Radarr side if a Seerr request
should not also grab a full Transmission download. This door does not send the
magnet to Transmission.

## What the bridge does on approve

1. Reads the title and `movie` or `tv` from the webhook.
2. `GET /api/v1/search` on Prowlarr with **no indexer id**, categories `2000`
   for a movie and `5000` for a series. Every enabled indexer runs.
3. Picks the result with the most seeders that has a magnet or a download URL.
4. `POST /torrents` `{"action":"add",...}` on TorrServer.
5. Remembers the hash. The play URL is logged and shown on the bridge page.

Open a title from the bridge page, or paste the play URL into VLC. Direct-play
the release. Do not transcode this live stream on an RK3588.

## Keep

`http://<TAILSCALE_IP>:8765/` lists titles the bridge added. **Keep** is
`POST /keep` for that hash (the button on the page does it).

Keep is refused unless TorrServer reports the torrent fully loaded
(`loaded_size` ≥ `torrent_size`). A partial file is not written. The copy is a
local HTTP read of `http://127.0.0.1:8090/stream/<hash>?index=<id>&play` into:

| Type | Path |
|---|---|
| movie | `${MEDIA_ROOT}/movies/<title>/<file>` |
| tv | `${MEDIA_ROOT}/tv/<title>/<file>` |

The largest video file in the torrent is the one that is copied (`.mkv`,
`.mp4`, `.avi`, `.m4v`). Then the bridge calls Jellyfin
`POST /Library/Refresh`.

Do this **before** you drop the torrent in TorrServer. Dropping it, with
**Remove cache on drop** on, deletes the pieces. The bridge cannot rebuild
them, and it will not ask Transmission to fetch the magnet again.

Add the bridge page as a Homepage service. A widget is the wrong tool; you
need the button:

```yaml
- Stream:
    icon: mdi-play-circle-outline
    href: http://<TAILSCALE_IP>:8765
    description: Playing now — Keep before the temp file is deleted
```

## Jellyfin version

`docker-compose/compose.yaml` pins `linuxserver/jellyfin:10.9.11`. The Seerr
notes in [gotchas](../08-gotchas.md) were checked against **Jellyfin 12.4**
with Seerr `v3.5.2`. Those are not the same pin. This chapter does not retag
Jellyfin. If Seerr sign-in fails on 10.9.11, read that gotcha before changing
the image.
