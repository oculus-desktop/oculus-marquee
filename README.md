# Marquee

A YouTube client for Oculus Desktop that a parent can hand to a child. It has no comments and no
way out to the web, it suggests videos only where nothing restricts the account to approved channels, and it follows the account's parental controls (libmalcontent). Without any restriction it is an
ordinary channel-following video app.

App ID `com.oculusdesktop.Marquee`, Vala, GTK 4, libadwaita, Granite 9, GStreamer. Not made or endorsed by YouTube or
Google.

## Modes

| Mode | When | What you get |
|---|---|---|
| Open | No age rating or web restriction | Search, open a link, follow channels and playlists, history, suggestions, signing in to YouTube |
| Restricted | The age rating restricts something, or safe search is forced, or a parent chose it | Strict search; no live streams, Shorts or age-restricted videos (suggestions too); changing the list needs an administrator's password |
| Approved only | The rating allows none or mild violence, sex or language, or the web filter is an allow list, or a parent chose it | Only approved channels and playlists; search, suggestions and signing in are hidden |

Family Settings (administrator password, `com.endlessm.ParentalControls.AppFilter.ChangeOwn`) can only tighten what
the account's settings ask for. It also turns skipping off and caps the volume.

Playback stops and a status page shows when a parent blocks the app, the screen time hours end or the screen is locked.
Daily time budgets are enforced by the system's own lock. If the settings can't be read for an account that was
restricted before, it stays in Approved only.

## Voice search

The microphone button beside the search box (Ctrl+Shift+F) listens until you stop speaking and searches for what it
heard, under the same rules as a typed search; Approved only mode has neither. Speech is recognised by the desktop's
dictation (Myna), which runs on the computer: Marquee records the sound itself (held in memory, never written, logged
or sent anywhere), sends it over a local socket in `$XDG_RUNTIME_DIR/myna` (the one folder of the user's it can reach)
and gets the text back. Marquee downloads no speech model of its own. If dictation is off, the button says to turn it
on in System Settings, under Keyboard; turning it on downloads the model there, once.

## Video engine

YouTube addresses come from [yt-dlp](https://github.com/yt-dlp/yt-dlp), which needs the
[Deno](https://deno.com) JavaScript runtime. Marquee keeps both in its data directory, checks for new releases once a
day, and installs a download only if it matches the release's checksum. A failed update keeps the working copy.
yt-dlp runs with `--ignore-config`, without cookies, and only ever on a YouTube address or a search. The two
exceptions are asked of a signed-in account and are described under Account.

## Account and suggestions

The account button (not shown in Approved only) signs in to YouTube. There is no client ID: Marquee shows Google's own
sign-in page in a web view that keeps nothing, and when it reaches YouTube copies the page's Google and YouTube cookies
to `~/.local/share/marquee/account/cookies.txt` (inside the Flatpak, its own data directory; readable by the user only).
Marquee never sees the password. Signing out deletes the file.

The cookies are given to yt-dlp for two things only: YouTube's home page (`:ytrec`), and telling YouTube that a video
was watched (`--mark-watched`), so that what it suggests takes Marquee's viewing into account. Playing, searching and
channel lists still run without them. Signing in to Google this way is not something YouTube supports, and it may ask
for a captcha or turn the account's sessions over; signing out and in again fixes that.

The **For You** page shows, in this order:

1. YouTube's home page, when signed in.
2. YouTube's own "up next" for the last few videos watched, which Marquee asks of the website's `youtubei/v1/next`
   address with only the video ID, and no cookies. This is the part most likely to need changing when YouTube changes
   (`src/Related.vala`).
3. Searches for the channels and titles watched most, from the desktop's activity log, when the first two give too
   little.

Videos already watched are left out, and outside Open mode every suggestion is checked again like any other video.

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

Native (needs `malcontent-devel`, `granite-9`, `gtk4`, `libadwaita`, `gstreamer1`, `gstreamer1-plugins-base`, `libsoup3`, `json-glib`, `webkitgtk6.0`, all with their development files, and `unzip` at run time):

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
