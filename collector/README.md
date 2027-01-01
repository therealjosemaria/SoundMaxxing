# Crash report collector

Receives the crash reports people choose to send from SoundMaxxing and files them as issues in a private
GitHub repository (`therealjosemaria/SoundMaxxing-crashes`), labelled `crash`: one issue per kind of
crash, then one comment a day for repeats.

- `collector.py`: Python 3 standard library only. Listens on 127.0.0.1:8787. Accepts JSON reports up to
  512 KB, 30 an hour in all and 3 an hour per sender (Tailscale passes on the sender's address, and a
  made-up one is replaced), keeps the last 2000 as files, and never runs anything from them.
- Only crash reports from released builds: each release carries `build-ids.txt` (written by
  `./build.sh release`), and a report must be macOS's crash report for SoundMaxxing, with the version
  and build ID of a release. Anything else is turned away.
- A build's ID is public, so the report is then checked against that release's own binary, downloaded
  once from the release: every step of its call chains that's in SoundMaxxing's code has to be inside
  the build's code, in a function that starts where the report says, and (except the step each thread
  was on) right after an instruction that calls. The macOS version, Mac model and processor have to
  agree too. A report that doesn't fit is kept, marked with why, and not filed; its sender gets the same
  answer as any other, so a made-up report learns nothing. The app is open source, so no key inside it
  could prove a report came from it; this is the check that's left.
- Issues show what a report says as code (the crash's description) or as plain digits, letters, dots and
  commas (the macOS version and the Mac's model), so even a forged report can't add a link or formatting.
- `soundmaxxing-collector.service`: a system service with a user of its own that exists only while it
  runs (`DynamicUser`), sealed off from the rest of the machine (`systemd-analyze security` rates it 3.0,
  "OK"). The other programs on the machine can't read its token or its reports. Install: the code in
  `/opt/soundmaxxing-collector/collector.py`, the token in `/etc/soundmaxxing-collector/github-token`
  (root, mode 600), the service file in `/etc/systemd/system`, then
  `sudo systemctl enable --now soundmaxxing-collector`. Reports and the downloaded builds are in
  `/var/lib/soundmaxxing-collector` (root can read them); `journalctl -u soundmaxxing-collector` lists the
  ones kept aside.
- Public address: `tailscale funnel --bg --set-path /soundmaxxing http://127.0.0.1:8787`, which the app
  posts to (`CrashReport.endpoint`). Nothing else on the machine is reachable from the internet, and its
  firewall lets in only SSH from home, Tailscale and WireGuard, besides what the network itself needs.
- GitHub token: a fine-grained token limited to the private repository, with Issues read and write only.
  Without it, reports are kept and filed once it's there.
- Line numbers: each release carries `SoundMaxxing.dSYM.zip`. With it, macOS's `atos` turns a crash's
  steps into files and lines: `atos -o SoundMaxxing.dSYM/Contents/Resources/DWARF/SoundMaxxing -arch arm64
  -l <the build's base, from the report's usedImages> <the step's address>`.
