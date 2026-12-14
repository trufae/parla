#!/usr/bin/env python3
"""Build Parla sticker ZIPs from local Telegram packs."""

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import tempfile
from urllib.parse import urlsplit
import zipfile


ROOT = Path(__file__).resolve().parents[2]
PACKS = (
    ("HotCherry", "hot-cherry", "Hot Cherry"),
    ("CupidKitty", "cupid-kitty", "Cupid Kitty"),
    ("VampireQueen", "marceline", "Marceline"),
    ("Radare", "radare", "Radare"),
)
STICKER_EXTENSIONS = {".gif", ".png", ".tgs", ".webm", ".webp"}
INVALID_FILENAME_CHARS = re.compile(r'[<>:"/\\|?*\x00-\x1f]')


def telegram_pack_name(source_url):
    url = urlsplit(source_url)
    match = re.fullmatch(r"/addstickers/([A-Za-z][A-Za-z0-9_]{0,63})/?", url.path)
    if url.scheme != "https" or url.netloc not in {"t.me", "telegram.me"} or not match:
        raise ValueError("Expected a https://t.me/addstickers/<pack-name> URL")
    return match[1]


def write_zip(path, files):
    # Fixed timestamps, permissions and ordering make rebuilds byte-for-byte stable.
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        staged = Path(tmp) / "pack.zip"
        with zipfile.ZipFile(staged, "w", compression=zipfile.ZIP_DEFLATED,
                             compresslevel=9) as archive:
            for name, content in sorted(files.items()):
                info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
                info.create_system = 3
                info.external_attr = 0o100644 << 16
                info.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(info, content, compresslevel=9)
        staged.replace(path)


def sticker_files(sticker_set, read_file, title):
    title = INVALID_FILENAME_CHARS.sub("-", title).replace("_", "-").strip(" .")
    title = title.encode("utf-8")[:120].decode("utf-8", errors="ignore") or "Telegram"
    files = {}
    for sticker in sticker_set["stickers"]:
        relative = PurePosixPath(sticker["local_file"])
        suffix = relative.suffix.lower()
        if (relative.is_absolute() or ".." in relative.parts or "\\" in str(relative)
                or suffix not in STICKER_EXTENSIONS):
            raise ValueError(f"Unsupported or unsafe sticker path: {relative}")
        content = read_file(relative)
        if not content:
            raise ValueError(f"Empty sticker: {relative}")
        emoji = sticker.get("emoji") or ""
        if "__" in emoji or INVALID_FILENAME_CHARS.search(emoji) or len(emoji.encode("utf-8")) > 64:
            raise ValueError(f"Unsafe emoji: {emoji!r}")
        checksum = hashlib.sha256(content).hexdigest()
        files[f"stickers/{title}__{emoji}__{checksum}{suffix}"] = content
    if not files:
        raise ValueError(f"Empty pack: {title}")
    return files


def write_pack(output, metadata, read_file):
    sticker_set = metadata["sticker_set"]
    title = sticker_set.get("title") or sticker_set["name"]
    files = sticker_files(sticker_set, read_file, title)
    source_url = f"https://t.me/addstickers/{telegram_pack_name(metadata['source_url'])}"
    readme = (
        f"# {title}\n\n"
        "Extract this ZIP and merge its `stickers` folder into your Parla data folder. "
        "Keep the filenames so Parla can read the pack name and emoji. "
        "[Find your Parla data folder]"
        "(https://github.com/trufae/parla/blob/main/www/stickers/README.md#find-your-data-folder).\n\n"
        f"[Original Telegram pack]({source_url})\n"
    )
    write_zip(output, {**files, "README.md": readme.encode("utf-8")})
    return len(files)


def repackage(input_path, output):
    if input_path.resolve() == output.resolve():
        raise ValueError("The output must differ from the input archive")
    with zipfile.ZipFile(input_path) as archive:
        manifests = [name for name in archive.namelist()
                     if PurePosixPath(name).name == "metadata.json"]
        if len(manifests) != 1:
            raise ValueError("Expected one metadata.json in the input archive")
        manifest = PurePosixPath(manifests[0])
        metadata = json.loads(archive.read(manifests[0]))
        return write_pack(output, metadata,
                          lambda relative: archive.read(str(manifest.parent / relative)))


def read_sticker(source, relative):
    path = (source / relative).resolve()
    if not path.is_relative_to(source):
        raise ValueError(f"Unsupported or unsafe sticker path: {path}")
    return path.read_bytes()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument("--output", type=Path, default=ROOT / "scripts/stickers/packs")
    parser.add_argument("--starter-output", type=Path,
                        default=ROOT / "scripts/stickers/packs/parla-starter-stickers.zip",
                        help="Starter ZIP for external hosting (kept outside the website)")
    parser.add_argument("--pack", type=Path, help="Repackage an existing Telegram download ZIP")
    parser.add_argument("--pack-output", type=Path, help="Destination for --pack")
    args = parser.parse_args()
    if args.pack:
        output = args.pack_output or args.pack.with_name(f"{args.pack.stem}-parla.zip")
        try:
            count = repackage(args.pack, output)
        except (OSError, KeyError, ValueError, zipfile.BadZipFile) as error:
            parser.exit(1, f"error: {error}\n")
        print(f"{output}: {count} stickers")
        return
    if args.pack_output:
        parser.error("--pack-output requires --pack")
    readme = (ROOT / "www/stickers/README.md").read_bytes()
    attribution = (ROOT / "www/stickers/ATTRIBUTION.md").read_bytes()
    packs = []
    combined = {}
    # Read and validate every input before creating any archives.
    for directory, slug, title in PACKS:
        source = (args.source / directory).resolve()
        metadata = json.loads((source / "metadata.json").read_text())
        files = sticker_files(metadata["sticker_set"],
                              lambda relative: read_sticker(source, relative), title)
        expected_url = f"https://t.me/addstickers/{directory}"
        if metadata["source_url"] != expected_url:
            raise ValueError(f"Unexpected source for {directory}")
        packs.append((slug, title, expected_url, files))
        combined.update(files)

    args.output.mkdir(parents=True, exist_ok=True)
    manifest = []
    for slug, title, url, files in packs + [
            ("parla-starter-stickers", "Parla starter collection", "", combined)]:
        sources = [(title, url)] if url else [(p[1], p[2]) for p in packs]
        path = args.output / f"{slug}.zip" if url else args.starter_output
        write_zip(path, {**files, "README.md": readme,
                         "ATTRIBUTION.md": attribution})
        manifest.append({"file": path.name, "title": title, "stickers": len(files),
                         "bytes": path.stat().st_size,
                         "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                         "sources": [{"title": name, "url": link} for name, link in sources]})
        print(f"{path.name}: {len(files)} stickers, {path.stat().st_size:,} bytes")
    (args.output / "manifest.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    (args.output / "SHA256SUMS").write_text(
        "".join(f"{pack['sha256']}  {pack['file']}\n" for pack in manifest), encoding="utf-8")


if __name__ == "__main__":
    main()
