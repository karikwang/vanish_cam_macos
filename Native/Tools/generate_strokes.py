"""Regenerate the seeded random draws from goku_effect.py. Not needed at runtime."""
from pathlib import Path
import numpy as np

# 0.52 seconds at 60 ticks/s, max 1280/7.5 lines per tick.
draws = np.empty((32, 170, 4), dtype="<f8")
for tick in range(32):
    rng = np.random.default_rng(4099 + tick * 131)
    for stroke in draws[tick]:
        stroke[:] = (rng.normal(0.0, 0.42), rng.uniform(0.22, 0.78),
                     rng.random(), rng.random())
draws.tofile(Path(__file__).resolve().parents[1] / "Resources" / "teleport.bin")
