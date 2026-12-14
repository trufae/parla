#!/usr/bin/env python3
"""Download a Telegram sticker pack as an install-ready Parla ZIP."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import urlopen

from package import telegram_pack_name, write_pack, write_zip


def fetch(url, operation):
    for attempt in range(4):
        try:
            with urlopen(url, timeout=20) as response:
                return response.read()
        except HTTPError as error:
            status = error.code
            error.close()
            if attempt == 3 or (status != 429 and status < 500):
                raise ValueError(f"{operation} failed (HTTP {status})") from None
        except (URLError, TimeoutError):
            if attempt == 3:
                raise ValueError(f"{operation} could not reach Telegram") from None
        time.sleep(1)


def api_call(token, method, **params):
    url = f"https://api.telegram.org/bot{token}/{method}?{urlencode(params)}"
    response = json.loads(fetch(url, method))
    if not response.get("ok"):
        raise ValueError(f"{method} failed (Telegram error {response.get('error_code', 'unknown')})")
    return response["result"]


def download_file(token, item, stem, fallback_suffix):
    file = api_call(token, "getFile", file_id=item["file_id"])
    remote_path = file["file_path"]
    suffix = Path(remote_path).suffix.lower()
    if not re.fullmatch(r"\.[a-z0-9]{1,8}", suffix):
        suffix = fallback_suffix
    if item.get("is_animated"):
        suffix = ".tgs"
    elif item.get("is_video"):
        suffix = ".webm"
    relative = stem + suffix
    url = f"https://api.telegram.org/file/bot{token}/{quote(remote_path)}"
    data = fetch(url, f"Download {relative}")
    if not data:
        raise ValueError(f"Telegram returned an empty file for {relative}")
    item.update(local_file=relative, telegram_file=file)
    return relative, data


def download_pack(pack_name, output, token, raw):
    token = quote(token, safe=":")
    source_url = f"https://t.me/addstickers/{pack_name}"
    print(f"Fetching {source_url}", file=sys.stderr)
    sticker_set = api_call(token, "getStickerSet", name=pack_name)
    metadata = {
        "archive_version": 1,
        "source_url": source_url,
        "downloaded_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "sticker_set": sticker_set,
    }
    files = {}
    if raw:
        files["telegram.json"] = json.dumps(sticker_set, ensure_ascii=False, indent=2).encode("utf-8")
    stickers = sticker_set["stickers"]
    for index, sticker in enumerate(stickers, 1):
        print(f"Downloading sticker {index}/{len(stickers)}", file=sys.stderr)
        name, data = download_file(token, sticker, f"stickers/{index:03d}", ".webp")
        files[name] = data

    if raw:
        thumbnail = sticker_set.get("thumbnail")
        if thumbnail:
            name, data = download_file(token, thumbnail, "thumbnail", ".webp")
            files[name] = data
        files["metadata.json"] = json.dumps(metadata, ensure_ascii=False, indent=2).encode("utf-8")
        write_zip(output, {f"{pack_name}/{name}": data for name, data in files.items()})
    else:
        write_pack(output, metadata, lambda path: files[str(path)])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("url", help="https://t.me/addstickers/<pack-name>")
    parser.add_argument("output", nargs="?", type=Path, help="Destination ZIP (default: <pack-name>.zip)")
    parser.add_argument("--raw", action="store_true", help="Include the original Telegram pack and metadata")
    args = parser.parse_args()
    try:
        pack_name = telegram_pack_name(args.url)
    except ValueError as error:
        parser.error(str(error))
    token = os.environ.get("TELEGRAM_BOT_TOKEN")
    if not token:
        parser.error("set TELEGRAM_BOT_TOKEN to your Telegram bot token")
    output = args.output or Path(f"{pack_name}.zip")
    try:
        download_pack(pack_name, output, token, args.raw)
    except (OSError, KeyError, ValueError) as error:
        parser.exit(1, f"error: {error}\n")
    print(output)


if __name__ == "__main__":
    main()
