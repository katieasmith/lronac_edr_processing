# Usage: python view_tif.py /path/to/GeoTiff

import sys
import numpy as np
import rasterio
import matplotlib
matplotlib.use("Agg")  # no display needed
import matplotlib.pyplot as plt

with rasterio.open(sys.argv[1]) as src:
    s = max(1, max(src.width, src.height) / 4000)  # downsample to ~4000 px on the long side
    img = src.read(1, masked=True,
                   out_shape=(int(src.height / s), int(src.width / s)))
    print(src.crs, src.res, src.bounds, f"{src.count} band(s), {src.width}x{src.height} px")

lo, hi = np.percentile(img.compressed(), [1, 99])
img = np.ma.masked_array(img.filled(lo), img.mask)  # avoids overflow warning from NULL fill
out = sys.argv[1].rsplit(".", 1)[0] + ".png"

plt.imshow(img, cmap="gray", vmin=lo, vmax=hi)
plt.colorbar()
plt.savefig(out, dpi=150, bbox_inches="tight")
print("saved", out)