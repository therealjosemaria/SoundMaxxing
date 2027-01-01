<p align="center">
  <img src="docs/images/icon.png" width="128" alt="SoundMaxxing icon">
</p>

<h1 align="center">SoundMaxxing</h1>

<p align="center">
  <b>Your Mac's sound on every speaker at once, in perfect sync.</b><br>
  Bluetooth speakers, the Mac's own speakers, monitors and TVs, and iPhones and iPads through Safari.
  Any app, Spotify and YouTube included. Free and open source.
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#how-it-compares">How it compares</a> ·
  <a href="#install">Install in one step</a> ·
  <a href="#use">Use</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#load-test">Load test</a> ·
  <a href="#questions">Questions</a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="880" alt="The SoundMaxxing panel playing on five devices, next to an iPhone playing along">
</p>

## Features

### 📍 In your menu bar

<p align="center">
  <img src="docs/images/menu-bar.png" width="480" alt="The SoundMaxxing icon in the menu bar, circled in red"><br>
  Click its icon (circled), or SoundMaxxing in the Dock, and its panel opens:
</p>

<table>
  <tr>
    <td width="46%"><img src="docs/images/panel-dark.png" alt="The panel: Multi-Speaker on, five devices on, each with its own volume and a speaker in front that mutes it"></td>
    <td>
      <h3>🔊 One switch, every speaker</h3>
      <p>Turn on <b>Multi-Speaker</b> and tick what should play: the Mac's speakers, a Bluetooth speaker,
      a monitor or TV, iPhones and iPads. Each gets its own slider, and the speaker in front of it
      mutes it.</p>
      <p>The volume keys keep working and turn everything up or down together, keeping the balance.
      A Bluetooth speaker's own buttons move its slider.</p>
    </td>
  </tr>
  <tr>
    <td>
      <h3>📱 iPhones and iPads join through Safari</h3>
      <p>Click <b>+</b> and scan the code with its camera, or send it the link with <b>AirDrop</b>; then
      tap play. No app to install.</p>
      <p>It keeps playing with the screen locked, shows Play and Stop on the lock screen, and gets
      a short name like "iPhone 1" that you can rename.</p>
    </td>
    <td width="46%" align="center"><img src="docs/images/add-dark.png" width="210" alt="The + card in the panel: a code to scan, with Done, AirDrop and Copy Link"> <img src="docs/images/phone-play-light.png" width="144" alt="The page on an iPhone: one round play button"></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/microphone-dark.png" width="300" alt="The microphone question inside the panel: Allow Once, Always Allow, Don't Allow"></td>
    <td>
      <h3>⏱️ Sync in about a second</h3>
      <p>Every device is lined up on its own from the delay it reports, so nothing echoes. Click
      <b>Sync</b> and, if you let it, the microphone hears a quiet click from each device and fixes
      what devices don't report (Bluetooth speakers add their own). The music pauses for about a
      second.</p>
      <h3>🎧 Surround</h3>
      <p>Soft noise from each device in turn, measured by the microphone, sets the sliders so every
      speaker is equally loud where you sit. It sounds like one system.</p>
      <p>The microphone is used only when you allow it (<b>Allow Once</b> or <b>Always Allow</b>),
      for a moment, then turns off. Nothing is recorded or saved.</p>
    </td>
  </tr>
</table>

### 🎯 Every speaker plays the same moment

<p align="center">
  <img src="docs/images/timing.svg" width="820" alt="Each device is fed early by its own delay, so all of them play the same moment together">
</p>

SoundMaxxing holds each device's sound back by just the right amount, from the delay it reports (or the
microphone measured), so a slow Bluetooth speaker and the Mac's own speakers are heard together.

### 🎬 Lip sync for video

<table>
  <tr>
    <td width="50%" align="center"><img src="docs/images/lipsync-on.png" width="300" alt="Lip sync on: the subtitle appears with the lips, the pendulum flashes in the middle, +1 ms"><br><b>On:</b> the sound lands 1 ms after its picture</td>
    <td width="50%" align="center"><img src="docs/images/lipsync-off.png" width="300" alt="Lip sync off: the lips move but the words haven't come yet, the pendulum flashes past the middle, +340 ms"><br><b>Off:</b> the words come 340 ms after the lips</td>
  </tr>
</table>

Speakers take time to play, and a Bluetooth speaker in the mix makes the whole system about 0.3 s
late. With **Lip Sync for Video** on, SoundMaxxing tells video players exactly how long its speakers
take, the way Bluetooth headphones do, so YouTube, Safari, Chrome and the TV app hold the picture back
to match. Measured with Apple's own video machinery (what Safari uses): the sound lands **1 ms** after
its picture. Turn it on in **Options > Lip Sync for Video**; it adds a small audio driver once (your
Mac asks for its password).

### ⚙️ Under the hood

- 🎼 Lossless sound to iPhones and iPads, with high-quality sample rate conversion everywhere.
- 📶 Wi‑Fi that holds up: the music is sent as priority traffic, each network gets a device limit
  (up to 24 by default, tested silently), and a device that can't keep up gets lighter sound
  instead of dropouts.
- 🔄 Re-syncs by itself when something changes: a speaker reconnects, the Mac's sound format changes,
  or an iPad switches to Bluetooth headphones. No need to click Sync.
- 🔵 Bluetooth speakers paired with the Mac show up even when disconnected; ticking one connects it.
- ⌨ A command line for scripts and shortcuts: `soundmaxxing on`, `sync`, `list` and more (see
  [Command line](#command-line)).
- 🎛 A **Multi-Speaker** switch for Control Center on macOS 26, in a build made with Xcode.

## Why

- Spotify on a Mac can't list Bluetooth speakers. They aren't Spotify Connect devices, so Spotify
  just plays through the Mac's sound output.
- macOS can combine outputs into a "Multi-Output Device", but every speaker has its own delay
  (a Bluetooth speaker is about 100 ms behind the Mac's speakers, a TV more), so they echo, and the
  volume keys stop working.
- SoundMaxxing plays the sound itself, on every speaker, on one shared timeline.

## How it compares

From each maker's own documentation, checked on 31 December 2026, with the sources under the table. We
haven't tested the other apps; macOS's Multi-Output Device we have used.

<!-- The app names stand upright, so all five columns fit a phone. -->
| | <img src="docs/images/compare/soundmaxxing.svg" alt="SoundMaxxing" width="22" height="150"> | <a href="https://rogueamoeba.com/airfoil/mac/"><img src="docs/images/compare/airfoil.svg" alt="Airfoil" width="22" height="150"></a> | <a href="https://getaudiosync.vercel.app/"><img src="docs/images/compare/audiosync.svg" alt="AudioSync" width="22" height="150"></a> | <a href="https://github.com/nelitow/ultrabass9000"><img src="docs/images/compare/ultrabass.svg" alt="ULTRABASS:9000" width="22" height="150"></a> | <a href="https://support.apple.com/guide/audio-midi-setup/play-audio-through-multiple-devices-at-once-ams7c093f372/mac"><img src="docs/images/compare/multi-output.svg" alt="Multi-Output Device" width="22" height="150"></a> |
| --- | :---: | :---: | :---: | :---: | :---: |
| 💸 Free | ✅ | ❌ | ✅ | ✅ | ✅ |
| 🔈 Mac, Bluetooth and TV speakers | ✅ | ✅ | ✅ | ✅ | ✅ |
| 📱 iPhones and iPads | ✅ | ⚠️ | ❌ | ❌ | ❌ |
| 🔁 Syncs in one step | ✅ | ✅ | ❌ | ❌ | ❌ |
| 🎙 Microphone sync | ✅ | ❌ | ✅ | ✅ | ❌ |
| 🔊 Equal loudness | ✅ | – | – | ❌ | ❌ |
| 🎬 Lip sync for video | ✅ | ❌ | ❌ | ❌ | ❌ |
| ⌨️ Volume keys work | ✅ | – | – | ⚠️ | ❌ |
| 📡 AirPlay, Sonos, Cast | ⚠️ | ✅ | ⚠️ | – | – |
| 🎚 Equalizer | ❌ | ✅ | ✅ | ✅ | ❌ |

✅ yes · ⚠️ partly · ❌ no · – not stated by its maker

- **SoundMaxxing:** iPhones and iPads play in Safari, with no app. The microphone measures every
  device at once, in about a second. AirPlay only for speakers macOS itself offers as a sound output,
  which we haven't tested; no Sonos or Cast.
- **Airfoil** ([product page](https://rogueamoeba.com/airfoil/mac/),
  [delays and sync](https://rogueamoeba.com/support/knowledgebase/?showArticle=Airfoil-AudioLatency)):
  paid, with a free trial. Keeps its speakers in sync by itself, with sliders for a speaker that's
  still off. Plays to AirPlay, HomePod, Sonos, Chromecast and Bluetooth, with about 2 s of delay on
  AirPlay and Chromecast; iPhones and iPads need its free Airfoil Satellite app. Not intended for
  video, says its maker. Has an equalizer.
- **AudioSync** ([website](https://getaudiosync.vercel.app/)): free and open source, in beta. You set
  each speaker's delay, or the microphone measures them one after another. AirPlay and Google Cast
  (Cast one speaker at a time); its lag gets in the way of video. A 10-band equalizer.
- **ULTRABASS:9000** ([README](https://github.com/nelitow/ultrabass9000)): free and open source. The
  microphone measures each output's delay in turn (timing only, not loudness). The volume keys work
  once you allow Accessibility access. A 5-band equalizer per device; Bluetooth delay makes it a poor
  fit for video, says its README.
- **Multi-Output Device** ([Apple's guide](https://support.apple.com/guide/audio-midi-setup/play-audio-through-multiple-devices-at-once-ams7c093f372/mac)):
  built into macOS; plays the same sound through several devices. In our use it didn't line them up,
  so they echoed, and the volume keys stopped working.

SoundMaxxing is made for the speakers around your Mac and the iPhones and iPads in the room, lined up
with no fiddling. For AirPlay, Sonos or Google Cast speakers, Airfoil handles all three and AudioSync
handles AirPlay and Cast.

## Install

**One step.** Paste this in Terminal and press Return:

```sh
curl -fsSL https://raw.githubusercontent.com/therealjosemaria/SoundMaxxing/main/install.sh | bash
```

<p align="center">
  <img src="docs/images/install-terminal.png" width="760" alt="Terminal with the line pasted: it downloads SoundMaxxing, offers lip sync for video, and says SoundMaxxing is ready, in your menu bar">
</p>

The button at the right of the line copies it. Terminal opens with ⌘Space, then typing Terminal and
pressing Return.

It downloads SoundMaxxing (a Universal app: native on Apple silicon, and it runs on Intel Macs too),
puts it in Applications and in the Dock, opens it, and offers lip sync for video (your Mac password,
once). Nothing to build, no developer tools, no account. Run it again any time to update. Needs
macOS 14.2 or later.

**Lip sync for video** is for watching videos and movies: the picture waits for your speakers, so lips
and words match, even with a Bluetooth speaker's delay ([how it works](#-lip-sync-for-video)). It's
the one question the installer asks. It adds a small audio driver, so your Mac asks for its password
once. Saying no is fine: it's in the panel any time, under **Options (⋯) > Lip Sync for Video**.

**Or by hand**, from a copy of this repository:

```sh
git clone https://github.com/therealjosemaria/SoundMaxxing.git
cd SoundMaxxing
./build.sh install
```

- It needs Apple's free command line tools (`xcode-select --install`), and no certificate: macOS asks
  for its permissions either way.
- With the full Xcode app, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
  and a free "Apple Development" certificate (Xcode > Settings > Accounts), it also builds the
  Control Center switch and signs with that certificate, so macOS keeps its permissions across
  updates.
- `./build.sh release` makes the download the Terminal line uses (`build/SoundMaxxing.zip`, on the
  [Releases](https://github.com/therealjosemaria/SoundMaxxing/releases/latest) page): both kinds of
  Mac, ad-hoc signed (signed by the build itself, with no Apple certificate), without the Control
  Center switch.

## Uninstall

In the panel: **Options (⋯) > Uninstall SoundMaxxing…**. Or in Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/therealjosemaria/SoundMaxxing/main/uninstall.sh | bash
```

Either one gives your Mac its sound back, moves the app to the Trash, and removes its lip-sync
driver (your Mac asks for its password), Dock icon, login item, settings and permissions.

## Use

Click SoundMaxxing in the Dock, or its icon in the menu bar ([where it is](#features)): its panel
opens under the menu bar icon. Turn on **Multi-Speaker** and tick the speakers you want. Each one has
its own volume slider; click the speaker in front of a slider to mute that device or bring it back at
the same volume, as in YouTube. A muted device keeps playing in time, silently. If they ever sound out
of step, click **Sync**.

**Options**, under ⋯ at the bottom of the panel: ask before using the microphone, open at login, lip
sync for video, uninstall, and the version.

<p align="center">
  <img src="docs/images/options-dark.png" width="330" alt="Options, opened from the ⋯ button under the panel: Ask Before Using the Microphone (ticked), Open at Login, Lip Sync for Video, Uninstall SoundMaxxing…, and the version">
</p>

When a device can't play well, a line under it in the panel says why and what helps: "Paused: it's in
the background. Open SoundMaxxing on it to play.", "Paused: its Wi‑Fi is too weak. Move it closer to
the router.", "Not connected. Open SoundMaxxing on it." or, with two Bluetooth speakers, that they can
crackle. A device playing in its browser shows the same under its button, and a shorter line on its
lock screen.

<p align="center">
  <img src="docs/images/trouble-dark.png" width="300" alt="The panel with a muted Studio Display, an iPad that isn't connected and an iPhone paused because its Wi-Fi is too weak, each with its line">
  &nbsp;
  <img src="docs/images/phone-paused-light.png" width="215" alt="That iPhone's page: a grey button, and under it: the Wi-Fi is too weak here, move closer to the router, this plays again by itself"><br>
  Left: a muted speaker, an iPad that isn't connected and an iPhone on weak Wi‑Fi. Right: that iPhone.
</p>

macOS asks for permissions the first time:

| Permission | Why |
| --- | --- |
| System Audio Recording | Capture the sound your apps play and play it through your speakers and devices (not the microphone; nothing is saved) |
| Bluetooth | List and connect your paired speakers |
| Microphone | Only for Sync and Surround, and only when you allow it |

After an update from the download, macOS asks for them again. If you chose **Don't Allow** for System
Audio Recording, switch Multi-Speaker on again and macOS asks again. If it doesn't, the panel's
**Open Settings** button goes straight to Screen & System Audio Recording, and Multi-Speaker turns on
by itself once it's allowed there.

**The microphone.** Sync and Surround ask first: *Allow Once*, *Always Allow* or *Don't Allow*
(Options > Ask Before Using the Microphone turns the question back on). While it listens, about a
second for Sync, the menu bar icon turns into a microphone and macOS shows its orange dot; then it's
off again. Without it, Sync still lines everything up from the delays devices report.

With *Always Allow*, a device that needs it is also lined up when it starts playing: a Bluetooth
speaker (its own delay isn't reported and changes each time it connects) or a TV or monitor that
doesn't state its delay. iPhones, iPads, the Mac's speakers and AirPlay report theirs.

Nothing is recorded or sent anywhere; the sound sent to iPhones and iPads stays on your local network.

**Crash reports.** If SoundMaxxing ever quits unexpectedly, the panel asks, once, whether to send a
report. It holds what failed (macOS's crash report) and the app's log from the 10 minutes before:
what was clicked in the panel and what changed, with devices called by their kind and a number
("Bluetooth speaker 1", "iPhone 2"). There's no name in it, yours, the Mac's or a device's, and no
network address. It goes to the developer only. Nothing is sent unless you choose **Send Report**.
The log stays on your Mac, where you can read it: `~/Library/Logs/SoundMaxxing/SoundMaxxing.log`.

### Bluetooth speakers

1. Pair it with the Mac once, as usual: put it in pairing mode, then System Settings > Bluetooth >
   **Connect**. SoundMaxxing doesn't pair new speakers itself.
2. From then on it's in the panel, even while it's disconnected.
3. Tick it: SoundMaxxing connects it and plays on it.

### iPhones and iPads

1. Connect it to the same Wi‑Fi as the Mac.
2. In the panel, click **+** and scan the code with its camera. It pairs at once, and the window
   closes.
3. Tap the play button on the page.

Each code pairs one device, while its window is open. Another Mac can't scan it well, so **AirDrop**
sends it the link (it opens in Safari there), and **Copy Link** copies it; either link works for 10
minutes. Any device with a browser can play this way; each gets a short name ("iPad 1", "Mac 1").

The page has one button: play or stop. It keeps playing with the screen locked and shows Play and
Stop on the lock screen. To remove one, hover over it and click ⓧ.

Any device can be renamed, the Mac's speakers too: click its name in the panel, type, then press Return
or click anywhere else; Escape leaves it as it was. A speaker keeps its own name in macOS; an empty
name brings that back. A device's round icon is its switch: click it to turn the device on or off;
it's blue while it's on.

### Control Center switch (macOS 26)

In a build made with Xcode (see [Install](#install)): open Control Center, click **Edit Controls**,
search for "SoundMaxxing" and drag **Multi-Speaker** in. macOS doesn't let apps add items inside its
own Bluetooth menu, so this is the closest option.

### Command line

The app's binary also takes commands:

```sh
alias soundmaxxing='/Applications/SoundMaxxing.app/Contents/MacOS/SoundMaxxing'
soundmaxxing list            # speakers; [x] = ticked
soundmaxxing select JBL "MacBook Pro Speakers"
soundmaxxing on              # or: off
soundmaxxing status          # each speaker's timing and volume
soundmaxxing sync            # line up every device from what it reports (no microphone)
soundmaxxing connect "JBL Flip 6"
soundmaxxing mute JBL        # silence one device (it stays in time); then: unmute JBL
soundmaxxing pages           # iPhones and iPads with the page open
soundmaxxing url             # a link that pairs an iPhone or iPad (once, within 10 minutes)
soundmaxxing tick-page iPhone
soundmaxxing shift JBL -20     # play one device 20 ms earlier, by hand (timing is automatic)
soundmaxxing lipsync install # add lip sync for video (asks for the Mac password); then: on | off
soundmaxxing uninstall       # remove everything
```

## How it works

- **One timeline:** a Core Audio [process tap](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) captures what the apps play (and mutes their own
  output). SoundMaxxing plays it on every speaker itself. A sound captured at time C is heard on every
  speaker at C + the shared delay: each speaker's callback knows when the samples it writes will be
  heard (its timestamp plus its latency) and reads the capture at exactly that moment, resampling as
  needed. Speakers can't drift apart, because their position comes from the Mac's clock every time.
- **Timing, without listening:** each speaker is fed early by its own delay. macOS reports most of it.
  What happens inside the speaker is added on top: a TV or monitor that states its audio delay in
  its [EDID](https://en.wikipedia.org/wiki/Extended_Display_Identification_Data) (the details a display sends the Mac) gets that; other displays get a typical 70 ms; a Bluetooth speaker is
  assumed to take 200 ms in all, of which macOS reports part. While it plays, every two seconds
  SoundMaxxing reads all of this again and follows any change, such as a speaker reconnecting or a
  sample rate change.
- **What runs when:** only what keeps the sound in sync, each as seldom as that allows. Off, nothing
  runs on a timer; resting (no app has played for a minute), almost nothing. What it costs the Mac is
  under [The Mac itself](#-the-mac-itself).

  | What | Off | Playing | Resting | Why |
  | --- | :---: | :---: | :---: | --- |
  | 🔊 Sound to each speaker | – | 10 ms | – | Each sample is read for the moment it's heard |
  | 🔊 Sound to iPhones and iPads | – | 10 ms | – | Each 21 ms chunk leaves within 10 ms |
  | 🔁 Timing check | – | 2 s | – | Follows reconnects, rate changes and dropouts |
  | 🔁 iPhone and iPad clock | – | 1 s | – | A ping keeps each on the Mac's clock |
  | 📶 iPhone and iPad report | – | 2 s | – | Says how its Wi‑Fi is keeping up |
  | 📶 Wi‑Fi test | – | once | – | Once per new network: how many devices it carries |
  | 🎙 Microphone | – | on use | – | Sync and Surround only, about a second, if you allow it |
  | 🔌 Speakers joining or leaving | ⚡ | ⚡ | ⚡ | Followed within a second |
  | 🎚 Volume | ⚡ | ⚡ | ⚡ | Every speaker follows the volume keys |
  | 🔋 Is any app playing? | – | 10 s | ⚡ | Rests after a minute of silence; wakes in 0.5 s |
  | 🎬 Lip-sync signal | – | 1 s | 1 s | While lip sync is on: its output goes if the app quits |
  | 🖥 Panel | 2 s | 2 s | 2 s | Only while it's open |

  – nothing · ⚡ only when macOS reports a change · a time: how often. Waking from rest, the Mac's
  output is muted for that half second, so nothing comes out undelayed.
- **Sync with the microphone:** every device, and one reference (the Mac's own speakers when they
  play), plays a quiet 30 ms click, 250 ms apart. The microphone is recorded inside the capture (never
  started on its own: on macOS 26.6 that froze the audio service), so the clicks and the recording
  share one clock. Each device is corrected by how far its click arrived from the reference's. The
  music pauses for about a second. A Bluetooth speaker's measurement is kept only while it stays
  connected (restarting SoundMaxxing keeps it). When macOS's sound service restarts (installing or
  removing the lip-sync driver restarts it), the speaker gets a new device number, so it goes back to
  the typical Bluetooth delay until the next Sync (for the JBL Flip 6 measured here, about 30 ms
  late). Turning the microphone on and off restarts the capture,
  and for that moment the apps' sound would come out of the Mac's own output undelayed, so that output
  is muted until the new capture is running (the same for a sample rate change).
- **Sync without the microphone:** reads every delay again, starts each speaker's stream afresh
  (clearing what a speaker built up, such as a Bluetooth speaker's buffer after a dropout), picks the
  shortest shared delay that covers everyone, and has each iPhone and iPad lock onto the Mac's clock
  again. Corrections made by hand (`soundmaxxing shift`) are kept.
- **Lip sync:** a small audio driver (`Driver/`, an [AudioServerPlugIn](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in) carried inside the app) adds an
  output named SoundMaxxing that plays nothing itself. While Multi-Speaker plays it's the Mac's
  output: apps play to it, SoundMaxxing captures their sound as always, and the output reports the
  shared delay (plus the 23 ms an app's sound takes to reach the capture, measured) as its latency.
  Video players already wait for an output's latency, as they do for Bluetooth headphones. The
  output exists only while SoundMaxxing keeps it (a heartbeat each second), so if the app quits or
  crashes it disappears within five seconds and macOS goes back to the Mac's own speakers. Its volume
  is the volume keys', on the Mac speakers' own scale.
- **Surround:** each device plays 0.6 s of soft [pink noise](https://en.wikipedia.org/wiki/Pink_noise) in turn (a steady hiss, like rain, that covers every pitch evenly); the microphone measures it between
  300 Hz and 6 kHz, minus the room's own noise. The sliders are set so every device matches the
  quietest one (one far quieter than the rest stays at full instead), then it checks once more. The
  Mac's own speakers sit next to its microphone, so their reading is lowered by 9 dB.
- **iPhones and iPads:** the page locks to the Mac's clock with ping round trips. Safari 18.4 and later
  report their own output delay (much longer with Bluetooth headphones), and the Mac sends that
  device's sound that much earlier. Older versions get a typical 30 ms. A report can fall short: the
  iPad tested here takes 17 ms longer than it reports (between 16.9 and 17.6 ms in every microphone
  Sync so far), while the iPhone's report is right to 1 ms. Sync with the microphone measures the
  difference and remembers it for each device, so one Sync is enough.
- **Sound quality:** every conversion uses a 64-tap [windowed-sinc](https://en.wikipedia.org/wiki/Sinc_filter) interpolator, flat to about 20 kHz
  with unwanted tones below −94 dB. A speaker on the same clock as the capture (normally the Mac's own)
  gets the samples exactly, with no conversion. iPhones and iPads get their sound already converted
  to their own sample rate, so the browser never converts it (Safari would use linear
  interpolation), and play it as one continuous stream with no seams between chunks.
- **Sending to iPhones and iPads:** chunks of 1024 frames, 16-bit, compressed without loss in the
  style of [FLAC](https://en.wikipedia.org/wiki/FLAC) (mid/side channels, a fixed predictor, Rice codes): the same sound in less Wi‑Fi time,
  about 1 Mbit/s per device for music (two-thirds of uncompressed), almost nothing for silence.
- **Priority:** the WebSocket server runs on plain sockets (not Network.framework, which can't set the
  mark), and every packet carries [DSCP](https://en.wikipedia.org/wiki/Differentiated_services) AF41, the mark for interactive video. Routers map it to the Wi‑Fi video
  queue for their half of the trip, and macOS sends it in the same queue from the Mac. When the Wi‑Fi
  is full, the music goes first and other traffic (a movie, a download) waits a moment or steps down
  its quality. Video players buffer ahead for exactly this; the music can't. Whether a router honors
  the mark varies; most do.
- **Watching each device:** the server knows when each device has acknowledged each message (TCP), so
  it sees a queue building within a second. Sound older than a moment is dropped rather than sent
  late. A device whose Wi‑Fi can't keep up gets 12-bit sound (then 10-bit), with dither, so it stays in
  time with a little more hiss; it returns to full quality after 30 seconds of keeping up.
- **How many devices:** each network (recognized by its router's hardware address, which needs no
  permission) starts with a limit of 24 iPhones and iPads. The first time one plays on a new network,
  a silent test of under 10 seconds sends it extra filler in steps (4 to 40 devices' worth) and stops
  at the first sign of a queue. A network that can't carry about 40 devices' worth gets a lower limit,
  so the music uses at most about half of what it can carry. The test never raises the limit, because
  one device can't show the overhead of many separate devices; real use does: a device that has to
  wait gets in once the network has been calm for a minute, and the limit goes back down if that
  brought strain. The test runs again if the Mac's own signal changes a lot (it was moved).
- **A busy network:** new devices wait while any playing one shows strain. A device that keeps
  breaking up even with lighter sound is paused (its icon turns orange) and resumes on its own after
  30 seconds of calm, longer if it breaks up again. That device usually has the weakest signal, and
  a weak signal takes the most airtime, so pausing it frees the most room for everyone.
- **A device that falls behind by itself:** nobody waits for it. What a device reports it needs counts
  only up to 250 ms (they need about 65 ms), so one that needs more breaks up; it's paused after three
  checks (6 seconds), since lighter sound can't help it, and tries again later. Its page tells the Mac
  whether it's in front, so one paused in the background plays again as soon as it's opened. The Mac
  and the device both say why (see [Use](#use)).
- **Volume:** the volume keys turn every speaker down by the same number of dB, so a balance holds at
  any volume and they all reach silence together. A speaker whose own volume macOS can set (a
  Bluetooth speaker) uses it for its slider: the balance is set in the speaker itself, at full digital
  level, its own buttons move its slider, and all the way right is its normal maximum. For other
  speakers (most monitors) the slider is a trim in dB, 48 dB of range, and software does it all.
  Following the volume keys with a speaker's own volume too was tried and dropped: speakers don't
  follow macOS's model of their volume scale closely (the JBL went silent a quarter of the way down).
  Each speaker gets its own volume back when it stops playing.
- **Starting volume:** a new Bluetooth or AirPlay speaker starts 6 dB lower, since one turned all the
  way up is usually much louder than the Mac's own speakers. Surround evens them out properly.

## Load test

How many speakers, iPhones and iPads one Mac can feed, and where it starts to strain. Measured on
30 December 2026, with every speaker and device muted, on this setup:

| | |
| --- | --- |
| 💻 Mac | MacBook Pro 14-inch (Apple M1 Pro, 2021), macOS 26.6 |
| 📶 Router | TP-Link Archer VR1600v, Wi‑Fi 5 (802.11ac), [WMM](https://en.wikipedia.org/wiki/Wireless_Multimedia_Extensions) (Wi‑Fi priority) on |
| 📡 Wi‑Fi | 5 GHz, channel 149, 80 MHz wide; the Mac's signal −72 [dBm](https://en.wikipedia.org/wiki/DBm) (fair), link 390 Mbit/s |
| 📱 Receiving | an iPad and an iPhone near the router, both playing at once |
| 🔈 Also playing | the Mac's speakers and an HDMI monitor |
| 🎼 One device's worth | one uncompressed stream, 1.4 Mbit/s; real music, lossless, is about 1.0 Mbit/s |

### 📶 Wi‑Fi: how much it carried

<p align="center"><img src="docs/images/wifi-load.svg" width="860" alt="Wi-Fi load test: sent and carried Mbit/s at 2, 8, 16, 32, 64 and 96 devices' worth"></p>

| Devices' worth | Sent, Mbit/s | Carried, Mbit/s | iPad | iPhone | Result |
| ---: | ---: | ---: | --- | --- | :---: |
| 2 | 2.8 | 2.8 | ping 7 ms, nothing late | ping 8 ms, nothing late | ✅ |
| 8 | 11.3 | 11.3 | ping 9 ms, nothing late | ping 9 ms, nothing late | ✅ |
| 16 | 22.7 | 22.6 | 2 late chunks | one Wi‑Fi stall: 67 late chunks, a 0.6 s wait | ⚠️ |
| 32 | 45.3 | 45.3 | ping 20 ms, nothing late | ping 18 ms, nothing late | ✅ |
| 64 | 90.7 | 59.3 | sound late, waits up to 1.7 s | sound late, waits up to 3.1 s | ❌ |
| 96 | 136 | 62.1 | sound late | sound late | ❌ |

Pings are the 95th percentile. 15 seconds after the extra load stopped, both were back to nothing
late. The iPad alone, later, carried 64 devices' worth with no queue: the device with the weakest link
(here the iPhone, near the floor) sets the pace for everyone.

**So:** this Wi‑Fi carried about **45 Mbit/s cleanly** and topped out near 60. The default limit of
**24 iPhones and iPads** is about 25 Mbit/s of real music: roughly half of the clean amount, leaving
room for everything else on the network and for the extra overhead of many separate devices.

### 💻 The Mac itself

Everyday use on the same M1 Pro (8 cores, 16 GB), measured on 1 January 2027:

| SoundMaxxing | CPU | Memory |
| --- | ---: | ---: |
| Off, or resting | 0% | 50 MB |
| Playing to a monitor and the Mac's speakers | 3% of one core | 50 MB |
| Playing to a monitor, a Bluetooth speaker, an iPhone and an iPad | 8% of one core | 50 MB |

8% of one core is about 1% of the whole chip, and 50 MB is 0.3% of its memory. While the MacBook's own
speakers play anything, even silence, macOS's sound processing adds about 29% of one core, as it does
for any app.

With more iPhones and iPads, from the load test's simulated devices (all at one sample rate) and the
Wi‑Fi test above:

| iPhones and iPads | Mac, CPU of one core | Wi‑Fi traffic | On the test Wi‑Fi | Delay |
| ---: | ---: | ---: | --- | --- |
| 10 | 11% | 10 Mbit/s | ✅ | 0.17 s |
| 24, the default limit | about 15% | 25 Mbit/s | ✅ about half of what it carried cleanly | 0.17 s |
| 50 | 21% | 50 Mbit/s | ⚠ past the 45 Mbit/s it carried cleanly | late sound likely |
| 100 | 34% | 100 Mbit/s | ❌ past its 60 Mbit/s top | breaks up |
| 200 | 51% | 200 Mbit/s | ❌ | breaks up |

Each device adds about 0.2% of one core, close to a straight line (the chart below), and an estimated
0.1 MB of memory for its connection. 24 devices is about 2% of the whole chip. The Wi‑Fi runs out long
before the Mac does: that's why the limit starts at 24 and the silent Wi‑Fi test lowers it on slower
networks. The delay is the same shared delay as everywhere (about 0.17 s); it stays there while the
network keeps up, and past that a device's sound arrives late and breaks up.

<p align="center"><img src="docs/images/mac-load.svg" width="860" alt="Mac load test: CPU used at 10, 50, 100, 150 and 200 simulated devices; 300 was too many"></p>

Simulated devices on the same Mac: up to **200 played with no gaps**, every chunk on time (95% within
24 ms of being sent), using about half of one CPU core. At 300 the app stopped answering. The Mac is
not what limits a normal setup; the Wi‑Fi is.

### 🎚️ How the limit is set on your network

<p align="center"><img src="docs/images/device-limit.svg" width="860" alt="The limit starts at 24, a silent test on first play sets it to 60% of the clean amount (never above 24), and real use adjusts it by one"></p>

Each network (recognized by its router) gets its own limit, so it changes with where you are:

| The silent test carried cleanly | Limit |
| ---: | :---: |
| 40 devices' worth or more | **24** (the default) |
| 32 | 19 |
| 24 | 14 |
| 16 | 9 |
| 8 | 4 |
| 4 | 2 |

- 🔇 **First play on a new network:** a silent test of under 10 seconds sends one device extra filler
  in steps (4, 8, 16, 24, 32, 40 devices' worth) and stops at the first sign of a queue. The limit
  becomes 60% of the last clean step, never above 24.
- ⏫ **Learning from use:** when someone has to wait and the network has been calm for a minute, the
  limit goes up by one (to 64 at most). If that brings strain within a minute, it goes back down.
- 📍 **The Mac moved:** if its own Wi‑Fi signal changes by 8 dB or more, it tests again.
- 🛟 **A busy moment** (someone else's download): a device that can't keep up gets lighter sound
  (12-bit, then 10-bit) instead of gaps, new devices wait, and a device that keeps breaking up pauses
  for 30 seconds (longer if it happens again) and resumes on its own.

The question mark next to **+** in the panel shows this network's limit.

### ⚖️ Trade-offs

| More of… | Costs | What SoundMaxxing does |
| --- | --- | --- |
| 🔵 Bluetooth speakers | About 0.2 s more delay for everyone: every device waits for the slowest | Measures each one; the delay stays as short as the slowest device allows |
| 📱 iPhones and iPads | Wi‑Fi airtime, about 1 Mbit/s each | The device limit above, priority marking, lighter sound only under strain |
| 📶 A weaker or busier Wi‑Fi | A lower clean amount | The silent test lowers the limit; live checks hold new devices back |
| 🎼 Sound quality | Bandwidth | Lossless by default; fewer bits only for a device that can't keep up, and back after 30 calm seconds |

Typical shared delay: 0.12 s for the Mac's own speakers alone, about 0.17 s with a monitor or
iPhones and iPads (it was 0.17 s throughout the test above), about 0.3 s with a Bluetooth speaker.
Music doesn't mind; video on the Mac can look ahead of its sound by that much.

On an older router, 2.4 GHz or a weak signal, expect a lower limit: the test above finds it on its own.

## Limits

- Without Lip Sync for Video, video on the Mac looks ahead of its sound by the shared delay (a few
  hundred ms with a Bluetooth speaker). An app that ignores an output's latency (rare) stays ahead
  even with it.
- iPhones and iPads: a phone call, Siri or another app's sound pauses the page; it resumes on its own
  when iOS allows, otherwise its button shows Resume. With Safari in the background, iOS can hold the
  page back by a second or more; it's paused until it's opened again.
- Two Bluetooth speakers on one Mac share its Bluetooth, and macOS then keeps changing their delay: with
  AirPods connected, a JBL's changed 60 to 130 times a minute, and it hissed until it reconnected. The
  panel says so; for clean sound, connect one to another device that plays SoundMaxxing. 15 seconds
  after the other one stops, the one that played on starts its stream afresh, which clears it (as
  turning it off and on does).
- The sound sent to iPhones and iPads isn't encrypted (that would need a certificate on each device).
  Pairing keeps other devices from playing your Mac's sound, but someone recording the Wi‑Fi could
  hear what a paired device plays.
- Without the microphone, SoundMaxxing can only use the delay a device reports or a typical one.
  Some Bluetooth speakers add a delay they don't report, and it changes each time they connect: Sync
  with the microphone fixes that. `soundmaxxing shift <name> <ms>` adjusts by hand; `reset-timing`
  goes back to automatic.
- Timing is exact where the Mac (and its microphone) sits; every metre of extra distance to a speaker
  adds about 3 ms.
- A Bluetooth speaker far from the Mac, or behind a wall, can drop out for a moment and then play a
  little late: it lengthens its own buffer to ride out the gaps, which the Mac can't see. Keep it within
  a few metres of the Mac, or press Sync again.
- The app isn't [notarized](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) (Apple's check for apps from outside the App Store, which needs a paid developer account). The Terminal line installs it without questions; a copy downloaded with a
  browser needs **Open Anyway** once, in System Settings > Privacy & Security.
- If SoundMaxxing's icon isn't in the menu bar, the menu bar is full: macOS hides the icons that
  don't fit, leftmost first. ⌘-drag another icon off the menu bar to make room, then ⌘-drag
  SoundMaxxing's next to Control Center to keep it in view.

## Questions

**How do I play my Mac's sound on two Bluetooth speakers at once?**
Pair both with the Mac, tick them in SoundMaxxing's panel and turn on Multi-Speaker. Each speaker is
fed early by its own delay, so they play together instead of echoing. macOS's own Multi-Output Device
also plays to several, but in our use they echoed.

**Can I use my iPhone or iPad as a speaker for my Mac?**
Yes. Click **+** in the panel, scan the code with its camera and tap play. It plays in Safari, with
no app to install, in sync with the other speakers.

**Is there a free alternative to Airfoil?**
SoundMaxxing is free and open source (MIT). It plays to the Mac's speakers, Bluetooth speakers,
displays and TVs, and iPhones and iPads; unlike Airfoil, not to Sonos or Chromecast. See
[How it compares](#how-it-compares).

**Does it work with Spotify, YouTube and Apple Music?**
Yes, and with any other app: it plays everything the Mac plays.

**Why is video ahead of the sound with a Bluetooth speaker?**
The speaker's own delay. Options › Lip Sync for Video makes video players wait for your speakers.

**Does it need the internet or an account?**
No. The Mac and your iPhones and iPads talk over your own Wi‑Fi; nothing is sent anywhere, unless
you choose to send a crash report.

## Progress

Updated with every change.

**Done**

- Multi-Speaker: every speaker, iPhone and iPad on one shared timeline, with any app.
- Timing: automatic from what devices report; Sync with or without the microphone (about a second,
  asking first); Surround for equal loudness.
- Sound: windowed-sinc conversion, exact copies on the capture's own clock, lossless streaming with
  an automatic lighter fallback.
- Network: priority marking (DSCP AF41, confirmed on the Mac's packets), a per-network device limit
  with a silent Wi‑Fi test, pausing a device that keeps breaking up.
- Volume: the volume keys scale every speaker by the same dB; a Bluetooth speaker's slider is its own
  volume; 48 dB sliders.
- No sound slips out of the Mac undelayed while the capture restarts.
- A Bluetooth speaker's measured timing survives restarting SoundMaxxing.
- The menu bar icon starts where macOS puts every new app's icon, on the left of the others.
  ⌘-drag moves it anywhere, and macOS remembers.
- Renamed from Speaker Sync to SoundMaxxing; settings and paired iPhones and iPads carry over.
- In the Dock: clicking it (or opening the app) opens the panel; at login it stays in the menu bar.
- One-line uninstall (`uninstall.sh`, or Options > Uninstall SoundMaxxing…).
- Load test written up with the setup, charts, the per-step results, how the limit is set, and the
  trade-offs.
- Colours: the panel keeps macOS's own (your accent colour, orange for the microphone); the logo is
  black and white, and the iPhone and iPad page and these pictures use Apple's system blue, black,
  white and grey.
- Pictures for this page come from the app itself (`SOUNDMAXXING_DEMO`, with example devices) and
  the real iPhone page; `docs/images/make-pictures.mjs` takes them all.
- How it compares: checked against each maker's own documentation, with a source for every app. That
  corrected Airfoil, which does keep its speakers in sync by itself. The app names stand upright so the
  table fits a phone, and the details sit under it.
- Every picture and diagram on this page has its heading. The timing picture shows its time scale
  (0 to 300 ms) and each device's own delay, and the microphone picture shows the question as it
  looks now; question windows fit their content exactly.
- Lip sync for video, for everyone: the driver (`Driver/`) ships inside the app, Options > Lip Sync for
  Video installs it with one password prompt, the installer offers it, uninstalling removes it, and
  its volume follows the Mac speakers' own curve.
  How it works: it adds an output while Multi-Speaker plays; the Mac plays to it, and it tells apps the
  shared delay plus 23.3 ms (measured: the time an app's sound takes to reach the capture), so video
  players hold the picture back to match. Checked with the machinery Safari's video player uses: the
  sound arrives 1 ms after its picture. Chrome sees the delay too. It adds no CPU load, and the
  volume stays where it was when it switches. `LipSync.swift` does nothing on a Mac without the
  driver.
- Free install in two steps: copy the line, paste it in Terminal. It downloads a ready-made app
  (`./build.sh release`: Apple silicon and Intel, ad-hoc signed, so no certificate, no account and no
  name or email inside) from the Releases page, so no developer tools or building. Tested first: an
  ad-hoc signed app gets macOS's sound recording prompt and captures the sound. An update clears
  the app's old permissions so macOS asks again cleanly. If the download isn't there, it builds from
  source as before.
- The live demo page is gone; the two lip-sync screenshots show it.
- This page reads front to back: pictures first (the menu bar with SoundMaxxing's icon circled, then
  the panel, phones, Sync, lip sync), then why and how it compares, install and uninstall, use (with
  the command line), how it works, the load test and the limits.
- Checked for macOS's "Support Ending for Intel-Based Apps" notice: every part (the app, its lip-sync
  driver, the Control Center switch) has Apple silicon code, so it runs natively and the notice
  doesn't apply. It appeared once here because a test ran the download's Intel half on purpose.

- Every button works, whatever app is in front. The ones that ask something (Sync and Surround's
  microphone question, **+**, Remove, Lip Sync, Uninstall…) ask inside the panel, on a card over it,
  so the panel stays open: a question in a window of its own took a click outside the panel, which
  closed it, and an ordinary alert stayed hidden while another app was in front. Return and Escape
  answer it.
- macOS's permission questions no longer freeze the panel: SoundMaxxing asks for System Audio
  Recording itself and starts once it's allowed (the panel says so meanwhile), and lists Bluetooth
  speakers once Bluetooth is allowed. Before, everything waited for the answer.
- Surround says why when it can't measure (no microphone, or not allowed).
- Turning on lip sync asks in one sentence: "SoundMaxxing adds a small audio driver so video waits for your
  speakers."
- Options (⋯) opens in a popover laid out like a menu. A real menu from the panel didn't appear at
  all when the panel was on a second display. Checked on both displays by clicking every option; the questions take the first click.
- Permission texts say what each one is for, in a line: sound recording plays the Mac's sound on every
  speaker in sync (nothing is saved); Bluetooth finds and connects speakers; the microphone syncs them
  and evens out their volume.
- The installer says less: one line when it's done, plus the menu bar picture in terminals that show
  pictures (iTerm2, WezTerm, VS Code, kitty, Ghostty). It offers a lip-sync update only when the
  driver changed.
- Uninstalling also removes the settings from the earlier name, so a new install starts fresh.
- Pairing uses the code. **+** shows a QR code of a link with a one-time code after the `#`, a part
  browsers never send over the network. The device proves it has the code, then proves a key worked
  out from it each time it connects, answering a new challenge each time. So nobody else on the
  Wi‑Fi can pop up questions on the Mac, play its sound or turn Multi-Speaker on, and a recording of
  the Wi‑Fi can't be replayed. The Allow question is gone: the window closes by itself once the
  device has paired. Devices paired with an earlier version scan the code once more: their IDs went
  over the network in the clear, so an ID alone no longer counts. Pages from other sites are turned
  away. Checked against the real server code (33 checks, including replays, wrong and used codes,
  old IDs, Forget and other sites) and with the real page in Chrome (12 checks).
- A start that fails leaves the Mac playing normally. Before, its sound could stay on the silent
  lip-sync output.
- The panel never waits for macOS's sound service. Everything that talks to it (turning on and off,
  speakers connecting, volume, the command line) runs on SoundMaxxing's own queue, and the panel
  shows what it last read. Before, starting the capture could hold the panel for up to 1.5 s.
- After a dropout the shared delay grows by 20 ms, up to 60 ms in all, and comes back down 20 ms
  after every 5 calm minutes; Sync resets it. Before, the extra time was undone straight away.
- What a device reports can't push the shared delay past 3 s (room for AirPlay's 2 s; an iPhone's or
  iPad's report counts up to 1 s), and odd numbers in it can't crash the app.
- Efficiency. Off, SoundMaxxing runs nothing: 0% CPU, against 1.8% and 45 wake-ups a second before
  (each wake-up keeps the processor from its deepest sleep). Playing, it uses about 3% with almost no
  wake-ups, against 4.8% and 32 a second: volume changes now come from macOS as they happen instead of
  being checked five times a second, the panel is read only while it's open, and the device list is
  read again only when macOS's devices change. The biggest cost was macOS's own: while any sound runs
  on the MacBook Pro speakers, even silence, its sound services use about 29% of a core (20% plus 9%
  for voice processing) and the Mac doesn't sleep on its own. So when no app has played for a minute,
  SoundMaxxing rests: everything stops (0% for SoundMaxxing, 0.3% for macOS's sound service, nothing
  keeping the Mac awake), and it starts again about half a second after an app plays. iPhones and iPads that aren't playing send nothing over the Wi‑Fi (before: a
  ping a second and a report every two seconds), and the microphone's 3 MB buffer exists only while
  it listens.
- The shared delay has room for AirPlay speakers (about 2 s); it's capped at 3 s.
- Every timer checked against what it's for (see "What runs when" above): sound for iPhones and iPads
  is prepared every 10 ms instead of every 5 (half the wake-ups, and a chunk leaves at most 10 ms
  after it's captured), other apps are checked every 10 s instead of every 2, and an iPhone or iPad
  page that isn't playing runs nothing at all. The 2-second timing check stays: it's what notices a
  stalled capture, a sample rate change or a struggling device within a couple of seconds.
- Options shows the version at the bottom.
- The repository says what it is in the words people search for: a description that starts "Free
  macOS menu bar app", 17 topics (bluetooth-speakers, multi-output, airfoil-alternative and more),
  and a Questions section with the questions people ask.
- The README explains each technical term where it first appears (pink noise, EDID, DSCP and the
  rest), with a link to a full explanation. "What runs when" is a matrix: everything that runs, how
  often in each state (off, playing, resting) and why. The Mac itself has everyday CPU and memory, and
  what 10, 24, 50, 100 and 200 iPhones and iPads cost the Mac and the Wi‑Fi.
- Crash reports, only if you choose to send one: after a crash, the panel asks once. The app keeps a
  short log of what it does (256 KB at most, no names or addresses). Reports go to a small collector
  (`collector/`, on a Raspberry Pi behind Tailscale Funnel): it accepts small text reports only, at most
  30 an hour, files one issue per kind of crash and adds one comment a day for repeats, and holds a
  GitHub token that can only open issues. Tested end to end with a real macOS crash report.
- iPhones and iPads keep a steady volume. When the shared delay changed, they played a moment of sound
  twice or left a gap, which sounded like the volume going up and down. Now they stop the old sound
  and start cleanly, and the shared delay moves seldom: up at once with 20 ms to spare, down only after
  everyone has needed less for 30 seconds. Checked on an iPad and an iPhone: no jumps in 50 seconds,
  against over 100 a minute before.
- Fine-Tune Timing left Options: timing is automatic, and Sync measures what devices don't report. It
  stays on the command line (`soundmaxxing shift`, `reset-timing`).
- Renaming an iPhone or iPad works like renaming a file in Finder. Click its name (it's highlighted
  under the pointer, which turns into a text cursor), type, then press Return, click the check in the
  field or click anywhere else; Escape leaves it as it was. Each one has its own remove button (ⓧ,
  on hover), which replaces Options > Forget iPhones and iPads….
- The round icon is each device's switch, as in Control Center: click it to turn the device on or
  off; it's blue while it's on (paler while Multi-Speaker is off). The check on the right of every row
  is gone, and the rest of the row no longer switches, so renaming and removing can't switch a device
  by accident.
- The local API (command line, Control Center switch) answers only requests addressed to 127.0.0.1
  or localhost, which stops a website that points its own name at the Mac ([DNS rebinding](https://en.wikipedia.org/wiki/DNS_rebinding)), and it
  checks its numbers. Its test endpoints need `SOUNDMAXXING_TEST_API=1`.
- Sync lines up iPhones and iPads in both directions. A device's timing correction stopped at zero, so
  once a Sync had heard a device early, later Syncs couldn't move it either way. An iPhone kept a
  −108 ms correction that cancelled its own 21 ms output delay, so it played at least 21 ms behind the
  other speakers, and Sync couldn't fix it. Corrections now apply in full; the stuck ones are dropped
  once, and the device goes by its own report until the next Sync. Checked against the real server
  code (25 checks) and on this Mac, where the iPhone is now timed 21 ms earlier.
- A device that stops reporting no longer holds every device back. Safari slows the timers of a page
  that isn't on screen, so its reports can pause; an iPhone's last report, from a moment its sound
  arrived a second late, kept every device 1.09 s late until it reported again. A report older than
  6 seconds now counts as a new device's typical 130 ms.
- Sync leaves an iPhone or iPad as it was when its reading can't be right. A reading that says a
  device played before its browser handed the sound over means its clock reading was off at that
  moment. An iPhone with Safari in the background, in the first minutes after it started, read 107 ms
  early (as it had once before), and Sync applied that: it put the iPhone 107 ms ahead. The next Sync
  found it 108 ms late, which put it back within 1 ms of its own report. Now the Sync button says
  "couldn't time it, left as it was" for such a device. Checked with those readings and the good ones
  (8 checks).
- The volume keys and the panel's volume for all speakers work while AirPods are the Mac's output.
  AirPods report 0 dB at any volume, so SoundMaxxing turned nothing else down. A reading still at
  0 dB below 90% volume now counts as none, and the volume's position is used instead.
- Nobody waits for a device that falls behind. What a device reports it needs counts up to 250 ms
  (before: 1 s), so an iPhone that Safari held back in the background no longer puts every device
  1.1 s late. It's paused after 6 seconds of breaking up (before: 12), and plays again once its page
  is opened, or after its pause. The Mac shows why under the device (in the background, a weak Wi‑Fi,
  fell behind, waiting for room, not connected, its sound paused) and what helps, and the device shows
  the same under its button and on its lock screen. Checked in the server code (10 checks for pausing
  and resuming) and on the real page in Chrome (7).
- Mute, for every device and for all speakers: the speaker in front of each slider shows its volume
  and mutes it, as in YouTube. The volume stays, and moving the slider unmutes. A muted device keeps
  playing in time, silently, so it's back at once; Sync and Surround leave it out. Also
  `soundmaxxing mute` and `unmute`.
- Two Bluetooth speakers at once: the panel says they can crackle and what helps. Found with AirPods
  and a JBL: while both played, macOS changed the JBL's delay 60 to 130 times a minute (never before),
  and the JBL hissed until it reconnected, though its link was strong (−35 to −44 dBm, about 8%
  resends) and it got its sound on time. When a Bluetooth speaker comes or goes, the ones playing now
  start their streams afresh.
- The **+** row: only the plus adds a device (the rest of the row did too). Its card says "Scan with
  your device", and for a Mac, which can't scan it well, **AirDrop** sends the link; **Copy Link**
  still copies it. Macs get names like "Mac 1".
- Measured with four speakers (the MacBook's, a monitor, AirPods and a JBL) plus an iPad and an
  iPhone: SoundMaxxing used 11–12% of one core, about 2 wake-ups a second, 51 MB and 1.2 Mbit/s of
  Wi‑Fi; macOS's sound service used 31%. The iPad and iPhone got their sound in 65–68 ms, with none
  late.
- A Bluetooth speaker's hiss after AirPods left is cleared by itself. Seen in macOS's Bluetooth log:
  while both played, their packets queued up on the Mac's one radio, and macOS slowed the sound it
  sent the JBL to drain its queue, up to 190 times a minute. 1.0.15 restarted the JBL's stream the
  moment the list of speakers changed, but AirPods were still streaming then (macOS took 14 more
  seconds to let go of them), so the hiss stayed; turning the JBL off and on cleared it at once. Now
  its stream starts afresh 15 seconds after the other Bluetooth speaker stops playing.
- Any device can be renamed, the Mac's speakers too (a monitor, the MacBook's speakers, a Bluetooth
  speaker), the way a file is in Finder. The name is SoundMaxxing's own: macOS keeps its name, an
  empty name brings it back, and the command line finds a speaker by either. Before, only iPhones
  and iPads could be, and the text pointer could stay on after leaving one of their names, so it
  showed over speakers that couldn't be renamed. Checked in the server code (6 checks).
- Test programs no longer write to the app's log (they left lines in it that looked like real
  connections).
- The tests are in the repository: `tests/run.sh` builds a harness from the app's own sources and runs
  the pairing and protocol tests (33 checks), timing, pausing, mute and renaming (59) and the real page
  in headless Chrome (19). Before, they lived outside it, so nobody else could run them.
- AirDrop on the **+** card now keeps macOS's AirDrop service until it's done: the first version let
  go of it as the card closed, so nothing appeared. The device that takes the link opens it in its
  browser.
- AirDrop on the **+** card opens its window. It still didn't, for two reasons found on this Mac, where
  both displays showed an app in full screen: over a full-screen app, an app's ordinary windows go to
  the desktop behind it, and AirDrop's window expects SoundMaxxing to be in front, which a click in the
  menu bar panel doesn't make it. Now AirDrop opens next to an invisible panel that, like the menu bar
  panel, shows over anything, with its own windows raised to match, after SoundMaxxing asks macOS to
  bring it forward (as clicking its Dock icon does). Checked on both displays over full-screen apps:
  the window lists the iPad. If it ever doesn't show, the link is copied and the panel says so.
- The **+** card: **Done**, **AirDrop**, then **Copy Link**, and no line under the title. After AirDrop it
  stays, as the panel's other questions do, until the device has paired, when it closes by itself; if
  AirDrop's window closed the panel, the panel opens again when AirDrop is done. AirDrop tried on an
  iPhone and an iPad: each opened the link and paired.
- A new logo, from the founder's new sketch: a sharp M whose second rise crosses its first drop (the
  X inside the M), in an S made of two U's, one upright at the bottom left and one upside down at the
  top right. The bottom U's inner arm crosses the M's long rise, the second X; the top U's inner leg
  hangs into the M between its points and crosses nothing. Redrawn from circles and straight lines:
  one stroke weight with round ends, leaning back 6 degrees as in the sketch, and at least a stroke of
  white between strokes (the script checks), so it stays clear at small sizes; for that, the top U's
  inner leg stops a little higher than in the sketch ([`docs/logo`](docs/logo): `make-logo.mjs` draws
  it, `render-icons.mjs` makes the app icon). It's the app icon, this page's icon, and the icon in the
  panel's + card.
- New pictures on this page: the panel as it is now (one speaker in front of each slider, which mutes
  it), the microphone question, the picture at the top, and new ones of the + card, of the lines under
  devices that can't play well next to that iPhone's page, and of Options. The lip-sync pictures have
  the new icon. `docs/images/make-pictures.mjs` takes them all from the demo mode (new scenes: `add`,
  `trouble`, `options`) and the real page in Chrome, so they can be taken again after a change.
- Crash report issues can't carry links or formatting, even from a forged report: the crash's
  description is shown as code, and the macOS version and the Mac's model keep only digits, letters,
  dots and commas (the model used to lose its comma). Checked from the internet: a report that isn't
  macOS's crash report for a released build is refused, a fourth report from one sender within the hour
  is turned away, a made-up sender address doesn't get around that, a report over 512 KB is refused,
  and nothing else on the collector's machine answers.
- Crash reports say more, and go to the developer only. The log now also notes what's clicked in the
  panel and what changes: Multi-Speaker on or off; a device turned on or off, muted, renamed or removed;
  a volume, once its slider settles; Sync and Surround and how they went; the + card, AirDrop and the
  options; the speakers playing, the shared delay, and devices paused and why. Devices are called by
  their kind and a number ("Bluetooth speaker 1", "iPhone 2"), never by name. A report carries the 10
  minutes before the crash, at most 64 KB. The question is shorter: "Send a report so it can be fixed? It
  says what failed and what the app did just before, without names or addresses."
- Crash reports are filed in a private repository, and the collector files one only if it fits the
  release's own binary: every step of its call chains in SoundMaxxing's code has to land inside that
  build's code, at a function that starts where the report says and right after a call. Tested with a
  real crash report and made-up ones (a step moved by 4 or 8 bytes, a made-up step, another Mac
  model): the real one was filed, each made-up one kept aside with the reason. On the Intel build, all
  22,911 of its calls are recognised. The collector also runs as a user of its own now, so nothing
  else on its machine can read its key or its reports (`collector/README.md`).
- Each release carries `SoundMaxxing.dSYM.zip`, the build's line numbers, so a crash can be traced to
  its line of code. They stay out of the app, and neither holds the folders it was built in.
- The System Audio Recording question says why, in plain words: "This permission lets SoundMaxxing
  capture audio from your apps and play it through your speakers and devices. It does not access your
  microphone."
- After **Don't Allow** to System Audio Recording, switching Multi-Speaker on asks again: SoundMaxxing
  clears only its own answer, with macOS's `tccutil` (no password), and macOS shows its question. It
  asks only when you switch it on yourself (the panel, the command line or the Control Center switch),
  never by itself. Tried on this Mac: Don't Allow, then switched on again, and macOS asked. If macOS
  ever won't, the message has an **Open Settings** button to Screen & System Audio Recording, and
  Multi-Speaker turns on by itself once it's allowed there. While it waits, the log notes that once a
  minute instead of every 2 seconds.
- Install is one step: paste the line in Terminal. A picture of Terminal shows it pasted and what it
  prints (`docs/images/make-pictures.mjs install-terminal` draws it from the README's own line).
- The Install section says what lip sync for video is for, and that saying no at install is fine:
  it's in Options any time.

**Next**

Open work, in no particular order. Each item says why it matters, what to do, where the code is and
how to tell it's done. To take one on, open an issue or a pull request. Build with `./build.sh install`
(see [Install](#install)); before sending changes, run `tests/run.sh`: it builds a test harness from
the app's own sources and runs the pairing, timing and page tests (about 110 checks, a minute; it
needs Node.js 20 or later and Google Chrome, and doesn't touch the installed app).

1. **Check that routers honour the priority mark.**
   - Why: every packet to iPhones and iPads carries DSCP AF41, so a router that honours it sends the
     music first when the Wi‑Fi is busy (see "Priority" under [How it works](#how-it-works)). That's
     confirmed on the Mac's own packets, not yet on any router's Wi‑Fi.
   - How: start SoundMaxxing with `SOUNDMAXXING_TEST_API=1` (its test endpoints; see
     `TestOptions.swift`) and play to an iPad in the room farthest from the router. Load the Wi‑Fi with
     `curl -H 'X-SoundMaxxing: 1' 'http://127.0.0.1:8770/api/bulk?page=iPad&seconds=60&streams=4'`,
     which makes the iPad download filler from the Mac over ordinary connections, competing with the
     music. Note the iPad's late chunks in `soundmaxxing pages` before and after the minute. Then turn
     the mark off with `/api/priority?dscp=0&service=0` and do the same again.
   - Code: the marking is in `StreamServer.swift`; `/api/bulk` and `/api/priority` in `MultiSpeaker.swift`.
   - Done when: the README names the router and gives the late chunks with and without the mark.
2. **Play AirPods through an iPhone.**
   - Why: two Bluetooth speakers on one Mac can hiss (see [Limits](#limits)). AirPods connected to an
     iPhone that plays the SoundMaxxing page avoid that: Safari reports its output delay, which includes
     Bluetooth, and the Mac sends that device's sound that much earlier (`updateAudioClock` in
     `Resources/player.html`, `pageHiddenMs` in `MultiSpeaker.swift`).
   - How: pair an iPhone, connect the AirPods to it and play. `curl -H 'X-SoundMaxxing: 1'
     http://127.0.0.1:8770/api/status` shows what it reports (`reportedMs`, about 150–250 ms expected).
     To measure, lay the AirPods next to the Mac's microphone and press Sync.
   - Done when: a second Sync says the iPhone is in time (within 20 ms), and "iPhones and iPads" under
     [Use](#use) says AirPods work this way.
3. **Try an Android phone in Chrome.**
   - Why: the page is plain HTML with Web Audio, so it should work, but nobody has tried it. Chrome
     stamps its output time as when the sound is heard, unlike Safari, and `updateAudioClock` in
     `Resources/player.html` handles both; `deviceKind` names it "Android".
   - How: join the same Wi‑Fi, scan the code (or open the link from **Copy Link**), tap play and leave it
     for 5 minutes. Then press Sync twice.
   - Done when: `soundmaxxing pages` shows no late chunks, the second Sync says it's in time, and the
     README says Android works, or what doesn't.
4. **Check the volume keys with AirPods as the Mac's output.**
   - Why: AirPods report 0 dB at every volume, so before 1.0.15 the volume keys didn't turn the other
     speakers down. `Audio.currentDecibels` now ignores a reading that stays at 0 dB below 90%, and
     `MultiSpeaker.master` then uses the volume's position. Nobody has tried it with AirPods yet.
   - How: tick a monitor and a Bluetooth speaker, connect AirPods (macOS makes them the output), press
     the volume keys and watch `soundmaxxing status`.
   - Done when: the volume keys' dB there changes with the keys, and the other speakers follow.
5. **See macOS's Bluetooth slowdowns directly.**
   - Why: with two Bluetooth speakers playing, macOS keeps slowing the sound it sends one of them (its
     Bluetooth log says "Audio Timesync … Slowdown"), and that one can hiss until its stream starts
     afresh. SoundMaxxing restarts it 15 seconds after the other speaker stops, judging from which
     speakers are running (`bluetoothSharedAtMs` in `MultiSpeaker.maintain`). If the slowdowns show in
     the speaker's own clock, it could restart exactly when they end and warn only while they happen.
   - How: while AirPods and another Bluetooth speaker both play, record that speaker's output timestamps
     (`mSampleTime`, `mHostTime`, `mRateScalar`) for a minute from a silent IO proc, and compare them with
     `/usr/bin/log show --last 2m --predicate 'process == "bluetoothd" AND eventMessage CONTAINS "Slowdown"'`.
   - Done when: either `maintain` uses that signal, or the README says the clock doesn't show it.

## License

MIT. See [LICENSE](LICENSE).
