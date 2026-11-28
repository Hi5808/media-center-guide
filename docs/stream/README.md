# Stream

One door. You search in **Seerr**. The request always streams. The file TorrServer
holds is temporary. If you want to keep it, do that before the temp file is deleted.
Keeping copies the finished file out of that cache onto the library disk. It does
not start a second download, and Transmission is not in this path.

The download-only chapters (Transmission → Sonarr/Radarr → Jellyfin) stay as they
are. This subcategory does not replace them.

```
  Seerr :5055
       │  approve
       ▼
  stream-bridge  →  Prowlarr :9696  (every enabled indexer, 1337x included)
       │                 │
       │                 ▼
       │           best magnet
       ▼
  TorrServer :8090   temp piece cache
       │  play now
       ▼
  browser / VLC / Kodi
       │
       │  Keep, only while the cache is still complete
       ▼
  /srv/media/{movies,tv}  →  Jellyfin :8096
```

> **Downloading copyrighted material may be illegal where you live.** Same rule as
> the rest of this repo: your own rips, public-domain works, Linux ISOs. You are
> responsible for how you use it.

## Chapters

1. [TorrServer](01-torrserver.md) — magnet in, HTTP stream out, temp cache.
2. [One door](02-one-door.md) — Seerr → Prowlarr → TorrServer, and Keep.
3. [Gotchas](03-gotchas.md)

FlareSolverr for 1337x is already in [chapter 5](../05-prowlarr.md). This path
does not configure it again. It searches **every** indexer you enabled there.
