# 3. Stream gotchas

## Keep says the file is not complete

TorrServer's default cache is a 64 MB window. Watching the start of a movie
does not put the rest of it on disk. The bridge copies only when
`loaded_size` reaches `torrent_size`. Wait until the torrent is fully loaded,
or turn **Use disk** on and let it finish, then press Keep again.

## Keep says the cache is gone

The torrent was dropped, or **Remove cache on drop** already deleted the
pieces. There is no second grab. Add the title again from Seerr if you still
want it.

## The copy is not a hardlink

TorrServer's on-disk cache is piece files, not the `.mkv`. A hardlink of those
pieces will not play. Keep writes a new file by reading TorrServer on
localhost. That read does not open a second swarm connection. It does use
disk space equal to the file size, so `df` the media filesystem first.

## Cache and library on different disks

The copy still works. It is a real copy, so it takes time and space. The
download-only guide's hardlink rule is about Sonarr/Radarr imports. It does
not make TorrServer pieces into a library file.

## The stream stalls

This client is uploading while you watch. An upload limit of 0 starves peers
and the video stops. Give it some upload. Transmission's download-only
`ratio-limit=0` is a different program and does not apply.

## Playback starts late

The player waits until the file header and the first pieces exist. A large
remux on a slow link sits on buffering. Pick a release the TV can direct-play.
Do not send this stream through Jellyfin transcode.

## FlareSolverr

1337x queries go out through the proxy in [chapter 5](../05-prowlarr.md). Leave
port **8191** on the Tailscale address only. A slow search (20–40 s) is the
solver, not a hung bridge. Other indexers in the same Prowlarr search are not
delayed by it except that Prowlarr waits for the set.

## Players

| Player | How |
|---|---|
| Browser | Open the play URL from the bridge page |
| VLC | Media → Open Network Stream → that URL |
| Kodi | The same URL as a file |

The bridge page is `http://<TAILSCALE_IP>:8765/`.
