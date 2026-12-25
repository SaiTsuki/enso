# enso

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](https://github.com/the-shop/mitnc/blob/v1.1/LICENSE)

**Local-first, peer-to-peer music.** The library, the listening history and the
track picker stay on your own devices. No streaming service, no account, no
cloud, no telemetry: nodes talk only to each other, inside one local network.

*ensō* (円相) is the circle drawn in a single brushstroke. The player is called
**Krug** (Круг, Russian for *circle*): one circle of devices around one computer.

> Working software, version 0.4; the author's own computer and phone run it.
> It has not been security-audited; read [Security notes](#security-notes) and
> [Limitations](#limitations). The interface is in Russian.

## The idea

A streaming service owns three things: the catalogue, your listening history and
your recommendations. enso keeps all three at home:

- **The computer** holds the music library and the full listening history. It is
  the only node that builds and signs updates.
- **Phones** receive the whole library and listen offline. In the protocol phones
  are peers of each other (pairing between two phones has a catch, see
  [Limitations](#limitations)).
- **Nothing leaves the LAN.** No rendezvous server, no relay, no account.

## What is unusual here

### 1. Trust without a server

- **Identity is the key.** Each node generates an RSA-2048 key on first start.
  Its id is the first 8 hex digits of the key's SHA-256 fingerprint. There is no
  name registry: a node *is* its key, and the full key is checked against the
  local trust store on every connection.
- **Trust is not transitive.** Every node keeps its own `trusted.json`. Music
  from a friend works; a friend's friend is a stranger. The node that vouched
  is recorded (`via`) but grants nothing by itself.
- **Three levels.** `full` (own node), `peer` (music exchange) and `export`
  (may take music, never asks for it). Listening history, the DJ model and
  updates go only to a `full` node.
- **One computer per phone.** When a phone grants `full` to a new computer, the
  previous computer drops to `peer`.
- **Pairing by QR code, with a scan-proof.** The phone shows a QR code holding
  its id, key fingerprint, address and a one-time nonce. The computer scans it
  and signs a request that echoes the nonce. Seeing the code on the phone's
  screen is proof of physical presence, so trust is granted without a dialog;
  a request without the nonce waits 180 seconds for a human to answer.
  Acceptance is signed by both keys. Two computers never trust each other.
- **History goes up, only to your own computer.** A phone hands its unsent
  listening events to its `full` computer, never to peers. Once the computer
  confirms, the phone drops the sent events and keeps only year summaries:
  the full history lives in one place.
- **A second QR code** opens a named 10-minute statistics window for that phone
  on the computer. Both devices show it; it survives restarts.

### 2. A protocol stack written from scratch

No networking or crypto library beyond what the Godot engine already has:

- **Handshake.** The server picks a random 32-byte session secret, RSA-encrypts
  it to the client and signs both nonces and the blob. The client checks the
  signature and that the answering key is the one it trusts.
- **Record layer.** AES-256-CBC with HMAC-SHA256 over
  `sequence number | IV | ciphertext`. A fresh IV per frame, strict sequence
  numbers against replay, constant-time tag comparison, separate keys for
  encryption and authentication.
- **Discovery.** A small UDP broadcast every 4 s (computer) or 9 s (phone), sent
  both to the global and to the subnet broadcast address, because the former
  can vanish into a VPN's default route.
- **Files.** 192 KiB chunks, 24 in flight, an acknowledgement per 4 chunks,
  SHA-256 verified on the completed file, a 60-second stall detector, and a
  2 MiB hard cap on frame size.
- **QR encoder.** Byte mode, versions 1–10, Reed–Solomon correction, all eight
  masks scored. No image assets.
- TCP port 8791 by default, bumped automatically if taken.

### 3. Updates without reinstalling

The computer packs its own `app/` sources into a ZIP and signs
`sha256 | version` with its node key. A phone accepts an update only from its
`full` computer, only if the signature verifies and the version is newer. The
package lives under a per-version prefix (`res://_u0_4_…/app/`), so a broken
update cannot shadow the built-in code; a try-marker rolls back to the built-in
version if the update does not finish starting. The switch is a scene reload in
the same process: music keeps playing.

### 4. Gentle with the battery and the radio

Godot's low-processor mode; the phone probes the network 2.25× less often than
the computer; a session with nothing to do closes itself after 1.5 s; the screen
is kept on only during an exchange plus 60 s; unread bytes are capped so TCP
backpressure, not memory, absorbs a fast sender; at most 8 frames are parsed per
rendered frame; all socket writes run on one worker thread, so a sleeping peer
never freezes the interface.

### 5. The receiver decides what format travels

Every node announces the formats it can play. Android's own player decodes Opus
and M4A, so phones receive the original files untouched. Godot on desktop cannot
read Opus, so there the track is converted to Vorbis with the system `ffmpeg`
on first play and cached; when a desktop serves a node without the codec, it
transcodes on the way out.

### 6. Background playback on Android, built without Gradle

Godot's main loop stops when the app is backgrounded, so the queue lives in a
foreground `MediaPlayer` service: it advances tracks, applies shuffle, repeat
and the sleep timer, pauses when headphones are unplugged or another app takes
audio focus, gives up 5 minutes after you pause, and offers previous / play /
next / shuffle / repeat in a `MediaSession` notification.

The APK is not built with Gradle either. Godot exports its prebuilt template;
a Python script then rebuilds the manifest with `aapt2`, appends the plugin as an
extra `dex`, re-aligns and re-signs. The plugin itself is compiled with `javac`.

### 7. An on-device DJ

A tiny neural picker, a few hundred kilobytes on disk, trained and run on the
device:

- **Inputs (74):** 48 hashed features of artist, title and hashtags; an 8-d
  embedding per track; 18 context bits (part of the day, weekday, how long ago
  the track was last played). **Model:** 16 hidden units, one score.
- **Learns from behaviour.** The share of a track you actually listened to is
  the target; early skips count against it. A double tap ("flame") is a strong
  like, once per play. The first run bootstraps from existing history.
- **Asks when unsure.** If two candidates score close and little is known about
  them, the player shows *A or B?* — at most 3 times a day, at least 15 minutes
  apart, 45 seconds to answer. Choosing B replaces the queued A.
- **Keeps it fresh.** 7 % exploratory picks, no repeats among the last 10
  distinct tracks or within 3 hours, and no artist twice in a row as long as a
  close-scoring alternative exists.
- **Travels with the nodes.** The computer teaches on merged history and pushes
  the model to its phones. Turning the DJ off puts your queue back.

### 8. Listening history that stays yours

- Crash-safe: every event is written the moment it starts, and refreshed every
  30 seconds.
- **Merging without double counting:** an event is keyed by
  `device | start time | track`, and merges keep the longest listened time.
- A listen counts after 30 seconds, or half of a short track.
- Year reports in local time: top tracks, leaders, an artists × months heatmap,
  discoveries versus familiar music per month. Periods use the date recorded
  with each event, so a merge from another time zone does not shift them.
- **Optional hook for an external archive.** If a `.desktop` launcher sits in
  the library folder, the computer feeds it listen events over stdin, the same
  line protocol VLC uses, and can launch its year report. Without the file the
  hook is inert. A test mode (`archive_xdg`) redirects the writes to a scratch
  directory.
- **Mojibake repair.** Metadata once saved as UTF-8 read as Latin-1 is fixed
  only when the bytes form valid UTF-8, so correct text is never touched.

### 9. An interface drawn in code

No textures and no shaders: glass panels, gradients, icons, the QR codes and the
flame effect are all `_draw()` calls. One typeface, five sizes
(11 / 13 / 16 / 21 / 26). Portrait phone layout with a swipe deck (direction
lock, rubber band, fling detection, page dots) and uniform ×3 scaling; landscape
desktop layout with a sidebar. A horizontal drag pans wide tables instead of
changing the page. The Android Back button closes overlays first, then
minimises the app without stopping the music.

### 10. Library conventions

- Tracks are identified by their relative path; artist and title come from the
  file name (`Artist - Title`, or `NN - Artist - Title` for compilations), the
  album from the folder. No tag parser.
- Hashtags and covers are the player's own metadata layer, stored per node and
  synced with the catalogue; `#tag` works in search.
- Music received by a computer lands in an `От узлов` ("from nodes") folder and
  is deduplicated against the library.

## Security notes

- **Scope: trusted devices on a home LAN.** This is not an anonymity tool.
  Discovery broadcasts node id, name and role; addresses are visible to anyone
  on the network.
- **Key transport, not Diffie–Hellman.** Session secrets are RSA-encrypted to
  the client. There is no forward secrecy: a stolen node key decrypts recorded
  sessions.
- **Pairing is plaintext until trust exists**, by design: the request is signed
  by the requester's key, addressed to the scanned node, and valid for 10
  minutes (device clocks must be roughly right).
- **No cipher negotiation**, so there is nothing to downgrade to; plaintext is
  accepted only before the first secure frame.
- **APKs are signed with a locally generated debug key.** Script updates are
  signed by your computer's node key instead.
- **Not audited.** The crypto is small and uses engine primitives, but it has
  had no independent review.

## Build

Requirements:

- **Godot 4.8** editor with the 4.8 export templates (Linux and Android; the
  plugin needs `android_source.zip` from the template set).
- **JDK 17 or newer** (Godot's Java classes are compiled for 17).
- **Android SDK** with `build-tools` (`aapt2`, `zipalign`, `d8`, `apksigner`)
  and a platform (`android.jar`). Godot 4.8's exporter insists on the SDK
  package versions it expects (`build-tools/36.1.0`, `platforms/android-36`),
  even for the prebuilt APK template.
- `python3` for the APK step.
- At run time on desktop: `ffmpeg` (Opus conversion, camera capture) and
  `zbarimg` from **zbar** (QR scanning).

```bash
git clone https://github.com/SaiTsuki/enso.git
cd enso/krug
bash build.sh            # Linux binary and Android APK → ./out/
bash build.sh linux      # one target only
bash build.sh android
```

Tools are looked up in the usual places (the Steam edition of Godot, the Godot
templates directory, `ANDROID_HOME`, `JAVA_HOME`, `PATH`). To override, set the
variable or put it in `krug/build.local.sh`, which is git-ignored:

| Variable | Meaning |
|---|---|
| `KRUG_GODOT` | Godot editor binary |
| `KRUG_TEMPLATES` | export templates directory |
| `KRUG_SDK` | Android SDK |
| `KRUG_JDK` | JDK whose `javac` compiles the plugin |
| `KRUG_JAVA_HOME` | JDK whose `java` runs the SDK tools (default: same) |
| `KRUG_KEYSTORE` | APK signing keystore (default: a debug keystore is generated) |
| `KRUG_BUILD_ROOT` | scratch directory (default `~/.cache/krug-build`) |
| `KRUG_OUT` | output directory (default `krug/out`) |

The build never touches your editor's own settings: it runs a copy of the
editor with its own configuration under `KRUG_BUILD_ROOT`. Nothing is
downloaded.

## Using it

1. **Computer.** Start the Linux build (or run the project from the Godot
   editor), open *Настройки* and point *Папка* at your music folder. The
   default is the system Music folder; `KRUG_LIBRARY` overrides it.
2. **Phone.** Install `krug-v<version>-android.apk` (arm64, Android 7.0+). It
   starts with an empty library.
3. **Pair.** On the phone open *Круг → «Ключ для компа»*: a QR code appears. On
   the computer press *«Сканировать QR»*. The computer needs a camera (device
   name is stored as `camera` in `config.json`). Trust is granted on the spot.
4. **Sync.** Phones sync with their computer every 15 minutes while the app is
   open and idle, or at once when the app returns to the foreground. The phone
   says which formats it plays and pulls what it is missing.
5. **Updates.** On the computer press *«Собрать обновление»*. The source
   directory is `update_source` in `config.json` (default: the project's `app/`
   when running from source). Phones pick the package up at their next session.
6. **DJ.** Tap the note icon. Double-tap the *Сейчас играет* screen to give a
   track a flame.

All node data lives in one place, `user://krug/`:
`~/.local/share/godot/app_userdata/Круг/krug/` on Linux, the app's private
directory on Android. It holds the node key (`key.pem`), the trust store
(`trusted.json`), settings, history, tags, covers, the received catalogue, the
queue, the DJ model and pending updates. Delete the directory and the node is
new.

Android permissions: `INTERNET`, `WAKE_LOCK`, `FOREGROUND_SERVICE`,
`FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `POST_NOTIFICATIONS`. No storage
permission: the phone plays from its own private copy.

## Tests

A headless check of the DJ, the history merge and text repair; the library is
only read:

```bash
KRUG_LIBRARY=/path/to/music XDG_DATA_HOME=/tmp/krug-test \
  godot --headless --path krug -s res://tests/test_dj.gd
```

`build.sh` also refuses to export if any script fails to parse.

## Limitations

- The interface exists in Russian only.
- **The statistics window is announced, not enforced.** A phone offers its
  unsent events to its own computer in every session, whether or not a window
  is open. The window is a status shown on both devices.
- Pairing needs a camera on the computer, plus `ffmpeg` and `zbarimg`. There is
  no manual key entry.
- **Two phones cannot pair with each other from the phone UI**: only the
  computer side can scan a code. The sync logic itself treats any two trusted
  nodes the same way; what is missing is a way for phones to establish trust
  without a camera.
- LAN only: no relay, NAT traversal or remote access. A network that blocks
  broadcast breaks discovery.
- Interrupted file transfers restart from zero.
- The DJ does not hear the audio: no tempo, energy or embeddings, only
  metadata, context and history. Flames and A/B answers train the phone's local
  model only; the computer never receives them.
- Android: arm64 only, signed with a debug key. The signing alias and password
  are fixed to the Android debug defaults in `android/inject.py`.
- Desktop: Opus is converted with `ffmpeg`; without it only MP3, Ogg Vorbis and
  WAV play.
- Track metadata comes from file names. Files named otherwise show up without
  an artist.

## Repository layout

```
krug/
  app/core/     library, players, P2P session and trust, crypto, updates, DJ, history
  app/ui/       shell and pages, drawn in code
  android/      Java plugin (foreground audio service) and the Gradle-less APK pipeline
  fonts/        Nimbus Mono PS, with its license
  tests/        headless checks
  build.sh      build; build_env.sh resolves the tools
```

This repository is a curated mirror of the author's working copy. Development
tooling, personal data and build artefacts are not published, and each snapshot
here has passed a scan for private paths, keys and identifiers.

## Third-party components

- **Nimbus Mono PS** Regular and Bold (`krug/fonts/`), © URW++ Design &
  Development, from the URW Base 35 set. Licensed under the GNU Affero General
  Public License v3 with an exemption for embedding in documents; see
  `krug/fonts/LICENSE` and `krug/fonts/COPYING`. These files are not covered by
  this repository's license.
- **Godot Engine** (MIT) is not included; the build links against its export
  templates.

## License

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](https://github.com/the-shop/mitnc/blob/v1.1/LICENSE)

**MIT + No Capture License (MITNC-1.1).** MIT-style permission to use, copy,
modify, distribute and sell, for everyone except *Excluded Parties*: AI labs
that train on publicly available works and then hold public research back, or
gate their frontier models to a chosen few. All text-and-data-mining rights
are reserved against them. The full text is in [LICENSE](LICENSE); the license
itself lives at [the-shop/mitnc](https://github.com/the-shop/mitnc).

This makes the project *source-available* rather than OSI open source, and
GitHub lists the license as `Other`. Every source file carries the SPDX
header. The fonts in `krug/fonts/` are not covered by this license (see
above).
