#!/usr/bin/env python3
"""Checks what a compiler doesn't: the version has complete release notes, nothing private is in the repository, and every local
link and image in the docs exists. Looks only at files git tracks. Works on Linux and macOS, without any packages."""
import pathlib
import re
import subprocess
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
problems = []

# Real keys are long. The short made-up ones in the tests and the patterns in the source don't match.
KEYS = re.compile(rb"sk-ant-[a-z]+\d\d-[\w-]{20}|sk-(?:proj|svcacct|admin)-[\w-]{20}|\bsk-[A-Za-z0-9]{40}|\bgh[pousr]_[A-Za-z0-9]{30}"
                  rb"|github_pat_\w{30}|\b(?:AKIA|ASIA)[0-9A-Z]{16}\b|\bxox[abeprs]-[\w-]{20}|\bAIza[\w-]{30}|\bya29\.[\w-]{20}"
                  rb"|-----BEGIN [A-Z ]*PRIVATE KEY-----\s+[A-Za-z0-9+/=]{20}")
# Someone's home folder. These names are nobody's.
HOMES = re.compile(rb"/(?:Users|home)/(?!(?:Shared|runner|someone|you|me|name|user|username|x)\b)[A-Za-z][\w.-]*/")
PRIVATE_FILE = re.compile(r"(?:^|/)(?:\.env(?!\.example$)(?:\..+)?|.+\.(?:p12|p8|pem|key|cer|keychain-db|mobileprovision))$")
PLACEHOLDER = re.compile(r"\b(?:TODO|TBD|FIXME|XXX)\b|lorem ipsum", re.I)


def tracked():
    names = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, check=True, capture_output=True, text=True).stdout.split("\0")
    return [n for n in names if n and (ROOT / n).is_file()]


def line_of(data, position):
    return data.count(b"\n", 0, position) + 1


def check_version():
    found = re.search(r'^VERSION="(.*)"$', (ROOT / "app/scripts/build-app.sh").read_text(), re.M)
    if not found or not re.fullmatch(r"\d+\.\d+\.\d+", found.group(1)):
        problems.append('app/scripts/build-app.sh: VERSION must look like "1.2.3"')
        return
    name = f"docs/releases/v{found.group(1)}.md"
    if not (ROOT / name).is_file():
        problems.append(f"{name} is missing: write the release notes for VERSION {found.group(1)}")
        return
    notes = (ROOT / name).read_text()
    for needed in ("install.sh", "SHA256SUMS"):   # how to install it, and how to check the download
        if needed not in notes:
            problems.append(f"{name} doesn't mention {needed}")
    if word := PLACEHOLDER.search(notes):
        problems.append(f"{name} isn't finished: it still says {word.group(0)}")


def check_private(files):
    for name in files:
        if PRIVATE_FILE.search(name):
            problems.append(f"{name}: this kind of file must never be committed")
        data = (ROOT / name).read_bytes()
        # Say where, never what: CI logs are public.
        for m in KEYS.finditer(data):
            problems.append(f"{name}:{line_of(data, m.start())}: looks like a key or token")
        for m in HOMES.finditer(data):
            problems.append(f"{name}:{line_of(data, m.start())}: a path from someone's home folder")


def anchors(text):
    """The ids GitHub gives a page's headings."""
    seen, out = {}, set(re.findall(r'(?:id|name)="([^"]+)"', text))
    for heading in re.findall(r"^#{1,6}\s+(.+?)\s*#*$", without_code(text, inline=False), re.M):
        heading = re.sub(r"!?\[([^\]]*)\]\([^)]*\)|<[^>]+>", r"\1", heading)
        slug = re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        out.add(f"{slug}-{count}" if count else slug)
    return out


def without_code(text, inline=True):
    text = re.sub(r"^( *)(```|~~~).*?^ *\2[^\n]*$", lambda m: "\n" * m.group(0).count("\n"), text, flags=re.M | re.S)
    return re.sub(r"`[^`\n]*`", "", text) if inline else text


def check_links(files):
    for name in (f for f in files if f.endswith(".md")):
        page = ROOT / name
        text = without_code(page.read_text())
        links = re.finditer(r"\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\s*\)|(?:href|src)=\"([^\"]+)\"|^\[[^\]]+\]:\s*(\S+)", text, re.M)
        for m in links:
            link = next(g for g in m.groups() if g)
            if re.match(r"[a-z][a-z0-9+.-]*:|//", link, re.I):
                continue
            path, _, anchor = urllib.parse.unquote(link).partition("#")
            target = (ROOT / path.lstrip("/") if path.startswith("/") else page.parent / path) if path else page
            where = f"{name}:{text.count(chr(10), 0, m.start()) + 1}"
            if not target.exists():
                problems.append(f"{where}: {link} doesn't exist")
            elif anchor and target.suffix == ".md" and anchor.lower() not in anchors(target.read_text()):
                problems.append(f"{where}: {link}: there is no such heading")


files = tracked()
check_version()
check_private(files)
check_links(files)
for p in problems:
    print(f"error: {p}")
print(f"{len(files)} files checked, {len(problems)} problem{'' if len(problems) == 1 else 's'}")
sys.exit(1 if problems else 0)
