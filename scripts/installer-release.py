"""Synchronize the installer with an already published, tested ARM64 image."""
import argparse
import datetime
import hashlib
import json
import math
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "install-manifest.json"
INSTALL = ROOT / "install.sh"
COMPOSE = "deploy/docker-compose.yml"
PIN = re.compile(r'^MANIFEST_SHA256="[0-9a-f]{64}"$', re.M)
DIGEST = r"sha256:[0-9a-f]{64}"


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def version(value):
    require(re.fullmatch(r"(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){2}", value),
            f"Expected stable X.Y.Z, got {value!r}")
    return tuple(map(int, value.split(".")))


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True)


def inspect_release(repo, tag, tested):
    local = json.loads(docker("image", "inspect", tested))[0]
    require(local["Os"] == "linux" and local["Architecture"] == "arm64",
            "The tested image must be linux/arm64")
    cmd = ("buildx", "imagetools", "inspect")
    info = docker(*cmd, f"{repo}:{tag}")
    match = re.search(r"^Digest:\s+(" + DIGEST + r")\s*$", info, re.M)
    require(match, "Missing registry digest")
    digest = match[1]

    def read_descriptor(key):
        require(re.fullmatch(DIGEST, key), "Invalid registry digest")
        return json.loads(docker(*cmd, "--raw", f"{repo}@{key}"))

    manifest = read_descriptor(digest)
    if "manifests" in manifest:
        arm = [item["digest"] for item in manifest["manifests"]
               if item.get("platform", {}).get("architecture") == "arm64"
               and item["platform"].get("os") == "linux"]
        require(len(arm) == 1, "Expected exactly one linux/arm64 manifest")
        manifest = read_descriptor(arm[0])
    # The containerd image store reports .Id as the OCI index digest (not
    # the config digest), so index equality is the published==tested proof.
    require(digest == local["Id"],
            "Published image differs from the tested image")
    # Extracted size: du of the tested image rootfs (exp-measure-image.sh
    # method) — the containerd .Size field is the compressed content store.
    du = docker("run", "--rm", "--entrypoint", "sh", tested, "-c",
                "du -sx --block-size=1 / 2>/dev/null | tail -1")
    extracted = int(du.strip().split()[0])
    return digest, sum(layer["size"] for layer in manifest["layers"]), extracted


def promote(data, tag, tested, pico):
    previous = data["stable"]
    require(version(tag) > version(previous) and tag not in data["releases"],
            "Refusing downgrade or overwrite of an existing release")
    old = data["releases"][previous]
    digest, compressed, extracted = inspect_release(old["image_repo"], tag, tested)
    disk = old["disk"].copy()
    disk["image_compressed_gib"] = math.ceil(compressed * 100 / 2**30) / 100
    disk["image_extracted_gib"] = math.ceil(extracted * 100 / 2**30) / 100
    disk["min_free_gib"] = max(disk["min_free_gib"], math.ceil(10 * sum(
        disk[k] for k in ("weights_gib", "image_compressed_gib",
                          "image_extracted_gib", "temp_headroom_gib"))) / 10)
    today = datetime.date.today().isoformat()
    url = f"https://github.com/xcesco/efestoai-agx-thor-qwen4/releases/tag/{tag}"
    entry = dict(old, image_tag=tag, image_digest=digest, image_arch="linux/arm64",
                 pico_version=pico or old["pico_version"], released=today,
                 candidate=False, github_release=url, disk=disk,
                 image_note="Registry image verified against the tested ARM64 image.",
                 models_note=f"Same checkpoints and release assets as {previous}.",
                 disk_note="Compressed = registry layer sum (content store); extracted = du -sx of the tested image rootfs (exp-measure-image.sh method); conservative free space.",
                 notes=f"See {url}")
    data.update(stable=tag, updated_at=today, releases={tag: entry, **data["releases"]})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--sync", action="store_true", help="Refresh checksums only")
    mode.add_argument("--release", help="Promote a published X.Y.Z")
    parser.add_argument("--tested-image", help="Local tested RC tag or image ID")
    parser.add_argument("--reuse-models", action="store_true",
                        help="Confirm unchanged checkpoints, assets and model requirements")
    parser.add_argument("--pico-version")
    args = parser.parse_args()
    raw = MANIFEST.read_bytes()
    data = json.loads(raw)
    require(data["compose_file"] == COMPOSE, "Unexpected Compose path")
    checksum = hashlib.sha256((ROOT / COMPOSE).read_bytes()).hexdigest()
    script = INSTALL.read_text()
    if args.release is not None:
        require(args.tested_image and args.reuse_models,
                "Promotion requires --tested-image and --reuse-models")
        promote(data, args.release, args.tested_image, args.pico_version)
    tag = data["stable"]
    version(tag)
    entry = data["releases"][tag]
    require(entry["image_tag"] == tag and entry["candidate"] is False
            and entry["image_arch"] == "linux/arm64"
            and re.fullmatch(DIGEST, entry["image_digest"]), "Invalid stable image")
    write = args.sync or args.release is not None
    if write and (args.release or data["compose_sha256"] != checksum):
        data["compose_sha256"] = checksum
        raw = (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode()
    require(data["compose_sha256"] == checksum, "Compose checksum mismatch")
    pin = hashlib.sha256(raw).hexdigest()
    updated, count = PIN.subn(f'MANIFEST_SHA256="{pin}"', script)
    require(count == 1, "Expected exactly one installer pin")
    if write:
        if raw != MANIFEST.read_bytes():
            MANIFEST.write_bytes(raw)
        if updated != script:
            INSTALL.write_text(updated)
    else:
        require(updated == script, "Installer checksum mismatch: run make sync-installer")
    print(f"stable={tag} image={entry['image_digest']} manifest={pin}")


if __name__ == "__main__":
    main()
