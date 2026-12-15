# Marquee

A YouTube client for Oculus Desktop that a parent can hand to a child. It has no comments, no recommendations and no
way out to the web, and it follows the account's parental controls (libmalcontent). Without any restriction it is an
ordinary channel-following video app.

App ID `com.oculusdesktop.Marquee`, Vala, GTK 4, libadwaita, Granite 9, GStreamer. Not made or endorsed by YouTube or
Google.

## Modes

| Mode | When | What you get |
|---|---|---|
| Open | No age rating or web restriction | Search, open a link, follow channels and playlists, history |
| Restricted | The age rating restricts something, or safe search is forced, or a parent chose it | Strict search; no live streams, Shorts or age-restricted videos; changing the list needs an administrator's password |
| Approved only | The rating allows none or mild violence, sex or language, or the web filter is an allow list, or a parent chose it | Only approved channels and playlists; search is hidden |

Family Settings (administrator password, `com.endlessm.ParentalControls.AppFilter.ChangeOwn`) can only tighten what
the account's settings ask for. It also turns skipping off and caps the volume.

Playback stops and a status page shows when a parent blocks the app, the screen time hours end or the screen is locked.
Daily time budgets are enforced by the system's own lock. If the settings can't be read for an account that was
restricted before, it stays in Approved only.

## Video engine

YouTube addresses come from [yt-dlp](https://github.com/yt-dlp/yt-dlp), which needs the
[Deno](https://deno.com) JavaScript runtime. Marquee keeps both in its data directory, checks for new releases once a
day, and installs a download only if it matches the release's checksum. A failed update keeps the working copy.
yt-dlp runs with `--ignore-config`, without cookies, and only ever on a YouTube address or a search.

Picture and sound arrive as separate streams; each gets its own `uridecodebin3` on one pipeline.

## History

Watched videos are recorded in the desktop's activity log (`oculus-activity`) and managed in System Settings →
Security & Privacy → History. Where the service is missing, Marquee works without history.

## Build

Flatpak (needs `com.oculusdesktop.Sdk//27.0` and `flatpak-builder`):

```sh
flatpak-builder --user --install --force-clean build-flatpak com.oculusdesktop.Marquee.yml
```

The manifest builds the part of libmalcontent that reads parental controls (`flatpak/libmalcontent`), since the runtime
doesn't ship it.

Native (needs `malcontent-devel`, `granite-9`, `gtk4`, `libadwaita`, `gstreamer1`, `libsoup3`, `json-glib` development
files, and `unzip` at run time):

```sh
meson setup build
meson compile -C build
meson test -C build
```

The tests use a fake release server, a fake engine, and fake AccountsService and polkit services on a private bus.
They need `python3-gobject` and `dbus-run-session`, and never touch the real system bus.

## Limits

- **Not a security boundary against a determined child.** The channel list and Family Settings are a file in the
  child's own account. The system's parental controls (app blocking, screen time, web filtering) are what enforce;
  Marquee follows them.
- Restricted mode relies on YouTube's own `YouTube-Restrict: Strict` filtering, which is not perfect. Approved only is
  the mode for young children.
- The activity history holds what apps report. A child with a terminal can delete the local log or stop the service.
- yt-dlp access is against YouTube's terms of service, and a change at YouTube can break playback at any time. Some
  videos may only be offered in lower quality or not at all.
- aarch64 is supported in code and untested.
