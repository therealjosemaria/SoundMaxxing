#!/usr/bin/env python3
"""SoundMaxxing's crash report collector, behind Tailscale Funnel.

The app sends a report only after a crash, and only when the person chose Send Report. Each report is
kept as a file; the first report of each kind of crash opens an issue in a private GitHub repository,
and later ones of the same kind add one comment a day at most. The GitHub token (issues on that one
repository only) stays on this machine. Reports are text: nothing in them is ever run, and the issue
text is plain, in code blocks.
"""
import hashlib
import json
import os
import re
import struct
import threading
import time
import urllib.request
import uuid as uuids
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST, PORT = "127.0.0.1", 8787
# Under systemd (soundmaxxing-collector.service): its own state folder, and the token it's handed. Run by
# hand: folders in the home folder.
DATA = os.environ.get("STATE_DIRECTORY") or os.path.expanduser("~/soundmaxxing-reports")
TOKEN_FILE = (os.path.join(os.environ["CREDENTIALS_DIRECTORY"], "github-token") if os.environ.get("CREDENTIALS_DIRECTORY")
              else os.path.expanduser("~/.config/soundmaxxing/github-token"))
RELEASES = "therealjosemaria/SoundMaxxing"        # public: its releases say which builds are genuine
ISSUES = "therealjosemaria/SoundMaxxing-crashes"  # private: where reports are filed
MAX_BODY = 512 * 1024          # one report, at most
MAX_PER_HOUR = 30              # from everyone together
MAX_PER_SENDER_PER_HOUR = 3
MAX_NEW_ISSUES_PER_DAY = 5
MAX_FILES = 2000               # oldest go first
APP_NAME, BUNDLE_ID = "SoundMaxxing", "io.github.therealjosemaria.SoundMaxxing"

# The IDs of every released build (each release carries build-ids.txt: "version arch UUID" per line).
# macOS writes the crashed build's ID into its crash report, so a report must come from one of them.
builds, builds_checked = {}, 0.0


def released_builds():
    global builds_checked
    if time.time() - builds_checked < 600:
        return builds
    builds_checked = time.time()
    try:
        request = urllib.request.Request(f"https://api.github.com/repos/{RELEASES}/releases?per_page=100",
                                         headers={"Accept": "application/vnd.github+json", "User-Agent": "soundmaxxing-collector"})
        with urllib.request.urlopen(request, timeout=20) as response:
            releases = json.load(response)
        for release in releases:
            tag = release.get("tag_name", "")
            if tag in builds:
                continue
            asset = next((a for a in release.get("assets", []) if a.get("name") == "build-ids.txt"), None)
            if asset is None:
                continue
            with urllib.request.urlopen(asset["browser_download_url"], timeout=20) as response:
                lines = response.read().decode().split("\n")
            builds[tag] = {(parts[0], parts[2].upper()) for parts in (line.split() for line in lines) if len(parts) == 3}
    except Exception as error:
        print("couldn't read the releases:", error, flush=True)
    return builds


def genuine(report):
    """A crash report macOS wrote for a released SoundMaxxing build, and nothing else."""
    try:
        header = json.loads(report["crash"].split("\n", 1)[0])
    except Exception:
        return False
    if header.get("app_name") != APP_NAME or header.get("bundleID", BUNDLE_ID) != BUNDLE_ID:
        return False
    version, build_id = str(header.get("app_version", "")), str(header.get("slice_uuid", "")).upper()
    if report.get("app") != version:
        return False
    return any((version, build_id) in ids for ids in released_builds().values())


# --- Checking a report against the build it names --------------------------------------------------
# A build's ID is public, so a made-up report can name a real one. What's hard to make up is where its
# call chains run through SoundMaxxing's own code: each step has to be inside that exact build's code,
# in a function that starts where the report says, and (except the step each thread was on) right after
# an instruction that calls. The builds come from the release downloads, once each.
BUILDS = os.path.join(DATA, "builds")
slices = {}


def release_slice(version, build_id):
    """The release's binary for this build ID (the slice of the universal binary), or None."""
    if (version, build_id) in slices:
        return slices[(version, build_id)]
    os.makedirs(BUILDS, exist_ok=True)
    path = os.path.join(BUILDS, re.sub(r"[^0-9.]", "", version) + ".zip")
    if not os.path.exists(path):
        url = f"https://github.com/{RELEASES}/releases/download/v{re.sub(r'[^0-9.]', '', version)}/SoundMaxxing.zip"
        request = urllib.request.Request(url, headers={"User-Agent": "soundmaxxing-collector"})
        with urllib.request.urlopen(request, timeout=60) as response:
            data = response.read(50 * 1024 * 1024 + 1)
        if len(data) > 50 * 1024 * 1024:
            raise ValueError("the release download is too big")
        with open(path + ".part", "wb") as f:
            f.write(data)
        os.replace(path + ".part", path)
    with zipfile.ZipFile(path) as archive:
        name = next(n for n in archive.namelist() if n.endswith("SoundMaxxing.app/Contents/MacOS/SoundMaxxing"))
        blob = archive.read(name)
    found = next((one for one in macho_slices(blob) if one["uuid"] == build_id), None)
    slices[(version, build_id)] = found
    return found


def macho_slices(blob):
    """Each architecture in a Mach-O file, universal or not."""
    magic = struct.unpack_from(">I", blob)[0]
    if magic in (0xCAFEBABE, 0xCAFEBABF):
        wide, count = magic == 0xCAFEBABF, struct.unpack_from(">I", blob, 4)[0]
        spans = [struct.unpack_from(">QQ", blob, 16 + i * 32) if wide else struct.unpack_from(">II", blob, 16 + i * 20)
                 for i in range(count)]
    else:
        spans = [(0, len(blob))]
    return [one for one in (macho(blob[offset:offset + size]) for offset, size in spans) if one]


def macho(data):
    """One architecture: its build ID, the span of its code, and where its functions start (all as offsets
    from the start of the binary's __TEXT, as crash reports give them)."""
    if len(data) < 32 or struct.unpack_from("<I", data)[0] != 0xFEEDFACF:
        return None
    cputype, _, _, ncmds = struct.unpack_from("<iiII", data, 4)
    arch = {0x0100000C: "arm64", 0x01000007: "x86_64"}.get(cputype)
    base = size = code = build_id = symtab = starts_cmd = None
    at = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, at)
        if cmd == 0x19 and data[at + 8:at + 24].rstrip(b"\0") == b"__TEXT":  # LC_SEGMENT_64
            base, size = struct.unpack_from("<QQ", data, at + 24)
            for i in range(struct.unpack_from("<I", data, at + 64)[0]):
                section = at + 72 + i * 80
                if data[section:section + 16].rstrip(b"\0") == b"__text":
                    address, length = struct.unpack_from("<QQ", data, section + 32)
                    code = (address - base, address - base + length)
        elif cmd == 0x1B:  # LC_UUID
            build_id = str(uuids.UUID(bytes=bytes(data[at + 8:at + 24]))).upper()
        elif cmd == 0x02:  # LC_SYMTAB
            symtab = struct.unpack_from("<II", data, at + 8)
        elif cmd == 0x26:  # LC_FUNCTION_STARTS
            starts_cmd = struct.unpack_from("<II", data, at + 8)
        at += cmdsize
    if None in (arch, base, code, build_id):
        return None
    starts = set()
    if symtab:
        symoff, nsyms = symtab
        for i in range(nsyms):
            n_type, value = data[symoff + i * 16 + 4], struct.unpack_from("<Q", data, symoff + i * 16 + 8)[0]
            if n_type & 0xE0 == 0 and n_type & 0x0E == 0x0E and value >= base:
                starts.add(value - base)
    if starts_cmd:
        offset, length = starts_cmd
        i, address = offset, 0
        while i < offset + length:
            delta = shift = 0
            while True:
                byte = data[i]
                i += 1
                delta |= (byte & 0x7F) << shift
                shift += 7
                if byte < 0x80:
                    break
            if delta == 0:
                break
            address += delta
            starts.add(address)
    return {"uuid": build_id, "arch": arch, "size": size, "code": code, "starts": starts, "data": data}


def after_call(binary, offset):
    """Whether the instruction just before `offset` calls, as it does before every return address."""
    data = binary["data"]
    if binary["arch"] == "arm64":
        if offset < 4 or offset % 4:
            return False
        word = struct.unpack_from("<I", data, offset - 4)[0]
        return (word & 0xFC000000) == 0x94000000 or (word & 0xFFFFFC1F) == 0xD63F0000 or (word & 0xFEFFF800) == 0xD63F0800
    if offset >= 5 and data[offset - 5] == 0xE8:  # x86-64: call rel32
        return True
    for start in range(max(0, offset - 8), offset - 1):  # or an indirect call (FF /2), maybe after a REX prefix
        i = start + (1 if 0x40 <= data[start] <= 0x4F else 0)
        if i + 1 >= offset or data[i] != 0xFF or (data[i + 1] >> 3) & 7 != 2:
            continue
        mod, rm = data[i + 1] >> 6, data[i + 1] & 7
        length = 2 + (1 if mod != 3 and rm == 4 else 0)
        length += 1 if mod == 1 else 4 if mod == 2 else 4 if mod == 0 and (rm == 5 or (rm == 4 and i + 2 < offset and data[i + 2] & 7 == 5)) else 0
        if i + length == offset:
            return True
    return False


def check(report):
    """"ok" if the report fits the build it names, otherwise what doesn't."""
    try:
        head, rest = report["crash"].split("\n", 1)
        header, body = json.loads(head), json.loads(rest)
    except Exception:
        return "not readable"
    version, build_id = str(header.get("app_version", "")), str(header.get("slice_uuid", "")).upper()
    if report.get("macos") and f" {report['macos']} " not in f" {header.get('os_version', '')} ":
        return "two different macOS versions"
    if report.get("model") and body.get("modelCode") and report["model"] != body["modelCode"]:
        return "two different Mac models"
    try:
        binary = release_slice(version, build_id)
    except Exception as error:
        return f"couldn't check: {error}"
    if binary is None:
        return "that build isn't in the release download"
    if {"ARM-64": "arm64", "X86-64": "x86_64"}.get(body.get("cpuType")) != binary["arch"]:
        return "the wrong kind of processor for that build"
    images = body.get("usedImages", [])
    ours = [i for i, image in enumerate(images) if str(image.get("uuid", "")).upper() == build_id]
    if len(ours) != 1:
        return "the build isn't loaded exactly once"
    if images[ours[0]].get("size") not in (None, binary["size"]):
        return "the build's size is wrong"
    start, end, steps = binary["code"][0], binary["code"][1], 0
    for thread in body.get("threads", []):
        for index, frame in enumerate(thread.get("frames", [])):
            if frame.get("imageIndex") != ours[0]:
                continue
            offset = frame.get("imageOffset")
            if not isinstance(offset, int) or not start <= offset < end:
                return "a step outside the build's code"
            # A return address follows a call; an async function's resumes at the start of a function.
            if index > 0 and not (after_call(binary, offset) or offset in binary["starts"]):
                return "a step that doesn't follow a call"
            where = frame.get("symbolLocation")
            if isinstance(where, int) and offset - where not in binary["starts"]:
                return "a step in a function that doesn't start where it says"
            steps += 1
    return "ok" if steps else "no steps in the build's own code"

lock = threading.Lock()
recent, by_sender = [], {}


def allowed(sender):
    now = time.time()
    with lock:
        recent[:] = [t for t in recent if now - t < 3600]
        mine = [t for t in by_sender.get(sender, []) if now - t < 3600] if sender else []
        if len(recent) >= MAX_PER_HOUR or len(mine) >= MAX_PER_SENDER_PER_HOUR:
            return False
        recent.append(now)
        if sender:
            by_sender[sender] = mine + [now]
        return True


def text(value, limit):
    """Plain text: no control characters, no @mentions or code-block breaks in the issue."""
    value = re.sub(r"[^\t\n\x20-\x7e\u00a0-\uffff]", "", str(value))[:limit]
    return value.replace("```", "'''").replace("@", "@\u200b")


def short(value, limit=60):
    return re.sub(r"[^A-Za-z0-9 ._:+()\-]", "", str(value))[:limit]


def code(value, limit=300):
    """Inline code, on one line: shown as sent, never as a link or formatting."""
    return "`" + re.sub(r"[`\r\n]", " ", text(value, limit)) + "`"


def system_of(report):
    """Like "macOS 26.6.1, MacBookPro18,3": digits and dots, then letters, digits and commas, so it can't
    become a link."""
    macos = re.sub(r"[^0-9.]", "", str(report.get("macos", "")))[:12] or "?"
    model = re.sub(r"[^A-Za-z0-9,]", "", str(report.get("model", "")))[:24] or "?"
    return f"macOS {macos}, {model}"


def parse_crash(ips):
    """What macOS's crash report says: the exception and the crashed thread's frames."""
    try:
        body = json.loads(ips.split("\n", 1)[1])
    except Exception:
        return "an unreadable crash report", []
    exception = body.get("exception", {})
    what = " ".join(x for x in [exception.get("type", ""), f"({exception['signal']})" if exception.get("signal") else ""] if x)
    reason = body.get("termination", {}).get("indicator") or body.get("termination", {}).get("reasons")
    if reason:
        what += f", {reason if isinstance(reason, str) else ' '.join(map(str, reason))}"
    images = body.get("usedImages", [])
    frames = []
    for thread in body.get("threads", []):
        if thread.get("triggered"):
            for index, frame in enumerate(thread.get("frames", [])[:20]):
                image = images[frame.get("imageIndex", -1)] if 0 <= frame.get("imageIndex", -1) < len(images) else {}
                name = os.path.basename(image.get("path", "") or image.get("name", "?"))
                where = frame.get("symbol") or f"+{frame.get('imageOffset', 0)}"
                offset = f" + {frame['symbolLocation']}" if "symbolLocation" in frame else ""
                frames.append(f"{index:<3}{name:<28}{where}{offset}")
    return what or "a crash", frames


def github(method, path, payload=None):
    if not os.path.exists(TOKEN_FILE):
        return None
    token = open(TOKEN_FILE).read().strip()
    request = urllib.request.Request(f"https://api.github.com/repos/{ISSUES}{path}", method=method,
                                     data=json.dumps(payload).encode() if payload else None,
                                     headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
                                              "User-Agent": "soundmaxxing-collector"})
    with urllib.request.urlopen(request, timeout=20) as response:
        return json.load(response)


def file_issue(report, what, frames, report_id):
    known_path = os.path.join(DATA, "kinds.json")
    known = json.load(open(known_path)) if os.path.exists(known_path) else {"kinds": {}, "days": {}}
    kind = hashlib.sha1((what + "\n".join(f[3:] for f in frames[:6])).encode()).hexdigest()[:10]
    version = short(report.get("app", "?"), 20)
    system = system_of(report)
    entry = known["kinds"].get(kind)
    today = time.strftime("%Y-%m-%d")
    if entry is None:
        if known["days"].get(today, 0) >= MAX_NEW_ISSUES_PER_DAY:
            return
        top = next((f.split(None, 2)[-1] for f in frames if "SoundMaxxing" in f), frames[0].split(None, 2)[-1] if frames else "")
        title = f"Crash: {short(what, 50)}" + (f" in {short(top, 60)}" if top else "") + f" ({version})"
        body = (f"**SoundMaxxing {version}** on {system}\n\n**What happened:** {code(what)}\n\n"
                "**Where**, the thread that crashed:\n```\n" + text("\n".join(frames) or "(no frames)", 6000) + "\n```\n\n"
                "<details><summary>What the app did just before</summary>\n\n```\n"
                + text(report.get("log", "")[-45000:], 45000) + "\n```\n</details>\n\n"
                f"Sent from SoundMaxxing after a crash, because the person chose Send Report. It fits the release's own build. "
                f"Kind `{kind}`, report `{report_id}`.")
        issue = github("POST", "/issues", {"title": title, "body": body, "labels": ["crash"]})
        if issue is None:
            return  # no token yet: the report is kept, and filed later
        known["kinds"][kind] = {"issue": issue["number"], "count": 1, "commented": today}
        known["days"][today] = known["days"].get(today, 0) + 1
    else:
        entry["count"] += 1
        if entry.get("commented") != today:
            if github("POST", f"/issues/{entry['issue']}/comments",
                      {"body": f"Again: SoundMaxxing {version} on {system} ({entry['count']} reports so far). Report `{report_id}`."}) is None:
                return
            entry["commented"] = today
    json.dump(known, open(known_path, "w"))
    report["filed"] = True


class Handler(BaseHTTPRequestHandler):
    server_version = "collector"
    timeout = 15  # a sender that stalls is dropped

    def do_POST(self):
        if self.path.rstrip("/") not in ("", "/report", "/soundmaxxing/report", "/soundmaxxing"):
            return self.reply(404, "not found")
        # Through Funnel every request comes from this machine; the sender's address, when Tailscale
        # passes it on, limits each sender on its own. Without it, only the overall limit applies.
        sender = (self.headers.get("X-Forwarded-For") or "").split(",")[0].strip() or None
        length = int(self.headers.get("Content-Length") or 0)
        if not 0 < length <= MAX_BODY or "json" not in (self.headers.get("Content-Type") or ""):
            return self.reply(413 if length > MAX_BODY else 400, "bad report")
        if not allowed(sender):
            return self.reply(429, "too many reports")
        try:
            report = json.loads(self.rfile.read(length))
            assert isinstance(report, dict) and isinstance(report.get("crash", ""), str) and isinstance(report.get("log", ""), str)
        except Exception:
            return self.reply(400, "bad report")
        report = {k: report.get(k, "")[:400_000] if isinstance(report.get(k, ""), str) else "" for k in ("app", "build", "macos", "model", "crash", "log")}
        if not genuine(report):
            return self.reply(403, "not a crash report from a released SoundMaxxing build")
        report_id = time.strftime("%Y%m%d-%H%M%S-") + hashlib.sha1(os.urandom(8)).hexdigest()[:6]
        what, frames = parse_crash(report["crash"])
        # Kept either way, and the sender hears the same: a made-up report learns nothing about why.
        report["check"] = check(report)
        with lock:
            os.makedirs(DATA, exist_ok=True)
            path = os.path.join(DATA, report_id + ".json")
            json.dump(report, open(path, "w"))
            files = sorted(f for f in os.listdir(DATA) if f.endswith(".json") and f != "kinds.json")
            for old in files[:-MAX_FILES]:
                os.remove(os.path.join(DATA, old))
            if report["check"] != "ok":
                print(f"report {report_id} kept aside: {report['check']}", flush=True)
            else:
                try:
                    file_issue(report, what, frames, report_id)
                    json.dump(report, open(path, "w"))
                except Exception as error:
                    print("couldn't file an issue:", error, flush=True)
        self.reply(200, "thanks")

    def do_GET(self):
        self.reply(200, "SoundMaxxing crash reports: POST only.")

    def reply(self, status, message):
        body = message.encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, form, *args):
        print(self.address_string(), form % args, flush=True)


def file_waiting():
    """Reports kept while there was no token (or GitHub didn't answer): file them now, if they fit their build."""
    for name in sorted(os.listdir(DATA)):
        if not name.endswith(".json") or name == "kinds.json":
            continue
        path = os.path.join(DATA, name)
        report = json.load(open(path))
        if report.get("filed"):
            continue
        if report.get("check", "couldn't check").startswith("couldn't check"):
            report["check"] = check(report)
            json.dump(report, open(path, "w"))
        if report["check"] != "ok":
            continue
        what, frames = parse_crash(report.get("crash", ""))
        try:
            file_issue(report, what, frames, name[:-5])
            json.dump(report, open(path, "w"))
        except Exception as error:
            print("couldn't file", name, error, flush=True)
            return


if __name__ == "__main__":
    os.makedirs(DATA, exist_ok=True)
    file_waiting()
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    server.timeout = 10
    print(f"listening on {HOST}:{PORT}", flush=True)
    server.serve_forever()
