"""Converts Real-ESRGAN realesr-general-x4v3 (BSD-3-Clause, small VGG-style x4 model) to a Core ML mlpackage.

Fixed 160x160 RGB input -> 640x640 RGB output (image in / image out). The app tiles with overlap.
Usage: python convert_model.py realesr-general-x4v3.pth GridSplit/Models/RealESRGAN.mlpackage
"""
import sys
import torch
import torch.nn as nn
import torch.nn.functional as F
import coremltools as ct

TILE = 160


class SRVGGNetCompact(nn.Module):
    def __init__(self, num_in_ch=3, num_out_ch=3, num_feat=64, num_conv=32, upscale=4):
        super().__init__()
        self.upscale = upscale
        body = [nn.Conv2d(num_in_ch, num_feat, 3, 1, 1), nn.PReLU(num_parameters=num_feat)]
        for _ in range(num_conv):
            body += [nn.Conv2d(num_feat, num_feat, 3, 1, 1), nn.PReLU(num_parameters=num_feat)]
        body.append(nn.Conv2d(num_feat, num_out_ch * upscale * upscale, 3, 1, 1))
        self.body = nn.ModuleList(body)
        self.up = nn.PixelShuffle(upscale)

    def forward(self, x):
        out = x
        for layer in self.body:
            out = layer(out)
        out = self.up(out)
        base = F.interpolate(x, scale_factor=self.upscale, mode="nearest")
        return out + base


class Wrapped(nn.Module):
    """Image input is scaled to 0..1 by Core ML; output is returned as 0..255 for an image output."""

    def __init__(self, net):
        super().__init__()
        self.net = net

    def forward(self, x):
        return torch.clamp(self.net(x), 0.0, 1.0) * 255.0


def main(pth, out):
    sd = torch.load(pth, map_location="cpu")
    sd = sd.get("params", sd)
    n_conv = len([k for k in sd if k.endswith(".weight") and sd[k].ndim == 4]) - 2
    net = SRVGGNetCompact(num_conv=n_conv)
    net.load_state_dict(sd, strict=True)
    net.eval()
    model = Wrapped(net).eval()
    example = torch.rand(1, 3, TILE, TILE)
    traced = torch.jit.trace(model, example)
    ml = ct.convert(
        traced,
        inputs=[ct.ImageType(name="input", shape=(1, 3, TILE, TILE), scale=1.0 / 255.0, color_layout=ct.colorlayout.RGB)],
        outputs=[ct.ImageType(name="output", color_layout=ct.colorlayout.RGB)],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS16,
        compute_precision=ct.precision.FLOAT16,
    )
    ml.short_description = "Real-ESRGAN realesr-general-x4v3 (BSD-3-Clause) 4x upscaler, 160px tile"
    ml.save(out)
    print("saved", out, "num_conv", n_conv)
    verify(ml, model)


def verify(ml, model):
    """On macOS, run the converted model and compare it with PyTorch. A bad conversion fails the step, so the app
    ships without it (and uses the Lanczos fallback) instead of shipping a broken upscaler."""
    if sys.platform != "darwin":
        return
    import numpy as np
    from PIL import Image
    rng = np.random.RandomState(1)
    base = np.clip(np.linspace(0, 255, TILE)[None, :, None] * np.ones((TILE, 1, 3)) + rng.normal(0, 8, (TILE, TILE, 3)), 0, 255).astype(np.uint8)
    img = Image.fromarray(base)
    out = ml.predict({"input": img})["output"]
    got = np.asarray(out.convert("RGB"), dtype=np.float32)
    x = torch.from_numpy(base.astype(np.float32) / 255.0).permute(2, 0, 1)[None]
    with torch.no_grad():
        want = model(x)[0].permute(1, 2, 0).numpy()
    assert got.shape == want.shape, (got.shape, want.shape)
    diff = float(np.abs(got - want).mean())
    print("verify: mean abs difference vs PyTorch (0-255 scale):", diff)
    assert diff < 3.0, "Core ML output does not match PyTorch"
    if sys.platform == "darwin":
        # Prove the converted model really runs and matches PyTorch before it is allowed into the app.
        import numpy as np
        from PIL import Image
        rng = np.random.RandomState(1)
        base = rng.rand(TILE // 8, TILE // 8, 3)
        arr = (np.asarray(Image.fromarray((base * 255).astype("uint8")).resize((TILE, TILE), Image.BICUBIC)))
        pred = ml.predict({"input": Image.fromarray(arr)})["output"]
        got = np.asarray(pred.convert("RGB")).astype("float32")
        with torch.no_grad():
            ref = model(torch.from_numpy(arr.astype("float32") / 255.0).permute(2, 0, 1)[None])[0].permute(1, 2, 0).numpy()
        diff = float(np.abs(got - ref).mean())
        print("coreml vs torch mean abs diff (0-255):", diff, "output size", got.shape)
        if got.shape[:2] != (TILE * 4, TILE * 4) or diff > 6.0:
            raise SystemExit("Core ML model verification failed")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
