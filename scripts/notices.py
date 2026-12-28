#!/usr/bin/env python3
"""Writes licenses/NOTICES.txt, which both apps show under About.

Run it after changing the engine's dependencies. It collects the licence text of
every library linked into the apps, and names those that share a text together.
"""
import json
import pathlib
import subprocess

root = pathlib.Path(__file__).resolve().parent.parent
licenses = root / "licenses"
targets = ["aarch64-apple-ios", "aarch64-linux-android", "x86_64-linux-android"]


def cargo(*args):
    return subprocess.run(["cargo", *args], cwd=root, check=True, capture_output=True, text=True).stdout


linked = set()
for target in targets:
    tree = cargo("tree", "-p", "dictio-core", "-e", "normal,no-proc-macro", "--target", target, "--prefix", "none", "-f", "{p}")
    linked |= {tuple(line.split()[:2]) for line in tree.splitlines() if line}

texts = {}
apache = None
for package in json.loads(cargo("metadata", "--format-version", "1"))["packages"]:
    name = package["name"]
    if (name, "v" + package["version"]) not in linked or name == "dictio-core":
        continue
    folder = pathlib.Path(package["manifest_path"]).parent
    files = sorted(f for f in folder.iterdir() if f.name.upper().startswith(("LICENSE", "LICENCE")))
    apache = apache or next((f.read_text() for f in files if "APACHE" in f.name.upper()), None)
    chosen = [f for f in files if "MIT" in f.name.upper()] or [f for f in files if "APACHE" not in f.name.upper()]
    if not chosen and (licenses / f"{name}.txt").exists():
        chosen = [licenses / f"{name}.txt"]
    if not chosen:
        raise SystemExit(f"{name}: no licence file found, add its text as licenses/{name}.txt")
    for file in chosen + [f for f in files if "UNICODE" in f.name.upper()]:
        texts.setdefault(" ".join(file.read_text().split()), (file.read_text().strip(), []))[1].append(name)

parts = [
    (licenses / "sources.txt").read_text(),
    "OPEN ENGLISH WORDNET AND PRINCETON WORDNET\n\n" + (licenses / "WordNet.txt").read_text(),
    "ATKINSON HYPERLEGIBLE NEXT\n\n" + (licenses / "AtkinsonHyperlegibleNext-OFL.txt").read_text(),
]
for text, names in sorted(texts.values(), key=lambda t: sorted(t[1])):
    parts.append(", ".join(sorted(set(names))).upper() + "\n\n" + text)
parts.append("ANDROIDX, JETPACK COMPOSE, KOTLIN AND MATERIAL SYMBOLS (ANDROID APP ONLY)\n\n" + apache)
(licenses / "NOTICES.txt").write_text("\n\n\n".join(p.strip() for p in parts) + "\n")
