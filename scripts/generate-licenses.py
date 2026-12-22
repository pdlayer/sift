#!/usr/bin/env python3
"""Generate app/Resources/ThirdPartyLicenses.json from Cargo.lock and bundled assets.

Runs 100% offline when Cargo crates are cached locally. Deduplicates identical
license texts by content hash while preserving exact copyright and NOTICE files.
"""

import hashlib
import json
import os
import plistlib
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_PATH = os.path.join(ROOT, "app", "Resources", "ThirdPartyLicenses.json")
INFO_PLIST = os.path.join(ROOT, "app", "Resources", "Info.plist")
CC_BY_SA_PATH = os.path.join(ROOT, "scripts", "licenses", "CC-BY-SA-4.0.txt")

FEATURED = {"librqbit", "uniffi", "tokio", "thiserror"}

MIT_TEMPLATE = """MIT License

Copyright (c) {authors}

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""

ZLIB_TEMPLATE = """zlib License

Copyright (c) {authors}

This software is provided 'as-is', without any express or implied
warranty. In no event will the authors be held liable for any damages
arising from the use of this software.

Permission is granted to anyone to use this software for any purpose,
including commercial applications, and to alter it and redistribute it
freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must not
   claim that you wrote the original software. If you use this software
   in a product, an acknowledgment in the product documentation would be
   appreciated but is not required.
2. Altered source versions must be plainly marked as such, and must not be
   misrepresented as being the original software.
3. This notice may not be removed or altered from any source distribution."""

NATURAL_EARTH_TEXT = """Natural Earth Public Domain License

All versions of Natural Earth raster + vector map data found on this website
(naturalearthdata.com) are in the public domain. You may use the maps in any
manner, including modifying the content and design, electronic dissemination,
and offset printing. The primary authors, Tom Patterson and Nathaniel Vaughn
Kelso, and all other contributors renounce all financial claim to the maps and
invite you to use them for personal, educational, and commercial purposes.

No permission is needed to use Natural Earth. Crediting the authors is
unnecessary.

Source: https://www.naturalearthdata.com/about/terms-of-use/"""


def load_app_version() -> str:
    with open(INFO_PLIST, "rb") as f:
        return plistlib.load(f).get("CFBundleShortVersionString", "0.1.0")


def load_cargo_packages():
    env = os.environ.copy()
    env.setdefault("CARGO_NET_OFFLINE", "true")
    host = subprocess.check_output(["rustc", "-vV"], env=env, text=True)
    target = next(
        line.split(": ", 1)[1].strip()
        for line in host.splitlines()
        if line.startswith("host: ")
    )
    raw = subprocess.check_output(
        [
            "cargo", "metadata",
            "--format-version", "1",
            "--locked",
            "--filter-platform", target,
        ],
        cwd=ROOT,
        env=env,
    )
    meta = json.loads(raw)
    return [p for p in meta["packages"] if p["source"] is not None]


def find_standard_text(pkgs, spdx_id: str) -> str:
    for p in pkgs:
        if p.get("license") != spdx_id:
            continue
        pdir = os.path.dirname(p["manifest_path"])
        for fname in sorted(os.listdir(pdir)):
            if any(k in fname.upper() for k in ("LICEN", "COPYING")):
                fpath = os.path.join(pdir, fname)
                if os.path.isfile(fpath):
                    with open(fpath, "r", encoding="utf-8", errors="replace") as f:
                        content = f.read().strip()
                    if content:
                        return content
    raise RuntimeError(f"Could not locate canonical {spdx_id} text in cargo cache")


def read_crate_licenses(p, apache_text: str, mpl_text: str):
    pdir = os.path.dirname(p["manifest_path"])
    files = sorted(
        f for f in os.listdir(pdir)
        if os.path.isfile(os.path.join(pdir, f))
        and any(k in f.upper() for k in ("LICEN", "COPYING", "NOTICE", "UNLICENSE"))
    )
    parts = []
    for fname in files:
        fpath = os.path.join(pdir, fname)
        try:
            with open(fpath, "r", encoding="utf-8", errors="replace") as f:
                content = f.read().strip()
        except OSError:
            continue
        if content:
            parts.append((fname, content))

    if parts:
        if len(parts) == 1:
            return parts[0][1], None
        return "\n\n".join(f"=== {name} ===\n\n{body}" for name, body in parts), None

    lic = p.get("license") or ""
    authors = ", ".join(p.get("authors") or []) or f"{p['name']} contributors"
    note = (
        f"The crates.io package archive for {p['name']} {p['version']} did not include "
        f"a standalone license file. Full standard {lic} license text is reproduced below."
    )
    if "Apache-2.0" in lic:
        return f"Copyright (c) {authors}\n\n{apache_text}", note
    if "MPL-2.0" in lic:
        return f"Copyright (c) {authors}\n\n{mpl_text}", note
    if "MIT" in lic:
        return MIT_TEMPLATE.format(authors=authors), note
    if "Zlib" in lic:
        return ZLIB_TEMPLATE.format(authors=authors), note
    return f"License: {lic}\nCopyright (c) {authors}", note


def main() -> int:
    pkgs = load_cargo_packages()
    apache_text = find_standard_text(pkgs, "Apache-2.0")
    mpl_text = find_standard_text(pkgs, "MPL-2.0")

    with open(os.path.join(ROOT, "LICENSE"), "r", encoding="utf-8") as f:
        sift_license = f.read().strip()
    with open(CC_BY_SA_PATH, "r", encoding="utf-8") as f:
        cc_by_sa = f.read().strip()

    texts = {}

    def intern(text: str) -> str:
        h = hashlib.sha256(text.encode("utf-8")).hexdigest()[:16]
        texts[h] = text
        return h

    items = [
        {
            "id": "sift",
            "name": "Sift",
            "version": load_app_version(),
            "license": "BSD-3-Clause-Clear",
            "category": "app",
            "author": "pdlayer <hello@pdlayer.com>",
            "url": "https://github.com/pdlayer/sift",
            "notice": None,
            "textId": intern(sift_license),
        },
        {
            "id": "data-geolite2",
            "name": "GeoIP Country Data (GeoLite2 / Loyalsoldier/geoip)",
            "version": "bundled",
            "license": "CC-BY-SA-4.0",
            "category": "data",
            "author": "MaxMind, Inc. / Loyalsoldier",
            "url": "https://www.maxmind.com",
            "notice": (
                "This product includes GeoLite2 data created by MaxMind, available from "
                "https://www.maxmind.com. Country CIDR lists distributed by "
                "Loyalsoldier/geoip (https://github.com/Loyalsoldier/geoip) were converted "
                "into compact binary lookup tables (ip-country.bin and ip-country-v6.bin) "
                "for 100% offline use. ShareAlike: these adapted database files are "
                "licensed separately under CC BY-SA 4.0 "
                "(https://creativecommons.org/licenses/by-sa/4.0/) and may be freely "
                "redistributed or adapted under the same license. Sift's own source code "
                "remains under BSD-3-Clause-Clear."
            ),
            "textId": intern(cc_by_sa),
        },
        {
            "id": "data-natural-earth",
            "name": "Natural Earth 110m Land",
            "version": "110m",
            "license": "Public Domain",
            "category": "data",
            "author": "Natural Earth contributors",
            "url": "https://www.naturalearthdata.com",
            "notice": (
                "Made with Natural Earth. Free vector and raster map data @ "
                "naturalearthdata.com. Converted to app/Resources/world-land.json for "
                "offline peer map rendering."
            ),
            "textId": intern(NATURAL_EARTH_TEXT),
        },
    ]

    seen = set()
    for p in sorted(pkgs, key=lambda x: (x["name"].lower(), x["version"])):
        cid = f"crate-{p['name']}-{p['version']}"
        if cid in seen:
            continue
        seen.add(cid)
        full_text, fallback_note = read_crate_licenses(p, apache_text, mpl_text)
        authors = ", ".join(p.get("authors") or []) or None
        items.append(
            {
                "id": cid,
                "name": p["name"],
                "version": p["version"],
                "license": p.get("license") or "Unknown",
                "category": "core" if p["name"] in FEATURED else "dependency",
                "author": authors,
                "url": p.get("repository")
                or p.get("homepage")
                or f"https://crates.io/crates/{p['name']}",
                "notice": fallback_note,
                "textId": intern(full_text),
            }
        )

    payload = {"items": items, "texts": texts}
    with open(OUT_PATH, "w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, separators=(",", ":"))

    print(
        f"Generated {os.path.relpath(OUT_PATH, ROOT)}: "
        f"{len(items)} items, {len(texts)} unique texts, "
        f"{os.path.getsize(OUT_PATH) / 1024:.1f} KB"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
