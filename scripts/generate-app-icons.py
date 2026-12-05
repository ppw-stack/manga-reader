#!/usr/bin/env python3
"""Generate and validate Taka iOS app icons, previews, and social artwork.

Requires Pillow. The source artwork is kept under docs/; generated assets are
written to MangaReader/Resources/Assets.xcassets. App icons are flattened to
RGB PNGs without alpha or pre-applied corner masks.
"""

from __future__ import annotations

import argparse
import json
from dataclasses import dataclass
from pathlib import Path

try:
    from PIL import Image, ImageOps
except ImportError as exc:  # pragma: no cover - depends on the local toolchain
    raise SystemExit(
        "Pillow is required. Install it with 'python3 -m pip install Pillow' "
        "or set PYTHON to a Python environment that provides it."
    ) from exc

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "MangaReader" / "Resources" / "Assets.xcassets"
FLOW_RAW = ROOT / "docs" / "brand" / "flow-raw"
DOCS_ASSETS = ROOT / "docs" / "assets"
SOCIAL_PREVIEW = DOCS_ASSETS / "taka-social-preview-1280x640.png"
README_HERO = DOCS_ASSETS / "taka-readme-hero.png"
INFO = {"author": "xcode", "version": 1}


@dataclass(frozen=True)
class IconAsset:
    source_name: str
    appiconset: str
    icon_filename: str
    preview_set: str

    @property
    def source(self) -> Path:
        return FLOW_RAW / self.source_name

    @property
    def icon_path(self) -> Path:
        return ASSETS / self.appiconset / self.icon_filename

    @property
    def icon_contents_path(self) -> Path:
        return ASSETS / self.appiconset / "Contents.json"

    @property
    def preview_directory(self) -> Path:
        return ASSETS / f"{self.preview_set}.imageset"

    def preview_path(self, scale: int) -> Path:
        suffix = "" if scale == 1 else f"@{scale}x"
        return self.preview_directory / f"{self.preview_set}{suffix}.png"


ICONS = (
    IconAsset("taka-icon-ink-hero.png", "AppIcon.appiconset", "AppIcon.png", "IconPreviewInk"),
    IconAsset("taka-icon-paper-hero.png", "AppIconPaper.appiconset", "AppIconPaper.png", "IconPreviewPaper"),
    IconAsset(
        "taka-icon-sapphire-hero.png",
        "AppIconSapphire.appiconset",
        "AppIconSapphire.png",
        "IconPreviewSapphire",
    ),
)


def icon_contents(asset: IconAsset) -> dict:
    return {
        "images": [
            {
                "filename": asset.icon_filename,
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            }
        ],
        "info": INFO,
    }


def preview_contents(asset: IconAsset) -> dict:
    return {
        "images": [
            {
                "filename": asset.preview_path(scale).name,
                "idiom": "universal",
                "scale": f"{scale}x",
            }
            for scale in (1, 2, 3)
        ],
        "info": INFO,
    }


def load_rgb(path: Path) -> Image.Image:
    if not path.is_file():
        raise RuntimeError(f"Missing source artwork: {path.relative_to(ROOT)}")
    with Image.open(path) as source:
        return ImageOps.exif_transpose(source).convert("RGB")


def save_png(image: Image.Image, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, format="PNG", optimize=True)


def write_json(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def generate() -> None:
    for asset in ICONS:
        with load_rgb(asset.source) as source:
            icon = ImageOps.fit(source, (1024, 1024), method=Image.Resampling.LANCZOS)
            save_png(icon, asset.icon_path)
            for scale, edge in ((1, 60), (2, 120), (3, 180)):
                preview = icon.resize((edge, edge), Image.Resampling.LANCZOS)
                save_png(preview, asset.preview_path(scale))
        write_json(asset.icon_contents_path, icon_contents(asset))
        write_json(asset.preview_directory / "Contents.json", preview_contents(asset))

    with load_rgb(README_HERO) as hero:
        social = ImageOps.fit(
            hero,
            (1280, 640),
            method=Image.Resampling.LANCZOS,
            centering=(0.5, 0.5),
        )
        save_png(social, SOCIAL_PREVIEW)


def validate_png(path: Path, expected_size: tuple[int, int], errors: list[str]) -> None:
    relative = path.relative_to(ROOT)
    if not path.is_file():
        errors.append(f"Missing {relative}")
        return
    try:
        with Image.open(path) as image:
            image.load()
            if image.size != expected_size:
                errors.append(f"{relative}: expected {expected_size}, got {image.size}")
            if image.format != "PNG":
                errors.append(f"{relative}: expected PNG, got {image.format}")
            if image.mode != "RGB" or "A" in image.getbands() or "transparency" in image.info:
                errors.append(f"{relative}: expected opaque RGB without alpha, got {image.mode}")
    except Exception as exc:  # Report every broken asset in one run.
        errors.append(f"{relative}: unreadable image: {exc}")


def validate_json(path: Path, expected: dict, errors: list[str]) -> None:
    relative = path.relative_to(ROOT)
    if not path.is_file():
        errors.append(f"Missing {relative}")
        return
    try:
        actual = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        errors.append(f"{relative}: invalid JSON: {exc}")
        return
    if actual != expected:
        errors.append(f"{relative}: Contents.json does not match the generator specification")


def validate() -> list[str]:
    errors: list[str] = []
    for asset in ICONS:
        validate_png(asset.icon_path, (1024, 1024), errors)
        validate_json(asset.icon_contents_path, icon_contents(asset), errors)
        validate_json(asset.preview_directory / "Contents.json", preview_contents(asset), errors)
        for scale, edge in ((1, 60), (2, 120), (3, 180)):
            validate_png(asset.preview_path(scale), (edge, edge), errors)
    validate_png(SOCIAL_PREVIEW, (1280, 640), errors)
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check",
        action="store_true",
        help="validate generated assets without modifying any files",
    )
    args = parser.parse_args()

    if not args.check:
        generate()
        print("Generated Taka app icons, preview images, and social preview.")

    errors = validate()
    if errors:
        for error in errors:
            print(f"error: {error}")
        return 1

    print("Validated 3 opaque 1024x1024 app icons, 9 preview images, and social preview.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
