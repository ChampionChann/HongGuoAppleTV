#!/usr/bin/env python3
"""Check ILikeVideo/HongGuoTV releases and refresh this repo's synced assets.

Runs in GitHub Actions (and locally). It:
  1. reads the latest upstream release (tag + assets),
  2. downloads release.json -> Resources/upstream.json,
  3. if the Android TV APK changed, extracts assets/algorithms/builtin.json
     -> Resources/algorithm.json (the playback algorithm, most frequently
     updated by upstream; a stale one yields HTTP 200 with an empty body),
  4. if a Tizen .wgt web package changed, re-extracts the pure-computation
     signing library / algorithm worker via extract_upstream_assets.py,
  5. bumps the build number in .sync-state.json (gen_xcodeproj.py reads it).

It prints a JSON summary and appends key=value lines to $GITHUB_OUTPUT.
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "HongGuoAppleTV" / "Resources"
STATE = ROOT / ".sync-state.json"
EXTRACT = ROOT / "scripts" / "extract_upstream_assets.py"
API = "https://api.github.com/repos/ILikeVideo/HongGuoTV/releases/latest"
RELEASES = "https://api.github.com/repos/ILikeVideo/HongGuoTV/releases?per_page=30"
ALGO_ENTRY = "assets/algorithms/builtin.json"
HEADERS = {"User-Agent": "HongGuoAppleTV-sync/1.0", "Accept": "application/vnd.github+json"}


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers=HEADERS)
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def get_json(url: str) -> dict:
    return json.loads(fetch(url))


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    rel = get_json(API)
    tag = rel.get("tag_name", "")
    assets = rel.get("assets", [])
    state = json.loads(STATE.read_text(encoding="utf-8")) if STATE.exists() else {}
    reasons: list[str] = []

    meta_asset = next((a for a in assets if a["name"] == "release.json"), None)
    if meta_asset:
        parsed = json.loads(fetch(meta_asset["browser_download_url"]))
        text = json.dumps(parsed, ensure_ascii=False, indent=2) + "\n"
        target = RES / "upstream.json"
        if not target.exists() or target.read_text(encoding="utf-8") != text:
            target.write_text(text, encoding="utf-8")
            reasons.append("release.json")

    # The playback algorithm ships inside the Android TV APK, not the WGT.
    apk = next((a for a in assets if a["name"].endswith(".apk")), None)
    apk_sha = state.get("apkSha256", "")
    if apk:
        with tempfile.TemporaryDirectory(prefix="hg-sync-") as td:
            pkg = Path(td) / apk["name"]
            pkg.write_bytes(fetch(apk["browser_download_url"]))
            digest = sha256(pkg)
            if digest != apk_sha:
                with zipfile.ZipFile(pkg) as z:
                    parsed = json.loads(z.read(ALGO_ENTRY))
                target = RES / "algorithm.json"
                target.write_text(json.dumps(parsed, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
                apk_sha = digest
                reasons.append("algorithm(" + parsed.get("version", "?") + ")")

    # Newer stable releases stop shipping the Tizen WGT; fall back to scanning
    # recent releases (including betas) for the newest web package.
    wgt = next((a for a in assets if a["name"].endswith(".wgt")), None)
    if not wgt:
        for old in get_json(RELEASES):
            cand = next((a for a in old.get("assets", []) if a["name"].endswith(".wgt")), None)
            if cand:
                wgt = cand
                break
    wgt_sha = state.get("wgtSha256", "")
    if wgt:
        with tempfile.TemporaryDirectory(prefix="hg-sync-") as td:
            pkg = Path(td) / wgt["name"]
            pkg.write_bytes(fetch(wgt["browser_download_url"]))
            digest = sha256(pkg)
            if digest != wgt_sha:
                subprocess.run([sys.executable, str(EXTRACT), str(pkg)], check=True)
                wgt_sha = digest
                reasons.append("web-assets(" + wgt["name"] + ")")

    if state.get("tag") != tag:
        reasons.append("tag=" + tag)

    changed = bool(reasons)
    build = int(state.get("build", 1))
    if changed:
        build += 1
        algo_version = ""
        algo_file = RES / "algorithm.json"
        if algo_file.exists():
            algo_version = json.loads(algo_file.read_text(encoding="utf-8")).get("version", "")
        state = {
            "tag": tag,
            "wgtSha256": wgt_sha,
            "apkSha256": apk_sha,
            "algorithmVersion": algo_version or state.get("algorithmVersion", ""),
            "build": build,
        }
        STATE.write_text(json.dumps(state, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    summary = {
        "changed": changed,
        "tag": tag,
        "build": build,
        "reason": "; ".join(reasons) if reasons else "upstream unchanged",
    }
    print(json.dumps(summary, ensure_ascii=False))
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as f:
            f.write(f"changed={str(changed).lower()}\n")
            f.write(f"tag={tag}\n")
            f.write(f"build={build}\n")
            f.write("reason=" + summary["reason"] + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
