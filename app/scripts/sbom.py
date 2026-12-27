#!/usr/bin/env python3
"""Prints an SPDX 2.3 list of everything that ships inside SquadDive.dmg (its SBOM).

It is read from the files that decide what gets built: Package.resolved, the prebuilt libraries SwiftPM fetched for those
packages, app/Vendor, and the lock file of the bundled memory graph.

    sbom.py --dmg app/build/dist/SquadDive.dmg --build /private/tmp/squaddive-dist-build > SquadDive.spdx.json
"""
import argparse
import datetime
import hashlib
import json
import pathlib
import re
import sys

APP = pathlib.Path(__file__).resolve().parent.parent
REPO = "https://github.com/kiran-firedrill/squaddive"
# SwiftPM doesn't record licenses. A new package says NOASSERTION until it is added here and in THIRD_PARTY_NOTICES.md.
LICENSES = {"fluidaudio": "Apache-2.0", "NemoTextProcessing": "Apache-2.0"}
# Vendored folders don't say where they came from, so that is written down here.
VENDORED = {"ThinkingOrbsKit": "https://github.com/Jakubantalik/Libraries.dev",
            "SherpaOnnx": "https://github.com/k2-fsa/sherpa-onnx"}


def package(name, version, download, license_id="NOASSERTION", **extra):
    out = {"name": name, "SPDXID": "SPDXRef-" + re.sub(r"[^A-Za-z0-9.-]", "-", name), "downloadLocation": download,
           "filesAnalyzed": False, "licenseConcluded": "NOASSERTION", "licenseDeclared": license_id, "copyrightText": "NOASSERTION"}
    if version:
        out["versionInfo"] = version
    return out | extra


def purl(locator):
    return [{"referenceCategory": "PACKAGE-MANAGER", "referenceType": "purl", "referenceLocator": locator}]


def main():
    args = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    args.add_argument("--dmg", type=pathlib.Path, required=True)
    args.add_argument("--build", type=pathlib.Path, required=True, help="the SwiftPM build folder the app came from")
    args = args.parse_args()

    version = re.search(r'^VERSION="(.+)"$', (APP / "scripts/build-app.sh").read_text(), re.M).group(1)
    digest = hashlib.sha256(args.dmg.read_bytes()).hexdigest()
    root = package("SquadDive", version, f"{REPO}/releases/download/v{version}/SquadDive.dmg", "MIT", packageFileName="SquadDive.dmg",
                   primaryPackagePurpose="APPLICATION", checksums=[{"algorithm": "SHA256", "checksumValue": digest}])
    parts, links = [], []

    def add(part, parent=root, relation="CONTAINS"):
        parts.append(part)
        links.append({"spdxElementId": parent["SPDXID"], "relationshipType": relation, "relatedSpdxElement": part["SPDXID"]})
        return part

    swift = {}
    for pin in json.loads((APP / "Package.resolved").read_text())["pins"]:
        url, state = pin["location"], pin["state"]
        path = re.sub(r"^https://|\.git$", "", url)
        release = state.get("version") or state["revision"]
        swift[pin["identity"]] = add(package(path.split("/")[-1], release, f"git+{url}@{state['revision']}",
                                             LICENSES.get(pin["identity"], "NOASSERTION"), externalRefs=purl(f"pkg:swift/{path}@{release}")))

    # Prebuilt libraries aren't in Package.resolved, only in what SwiftPM wrote down when it fetched them.
    built = json.loads((args.build / "workspace-state.json").read_text())["object"]
    missing = set(swift) - {d["packageRef"]["identity"] for d in built["dependencies"]}
    if missing:
        sys.exit(f"error: {args.build} wasn't built with {', '.join(sorted(missing))}")
    for item in built["artifacts"]:
        source = item["source"]
        if source.get("type") != "remote":
            continue
        tag = re.search(r"/v?(\d[^/]*)/[^/]+$", source["url"])
        add(package(item["targetName"], tag and tag.group(1), source["url"], LICENSES.get(item["targetName"], "NOASSERTION"),
                    checksums=[{"algorithm": "SHA256", "checksumValue": source["checksum"]}]), swift[item["packageRef"]["identity"]])

    for folder in sorted(p for p in (APP / "Vendor").iterdir() if p.is_dir()):
        text = (folder / "LICENSE").read_text().lstrip()
        license_id = "MIT" if text.startswith("MIT License") else "Apache-2.0" if text.startswith("Apache License") else "NOASSERTION"
        add(package(folder.name, None, VENDORED.get(folder.name, "NOASSERTION"), license_id,
                    comment=f"Source copied into app/Vendor/{folder.name}"))

    # Resources/MemoryGraph/graph.js. Build tools and type definitions are in the lock file too, but not in the bundle.
    for path, item in json.loads((APP / "Web/memory-graph/package-lock.json").read_text())["packages"].items():
        if path and not item.get("dev") and not item.get("peer"):
            name = path.split("node_modules/")[-1]
            add(package(name, item["version"], item["resolved"], item.get("license", "NOASSERTION"),
                        externalRefs=purl(f"pkg:npm/{name.replace('@', '%40')}@{item['version']}"),
                        comment="Bundled into Resources/MemoryGraph/graph.js"))

    ids = [p["SPDXID"] for p in [root, *parts]]
    if len(ids) != len(set(ids)):
        sys.exit("error: two packages in the SBOM have the same name")
    json.dump({
        "spdxVersion": "SPDX-2.3", "dataLicense": "CC0-1.0", "SPDXID": "SPDXRef-DOCUMENT", "name": f"SquadDive-{version}",
        "documentNamespace": f"{REPO}/sbom/{version}-{digest[:16]}",
        "creationInfo": {"created": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                         "creators": ["Organization: SquadDive", "Tool: app/scripts/sbom.py"]},
        "packages": [root, *parts],
        "relationships": [{"spdxElementId": "SPDXRef-DOCUMENT", "relationshipType": "DESCRIBES", "relatedSpdxElement": root["SPDXID"]}, *links],
    }, sys.stdout, indent=2)
    print()


main()
