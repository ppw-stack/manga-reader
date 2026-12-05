#!/usr/bin/env python3
"""
Convert MangaJaNai V1, IllustrationJaNai V3 (FDAT/DAT2/HAT), and Waifu2x (Swin-UNet/CUNet)
PyTorch weights into FP16 Core ML (.mlpackage.zip) packages for iOS / Apple Neural Engine,
with automated PyTorch vs Core ML numerical verification and Hugging Face Hub upload.

Upstream model sources & licenses (weights are NOT covered by this repo's Apache-2.0 license;
see THIRD_PARTY_NOTICES.md for full details):
- MangaJaNai V1:
    Source:  https://github.com/the-database/MangaJaNai
    License: CC BY-NC 4.0 (Non-Commercial; commercial use prohibited)
- IllustrationJaNai V3:
    Source:  https://openmodeldb.info/models/4x-IllustrationJaNai-V1-ESRGAN
             (confirm V3-detail variant terms with upstream author before redistribution)
    License: CC BY-NC-SA 4.0 (Non-Commercial ShareAlike; commercial use prohibited)
- Waifu2x (Swin-UNet / CUNet via nunif):
    Source:  https://github.com/nagadomi/nunif
    License: MIT
- Converted Core ML distribution repo (runtime download by iOS client):
    https://huggingface.co/22ppw/manga-reader-coreml-models
"""

import argparse
import hashlib
import json
import shutil
import sys
import time
import traceback
import zipfile
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
import torch.nn.functional as F


ROOT = Path(__file__).resolve().parent.parent
WORK_DIR = ROOT / "dist-coreml-models"
EXTRACTED_DIR = WORK_DIR / "extracted"
OUT_DIR = WORK_DIR / "out"
NUNIF_DIR = WORK_DIR / "nunif"
SPANDREL_FDAT_DIR = WORK_DIR / "spandrel_fdat"

# Patch F.pad so negative padding (used by Waifu2x CUNet for cropping) becomes slice ops supported by Core ML MIL.
_ORIG_F_PAD = F.pad


def _coreml_safe_pad(input, pad, mode="constant", value=None):
    if any(p < 0 for p in pad):
        # Convert 2D spatial negative pad (left, right, top, bottom) into slicing
        if len(pad) == 4 and input.ndim == 4:
            left, right, top, bottom = pad
            x = input
            pos_pad = (max(0, left), max(0, right), max(0, top), max(0, bottom))
            if any(p > 0 for p in pos_pad):
                x = _ORIG_F_PAD(x, pos_pad, mode=mode, value=value)
            h_start = -top if top < 0 else 0
            h_end = x.shape[2] + bottom if bottom < 0 else x.shape[2]
            w_start = -left if left < 0 else 0
            w_end = x.shape[3] + right if right < 0 else x.shape[3]
            return x[:, :, h_start:h_end, w_start:w_end]
    return _ORIG_F_PAD(input, pad, mode=mode, value=value)


F.pad = _coreml_safe_pad


def patch_spandrel_fdat():
    """Register FDAT architecture into spandrel if not natively bundled."""
    import spandrel
    from spandrel import MAIN_REGISTRY, ArchSupport

    if any(a.architecture.id == "FDAT" for a in MAIN_REGISTRY):
        return

    fdat_pkg = SPANDREL_FDAT_DIR / "architectures" / "FDAT"
    if not fdat_pkg.exists():
        return

    spandrel_arch_dir = Path(spandrel.__file__).resolve().parent / "architectures" / "FDAT"
    if not spandrel_arch_dir.exists():
        shutil.copytree(fdat_pkg, spandrel_arch_dir)

    from spandrel.architectures.FDAT import FDATArch

    MAIN_REGISTRY.add(ArchSupport.from_architecture(FDATArch()))
    print("[info] Registered FDATArch into spandrel MAIN_REGISTRY")


class ClampedWrapper(torch.nn.Module):
    def __init__(self, inner: torch.nn.Module):
        super().__init__()
        self.inner = inner

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        out = self.inner(x)
        return torch.clamp(out, 0.0, 1.0)


class Waifu2xPaddedWrapper(torch.nn.Module):
    """Reflect-pad input by model.i2i_offset so output has exact (scale*H, scale*W) dimensions."""

    def __init__(self, inner: torch.nn.Module, pad: int):
        super().__init__()
        self.inner = inner
        self.pad = int(pad)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        if self.pad > 0:
            x = _ORIG_F_PAD(x, (self.pad, self.pad, self.pad, self.pad), mode="reflect")
        out = self.inner(x)
        return torch.clamp(out, 0.0, 1.0)


def load_spandrel_model(weight_path: Path) -> torch.nn.Module:
    patch_spandrel_fdat()
    from spandrel import ModelLoader

    desc = ModelLoader(device=torch.device("cpu")).load_from_file(str(weight_path))
    model = desc.model.float().eval()
    for p in model.parameters():
        p.requires_grad_(False)
    return ClampedWrapper(model).eval()


def load_nunif_waifu2x_model(weight_path: Path) -> torch.nn.Module:
    if str(NUNIF_DIR) not in sys.path:
        sys.path.insert(0, str(NUNIF_DIR))
    from nunif.models import load_model
    import waifu2x.models  # noqa: F401

    model, _ = load_model(str(weight_path), device_ids=[-1])
    model = model.float().eval()
    for p in model.parameters():
        p.requires_grad_(False)

    # Determine required input pad so output matches exact input_size * scale
    offset = int(getattr(model, "i2i_offset", 0))
    scale = int(getattr(model, "i2i_scale", 2))
    in_pad = offset // scale if (scale > 0 and offset > 0) else 0
    print(f"[nunif] i2i_offset={offset}, i2i_scale={scale}, input_reflect_pad={in_pad}")
    return Waifu2xPaddedWrapper(model, pad=in_pad).eval()


def zip_mlpackage(mlpackage_dir: Path, zip_path: Path) -> int:
    if zip_path.exists():
        zip_path.unlink()
    parent = mlpackage_dir.parent
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for file_path in sorted(mlpackage_dir.rglob("*")):
            if file_path.is_file():
                zf.write(file_path, arcname=file_path.relative_to(parent))
    return zip_path.stat().st_size


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def convert_one(spec: dict) -> dict:
    model_id = spec["id"]
    loader = spec["loader"]
    weight_path = Path(spec["weight"])
    tile_size = int(spec["tile_size"])
    print(f"\n==================== {model_id} ====================")
    print(f"Weight: {weight_path.name} | Loader: {loader} | Tile: {tile_size}x{tile_size}")

    t0 = time.time()
    if not weight_path.exists():
        raise FileNotFoundError(f"Missing weight file: {weight_path}")

    if loader == "spandrel":
        model = load_spandrel_model(weight_path)
    elif loader == "nunif":
        model = load_nunif_waifu2x_model(weight_path)
    else:
        raise ValueError(f"Unknown loader: {loader}")

    rng = np.random.default_rng(42)
    test_np = rng.uniform(0.1, 0.9, size=(1, 3, tile_size, tile_size)).astype(np.float32)
    test_tensor = torch.from_numpy(test_np)

    with torch.no_grad():
        pt_out = model(test_tensor).numpy()
    print(f"[pt] output shape={pt_out.shape}, min={pt_out.min():.4f}, max={pt_out.max():.4f}, mean={pt_out.mean():.4f}")

    with torch.no_grad():
        traced = torch.jit.trace(model, test_tensor, strict=False)
        traced = torch.jit.freeze(traced)

    mlmodel = ct.convert(
        traced,
        convert_to="mlprogram",
        inputs=[ct.TensorType(name="input", shape=(1, 3, tile_size, tile_size), dtype=np.float32)],
        outputs=[ct.TensorType(name="output", dtype=np.float32)],
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS17,
    )

    mlpackage_path = OUT_DIR / f"{model_id}.mlpackage"
    if mlpackage_path.exists():
        shutil.rmtree(mlpackage_path)
    mlmodel.save(str(mlpackage_path))

    loaded_cm = ct.models.MLModel(str(mlpackage_path), compute_units=ct.ComputeUnit.CPU_ONLY)
    cm_pred = loaded_cm.predict({"input": test_np})
    cm_out = np.asarray(cm_pred["output"], dtype=np.float32)

    if not np.isfinite(cm_out).all():
        raise RuntimeError("Core ML output contains NaN/Inf!")
    if cm_out.max() <= 0.05:
        raise RuntimeError(f"Core ML output is near-black (max={cm_out.max():.4f})")

    mae = float(np.mean(np.abs(cm_out - pt_out)))
    print(f"[coreml] output shape={cm_out.shape}, min={cm_out.min():.4f}, max={cm_out.max():.4f}, MAE vs PT={mae:.5f}")
    if mae > 0.05:
        raise RuntimeError(f"Core ML vs PyTorch MAE too high: {mae:.5f}")

    zip_path = OUT_DIR / f"{model_id}.mlpackage.zip"
    zip_size = zip_mlpackage(mlpackage_path, zip_path)
    digest = sha256_file(zip_path)
    shutil.rmtree(mlpackage_path)

    elapsed = time.time() - t0
    out_h, out_w = int(cm_out.shape[2]), int(cm_out.shape[3])
    native_scale = max(1, round(out_h / tile_size))
    print(f"[OK] {zip_path.name} ({zip_size / 1_048_576:.2f} MB, scale={native_scale}x, {elapsed:.1f}s)")

    return {
        "id": model_id,
        "fileName": zip_path.name,
        "sizeBytes": zip_size,
        "sha256": digest,
        "inputShape": [1, 3, tile_size, tile_size],
        "outputShape": [1, 3, out_h, out_w],
        "nativeScale": native_scale,
        "maeVsPyTorch": round(mae, 6),
        "elapsedSec": round(elapsed, 1),
        "status": "ok",
    }


MODEL_SPECS = [
    {
        "id": "MangaJaNai-V1-2x-1600p",
        "loader": "spandrel",
        "weight": EXTRACTED_DIR / "2x_MangaJaNai_1600p_V1_ESRGAN_90k.pth",
        "tile_size": 192,
    },
    {
        "id": "MangaJaNai-V1-2x-1400p",
        "loader": "spandrel",
        "weight": EXTRACTED_DIR / "2x_MangaJaNai_1400p_V1_ESRGAN_70k.pth",
        "tile_size": 192,
    },
    {
        "id": "IllustrationJaNai-V3-2x-FDAT-M",
        "loader": "spandrel",
        "weight": EXTRACTED_DIR / "2x_IllustrationJaNai_V3detail_FDAT_M_unshuffle_40k_fp16.safetensors",
        "tile_size": 128,
    },
    {
        "id": "Waifu2x-SwinUNet-ArtScan-4x",
        "loader": "nunif",
        "weight": EXTRACTED_DIR / "pretrained_models/swin_unet/art_scan/noise1_scale4x.pth",
        # swin_unet requires (tile + 2*pad - 16) divisible by 48; for 4x offset=16 -> in_pad=4, 192+8=200; test 144/192
        "tile_size": 192,
    },
    {
        "id": "Waifu2x-SwinUNet-Art-2x",
        "loader": "nunif",
        "weight": EXTRACTED_DIR / "pretrained_models/swin_unet/art/noise0_scale2x.pth",
        "tile_size": 192,
    },
    {
        "id": "Waifu2x-CUNet-Art-2x",
        "loader": "nunif",
        "weight": EXTRACTED_DIR / "pretrained_models/cunet/art/noise1_scale2x.pth",
        "tile_size": 128,
    },
    # 以下两款 4× 彩色超分模型为「实验性 / 仅离线验证」条目：
    # 受端侧显存占用与推理耗时限制，暂未纳入客户端 AIModelPreset.catalog
    # （MangaReader/Services/SuperResolution/ModelDownloadManager.swift 仅开放前 6 款生产预设：
    # 4 款黑白漫画 + 2 款彩色插画/条漫）。
    {
        "id": "IllustrationJaNai-V3-4x-DAT2",
        "loader": "spandrel",
        "weight": EXTRACTED_DIR / "4x_IllustrationJaNai_V3detail_DAT2_28k_bf16.safetensors",
        "tile_size": 128,
    },
    {
        "id": "IllustrationJaNai-V3-4x-HAT-L",
        "loader": "spandrel",
        "weight": EXTRACTED_DIR / "4x_IllustrationJaNai_V3detail_HAT_L_28k_bf16.safetensors",
        "tile_size": 128,
    },
]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--only", nargs="*", help="Only convert specific model IDs")
    parser.add_argument("--upload", type=str, default=None, help="Upload converted models to Hugging Face repo ID")
    args = parser.parse_args()

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    manifest_path = OUT_DIR / "manifest.json"
    existing = {}
    if manifest_path.exists():
        try:
            for item in json.loads(manifest_path.read_text()):
                existing[item["id"]] = item
        except Exception:
            pass

    selected = MODEL_SPECS
    if args.only:
        only_set = set(args.only)
        selected = [s for s in MODEL_SPECS if s["id"] in only_set]

    for spec in selected:
        try:
            res = convert_one(spec)
            existing[spec["id"]] = res
        except Exception as exc:
            print(f"[FAIL] {spec['id']}: {exc}")
            traceback.print_exc()
            existing[spec["id"]] = {
                "id": spec["id"],
                "status": "failed",
                "error": str(exc),
            }
        manifest_path.write_text(json.dumps(list(existing.values()), indent=2, ensure_ascii=False))

    print("\n=== SUMMARY ===")
    for item in existing.values():
        if item["status"] == "ok":
            print(f"  OK   {item['id']:35s} {item['sizeBytes']/1_048_576:6.2f} MB  scale={item['nativeScale']}x  MAE={item['maeVsPyTorch']}")
        else:
            print(f"  FAIL {item['id']:35s} {item.get('error', '')}")

    if args.upload:
        from huggingface_hub import HfApi

        api = HfApi()
        api.create_repo(repo_id=args.upload, repo_type="model", private=False, exist_ok=True)
        for item in existing.values():
            if item["status"] != "ok":
                continue
            zip_file = OUT_DIR / item["fileName"]
            if zip_file.exists():
                print(f"[upload] {zip_file.name} -> {args.upload}")
                api.upload_file(
                    path_or_fileobj=str(zip_file),
                    path_in_repo=zip_file.name,
                    repo_id=args.upload,
                    repo_type="model",
                )
        api.upload_file(
            path_or_fileobj=str(manifest_path),
            path_in_repo="manifest.json",
            repo_id=args.upload,
            repo_type="model",
        )
        print(f"[upload] Done! https://huggingface.co/{args.upload}")


if __name__ == "__main__":
    main()
