# Crash report collector

Receives the crash reports people choose to send from SoundMaxxing and files them as GitHub issues
labelled `crash`: one issue per kind of crash, then one comment a day for repeats.

- `collector.py`: Python 3 standard library only. Listens on 127.0.0.1:8787. Accepts JSON reports up to
  512 KB, 30 an hour in all (3 per sender when Tailscale passes the sender's address), keeps the last
  2000 as files in `~/soundmaxxing-reports`, and never runs anything from them.
- Issues show what a report says as code (the crash's description) or as plain digits, letters, dots and
  commas (the macOS version and the Mac's model), so even a forged report can't add a link or formatting.
- Only crash reports from released builds: each release carries `build-ids.txt` (written by
  `./build.sh release`), and a report must be macOS's crash report for SoundMaxxing, with the version
  and build ID of a release. Anything else is turned away. The app is open source, so no key inside it
  could prove a report came from it; a build's ID is public too, so this keeps out everything but a
  deliberately forged report, and the limits and the one-issue-per-kind rule bound what that can do.
- `soundmaxxing-collector.service`: a systemd user service (`systemctl --user enable --now`).
- Public address: `tailscale funnel --bg --set-path /soundmaxxing http://127.0.0.1:8787`, which the app
  posts to (`CrashReport.endpoint`). Nothing else on the machine is exposed.
- GitHub token: a fine-grained token limited to this repository, with Issues read and write only, in
  `~/.config/soundmaxxing/github-token` (mode 600). Without it, reports are kept and filed once it's there.
