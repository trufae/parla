# Sticker packs

## Just want stickers for Parla?

Download the [starter collection](https://radare.org/parla-starter-stickers.zip).
The [installation README](../../www/stickers/README.md) explains how to pick a
pack, merge it into Parla's sticker folder, and find it in the picker. These
downloads are ready to use: no Telegram account, token or converter is needed.

## Prepare the public downloads

From the repository root, with the local `HotCherry/`,
`CupidKitty/`, `VampireQueen/` and `Radare/` WIP directories available here:

```sh
make -C scripts/stickers packs
```

This writes the combined `parla-starter-stickers.zip`, four individual packs,
`manifest.json` and `SHA256SUMS` to `scripts/stickers/packs/`. All generated
downloads and metadata are ignored by Git and kept outside the website.
The website links only to the externally hosted starter ZIP at
<https://radare.org/parla-starter-stickers.zip>. Upload rebuilt starter archives
there separately. Other WIP downloads remain outside the starter collection.

`package.py` reads each pack's metadata and writes its stickers as
`Pack__emoji__checksum.ext`, retaining the original bytes and emoji.
Each ZIP contains a `stickers/` folder, the user README and the complete
[artwork credits and license status](../../www/stickers/ATTRIBUTION.md);
raw Telegram API responses and thumbnails are excluded. Rebuilds use fixed ZIP
timestamps and ordering. The source downloads are local inputs, not required
to build the app or website. For another input/output location, use
`python3 scripts/stickers/package.py --source /path/to/packs --output /path/to/output`.
Use `--starter-output /path/to/parla-starter-stickers.zip` to choose the combined
archive's destination. Upload rebuilt starter archives to the external host
when updating the published collection.

Maintain `www/stickers/ATTRIBUTION.md` as the shared credit document for the
website and all ZIPs. Preserve verified artist/animator names, public contact
links, original `t.me/addstickers/` links, original copyright notices and exact
license terms when available. Mark missing authors, contacts and permissions
explicitly instead of guessing or applying Parla's software license. The current
packs' conversion and redistribution permissions remain unverified; attribution
does not establish permission. Record permission evidence before treating a pack
as cleared for distribution.

## Download a Telegram pack

Create a Telegram bot with [@BotFather](https://t.me/BotFather) and use its
token with Python 3. Parla GTK plays TGS stickers through glottie, so the script
packages the TGS, WebP, or WebM files as downloaded.

```sh
export TELEGRAM_BOT_TOKEN='123456789:replace-with-your-token'
scripts/stickers/download.sh 'https://t.me/addstickers/abangtheo'
```

Extract `abangtheo.zip` and merge its `stickers` folder into your Parla data
folder. See the [installation instructions](../../www/stickers/README.md#install-in-parla).
Pass a second argument to choose a different ZIP destination, or run
`python3 scripts/stickers/download.py` directly with the same arguments.

If you already have an archive from an older download script, repackage it
locally. The output defaults to `<input-name>-parla.zip`.

```sh
python3 scripts/stickers/package.py --pack hotcherry.zip
```

Use the conversion workflow below to make GIFs or WebMs for other clients,
or to convert TGS stickers that use features such as text layers or expressions.

## Download a Signal pack

Signal packs need no bot token. Install Bash, `curl`, `jq`, `openssl`, Python 3,
and `zip`, then pass the complete `signal.art` URL in quotes so the shell does
not interpret its `#` or `&` characters:

```sh
scripts/stickers/signal.sh 'https://signal.art/addstickers#pack_id=...&pack_key=...'
```

The default output name is `<pack-id>.zip`; pass a second argument to choose a
different destination. More public Signal packs can be found at
[signalstickers.org](https://signalstickers.org/).

## Convert a pack for other clients

Use `download.sh --raw` to save a Telegram archive with its metadata for
`convert.sh`. The Vala renderer uses the same pinned glottie as Parla GTK and
streams transparent frames to FFmpeg. Animated stickers become looping GIFs
by default, or VP9 WebM with `ANIMATED_FORMAT=webm`. Static TGS stickers become
lossless WebP when `cwebp` is installed and PNG otherwise. Telegram WebM input
is decoded with FFmpeg's `libvpx-vp9` decoder to preserve transparency.

```bash
scripts/stickers/download.sh --raw 'https://t.me/addstickers/HotCherry' hotcherry.zip
make -C scripts/stickers convert INPUT="$PWD/hotcherry.zip" \
  OUTPUT="$PWD/hotcherry-gif.zip" ANIMATED_SCALE=0.3 ANIMATED_FPS=20
python3 scripts/stickers/package.py --pack hotcherry-gif.zip
```

You can also run `scripts/stickers/convert.sh INPUT.zip [OUTPUT.zip]` directly
and set `ANIMATED_SCALE`, `ANIMATED_FPS` and `ANIMATED_FORMAT` in the environment.
The converter builds the Vala renderer on demand for TGS input, without GTK.
To build it ahead of time, run `make -C scripts/stickers tgs-render`. Set
`GLOTTIE_CONVERTER` to use an existing `tgs-render` executable. On macOS,
`make -C scripts/stickers macos-deps` installs the build tools and encoders.

When glottie reports an unsupported feature, the converter tries `lottie2gif`
from `PATH` or the local tools directory. Some packs, including HotCherry,
contain stickers that need this fallback. Build it with:

```sh
make -C scripts/stickers lottie2gif
```

This builds Samsung's [rlottie renderer](https://github.com/Samsung/rlottie)
at `scripts/stickers/.tools/bin/lottie2gif`. Set `RLOTTIE_CONVERTER` to the
path of a `lottie2gif` executable to use it for all TGS stickers. To install
the fallback on your `PATH`, run:

```sh
make -C scripts/stickers install PREFIX="$HOME/.local"
export PATH="$HOME/.local/bin:$PATH"
```

## Further documentation

For more details you can learn about stickers:

Telegram:

* [Stickers](https://combot.org/stickers)
* [sticker documentation](https://core.telegram.org/stickers) and
[Bot API documentation](https://core.telegram.org/bots/api#stickers).

DeltaChat:

* [StickerBot](https://github.com/deltachat-bot/stickersbot)

Signal:

* [Stickers](https://signalstickers.org/)
