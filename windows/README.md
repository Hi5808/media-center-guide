# Windows 11 install (Docker Desktop)

Same stack as the Linux guide — Transmission → Sonarr/Radarr (+ Prowlarr) → Jellyfin, with a
Homepage dashboard — running on a Windows 11 PC under Docker Desktop. A Roku (or any TV app) in
the same house streams from Jellyfin over the home network.

Two scripts do almost everything: `install.ps1` starts the stack, `configure.ps1` wires it up.

## 1. Prerequisites (once)

1. **Admin PowerShell** → `wsl --install` → **reboot**.
2. Install **Docker Desktop** (docker.com), keep "Use WSL 2" checked. Open it and wait for
   **Engine running**. In *Settings → General* tick **Start Docker Desktop when you sign in**
   (the media center only runs while Docker Desktop is running).
3. Install **Git** (`winget install Git.Git`) or download the repo ZIP from GitHub and unzip.
4. Pick where media lives — a big drive is best, e.g. `D:\Media`.
5. Give the PC a fixed IP: in the router, add a **DHCP reservation** for it, so the Roku's saved
   server address never changes.

## 2. Get the repo

```powershell
cd $HOME
git clone https://github.com/Hi5808/media-center-guide.git
cd media-center-guide\windows
```

## 3. Install

In an **Administrator** PowerShell, in `media-center-guide\windows`:

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
.\install.ps1 -DataRoot D:\Media
```

It asks for a Transmission password, then:
- creates `D:\Media\torrents` and `D:\Media\media\{tv,movies}`
- writes `windows\.env` (Windows paths, binds UIs to the LAN)
- opens the firewall for the web UIs on **Private** networks only, and sets the home Wi‑Fi/Ethernet to Private
- pulls and starts all containers (including Seerr and FlareSolverr)

## 4. Jellyfin first-run (manual, 2 minutes)

Open <http://localhost:8096>:
1. Create the admin user.
2. **Add Media Library** → *Shows* → folder `/data/media/tv`; again → *Movies* → `/data/media/movies`.
3. Finish the wizard.

## 5. Wire everything

```powershell
.\configure.ps1 -AutoImport
```

This sets Transmission to download-only, points Sonarr/Radarr at their folders and at
Transmission, links Prowlarr to both, adds the public indexers (The Pirate Bay, YTS,
LimeTorrents, Nyaa, Knaben), builds the dashboard and (with `-AutoImport`) schedules the 5‑minute
import nudge. Safe to re-run.

## 6. Use it

| What | URL (from any device at home) |
|---|---|
| Dashboard | `http://<PC-IP>:7575` |
| Request movies/TV (Seerr) | `http://<PC-IP>:5055` — first visit: sign in with Jellyfin, add Sonarr (`sonarr`, 8989) + Radarr (`radarr`, 7878) |
| Jellyfin | `http://<PC-IP>:8096` |
| Sonarr / Radarr / Prowlarr | `:8989` / `:7878` / `:9696` |

`configure.ps1` prints `<PC-IP>` at the end.

**Roku:** Home → Streaming Channels → search **Jellyfin** → add → open → server
`http://<PC-IP>:8096` → log in.

## Windows-specific notes

- **App databases live in Docker volumes**, not in Windows folders: SQLite (Sonarr, Radarr,
  Prowlarr, Jellyfin) corrupts on Windows bind mounts. Back them up with
  `docker run --rm -v media-center_sonarr-config:/c -v ${PWD}:/b alpine tar czf /b/sonarr.tgz -C /c .`
- **Imports copy, not hardlink**, because the media folder is on NTFS shared into Docker. It
  works, it just uses double space until Transmission's finished torrent is removed — delete
  finished torrents in Transmission (or tick Sonarr/Radarr *Settings → Download Clients →
  Remove Completed*).
- **Sleep:** set *Settings → System → Power → Sleep* to **Never** when plugged in, or the Roku
  can't reach it and downloads pause.
- **Updating:** `docker compose --env-file .env -f ..\docker-compose\compose.yaml -f compose.windows.yaml --profile extras pull`, then the same with `up -d`.
- **Stopping:** same command with `down` (data and settings are kept).
- **Remote access (optional):** install Tailscale on the PC to reach the UIs from outside; the
  Roku at home doesn't need it.
