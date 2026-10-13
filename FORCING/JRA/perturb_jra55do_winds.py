#!/usr/bin/env python
"""
Perturbed JRA55-do 10 m wind forcing following Mathiot et al. (2012),
"Better constraints on the sea-ice state using global sea-ice data
assimilation", GMD 5, 1501-1515, Sect. 3.2.1.

Method (paper notation)
-----------------------
1. Sample the wind field every `interval` (=11) days starting on 6 January of
   the first year, over the whole record, so the m samples can be treated as
   independent.  Arrange them as rows of Y (m x n), n = nlat * nlon.
2. Subtract the time mean:  X = Y - mean(Y)                  (anomalies)
3. QR-decompose X = Q R_p  so that  Sigma = (1/m) X^T X = (1/m) R_p^T R_p   (Eq. 5)
4. For each ensemble member and each day draw z ~ N(0, I_m) and form
       P   = sqrt(1/m) R_p^T z                                (Eq. 6)
       x_p = x_o + alpha * P,  alpha = 0.5
   Separate R_p for the zonal (uas) and meridional (vas) components, but the
   SAME z for both, so u and v perturbations are consistent.
   No temporal correlation between perturbations (a fresh z every day).

Adaptation to 3-hourly JRA55-do
-------------------------------
The paper used daily NCEP forcing. Here, by default:
  * each sample is the daily mean of the 8 three-hourly records on that day
    (--sample-stat snapshot uses the first record of the day instead), and
  * one z is drawn per calendar day and added to all 8 records of that day
    (--freq record draws a fresh z for every 3-hourly record instead; note
    the model will smooth 3-hourly white noise much more strongly).

Random numbers are seeded from (seed, member, date), so any year/member can be
regenerated independently and in any order (e.g. as a Slurm/PBS job array),
and u and v always get the same z.

Usage
-----
  # Stage 1: build covariance factors R_p for uas and vas (run once)
  python perturb_jra55do_winds.py build \
      --data-dir /path/to/JRA55do --stats-dir ./wind_cov

  # Stage 2: write perturbed files for members 1-25, years 2005-2007
  python perturb_jra55do_winds.py perturb \
      --data-dir /path/to/JRA55do --stats-dir ./wind_cov \
      --out-dir ./perturbed --members 1-25 --years 2005-2007

Output files keep their original names, under <out-dir>/memNNN/.

Memory: X for one component is m x n float32. For the full JRA55-do record
(1958-2023, m ~ 2200) on the 640 x 320 grid that is ~1.8 GB, and the QR
needs roughly twice that. The perturb step holds two copies of one 3-hourly
year of one variable (~5 GB) plus a memory-mapped R_p.

The perturb step loops year -> variable -> member, so each source file is read
once for all members. Parallelise it as a job array over years
(e.g. --years $YEAR --members 1-30); existing outputs are skipped, so a job
that hits its walltime can simply be resubmitted.
"""
import argparse
import glob
import json
import os
import re
from collections import defaultdict

import numpy as np

FNAME_RE = re.compile(r"_(\d{4})\d{8}-(\d{4})\d{8}\.nc$")


# ----------------------------------------------------------------------------
# Core maths (numpy only)
# ----------------------------------------------------------------------------
def covariance_factor(Y):
    """Return R_p (m x n) with (1/m) R_p^T R_p = covariance of the rows of Y.

    Y : (m, n) array of samples (rows).  Eq. (5) of Mathiot et al. (2012).
    """
    X = Y - Y.mean(axis=0, keepdims=True)
    # Reduced QR of X (m x n, m < n): R_p is m x n, upper trapezoidal.
    return np.linalg.qr(X, mode="r")


def draw_z(seed, member, keys, m, stream=0):
    """Z (m x len(keys)) of N(0,1) draws, one column per day/record key.

    Seeded deterministically from (seed, member, stream, key) so the same
    key always gives the same z (shared between uas and vas).
    """
    Z = np.empty((m, len(keys)), dtype=np.float32)
    for j, key in enumerate(keys):
        rng = np.random.default_rng([seed, member, stream, int(key)])
        Z[:, j] = rng.standard_normal(m)
    return Z


def perturbations(R, Z):
    """P = sqrt(1/m) R_p^T z for each column of Z.  Eq. (6). Returns (n, k)."""
    m = R.shape[0]
    return (R.T @ Z) * np.float32(np.sqrt(1.0 / m))


# ----------------------------------------------------------------------------
# I/O helpers
# ----------------------------------------------------------------------------
def find_files(data_dir, var):
    """{year: path} for files like <var>_input4MIPs_..._YYYY0101000-YYYY12312100.nc"""
    out = {}
    for f in sorted(glob.glob(os.path.join(data_dir+'/'+var, f"{var}_*.nc"))):
        m = FNAME_RE.search(os.path.basename(f))
        if m:
            out[int(m.group(1))] = f
    if not out:
        raise FileNotFoundError(f"No {var} files found in {data_dir}")
    return out


def parse_range(s):
    """'1958-2023' -> [1958..2023];  '3' -> [3];  '1,4,7' -> [1,4,7]"""
    vals = []
    for part in s.split(","):
        if "-" in part:
            a, b = part.split("-")
            vals.extend(range(int(a), int(b) + 1))
        else:
            vals.append(int(part))
    return vals


def day_keys(time):
    """Integer key YYYYDDD (year*1000 + day-of-year) for each time stamp.

    Works for both numpy datetime64 and cftime time axes, so any calendar."""
    return (np.asarray(time.dt.year.values) * 1000
            + np.asarray(time.dt.dayofyear.values))


def spatial_dims(da):
    if da.dims[0] != "time":
        raise ValueError(f"Expected time as first dimension, got {da.dims}")
    return da.dims[1:]


# ----------------------------------------------------------------------------
# Stage 1: build R_p
# ----------------------------------------------------------------------------
def sample_keys(files_by_year, start_doy, interval):
    """Every `interval`-th day starting on day `start_doy` of the first year,
    continuing across year boundaries (calendar taken from the files)."""
    import xarray as xr

    years = sorted(files_by_year)
    all_days = []
    for y in years:
        with xr.open_dataset(files_by_year[y]) as ds:
            all_days.append(np.unique(day_keys(ds["time"])))
    all_days = np.concatenate(all_days)
    i0 = np.searchsorted(all_days, years[0] * 1000 + start_doy)
    return all_days[i0::interval]


def load_samples(files_by_year, var, keys, stat):
    import xarray as xr

    by_year = defaultdict(list)
    for k in keys:
        by_year[int(k) // 1000].append(int(k))

    rows, shape, dims = [], None, None
    for y in sorted(by_year):
        with xr.open_dataset(files_by_year[y]) as ds:
            da = ds[var]
            dims = spatial_dims(da)
            k_all = day_keys(ds["time"])
            for key in by_year[y]:
                idx = np.nonzero(k_all == key)[0]
                if stat == "snapshot":
                    idx = idx[:1]
                field = da.isel(time=idx).values.astype(np.float64).mean(axis=0)
                if not np.all(np.isfinite(field)):
                    raise ValueError(f"Non-finite values in {var} on day {key}")
                shape = field.shape
                rows.append(field.ravel().astype(np.float32))
        print(f"  {var} {y}: {len(by_year[y])} samples", flush=True)
    return np.stack(rows), shape, dims


def cmd_build(a):
    os.makedirs(a.stats_dir, exist_ok=True)
    files = {v: find_files(a.data_dir, v) for v in a.vars}
    years = sorted(set.intersection(*(set(f) for f in files.values())))
    if a.years:
        years = [y for y in years if y in set(parse_range(a.years))]
    files = {v: {y: f[y] for y in years} for v, f in files.items()}

    keys = sample_keys(files[a.vars[0]], a.start_doy, a.interval)
    m = len(keys)
    print(f"{m} samples every {a.interval} days, {years[0]}-{years[-1]}")

    meta = dict(vars=a.vars, m=m, interval=a.interval, start_doy=a.start_doy,
                sample_stat=a.sample_stat, years=[years[0], years[-1]],
                sample_keys=[int(k) for k in keys])
    for v in a.vars:
        Y, shape, dims = load_samples(files[v], v, keys, a.sample_stat)
        print(f"QR of {v}: X is {Y.shape[0]} x {Y.shape[1]}", flush=True)
        R = covariance_factor(Y).astype(np.float32)
        del Y
        np.save(os.path.join(a.stats_dir, f"Rp_{v}.npy"), R)
        meta["shape"], meta["dims"] = list(shape), list(dims)
        # diagnostic: domain-mean std dev implied by R_p
        std = np.sqrt((R.astype(np.float64) ** 2).sum(axis=0) / m)
        print(f"  {v}: mean sample std = {std.mean():.3f}, max = {std.max():.3f}")
    with open(os.path.join(a.stats_dir, "meta.json"), "w") as f:
        json.dump(meta, f, indent=1)
    print(f"Saved R_p and meta.json to {a.stats_dir}")


# ----------------------------------------------------------------------------
# Stage 2: write perturbed forcing
# ----------------------------------------------------------------------------
def cmd_perturb(a):
    import xarray as xr

    with open(os.path.join(a.stats_dir, "meta.json")) as f:
        meta = json.load(f)
    vars_, m, shape = meta["vars"], meta["m"], tuple(meta["shape"])
    R = {v: np.load(os.path.join(a.stats_dir, f"Rp_{v}.npy"), mmap_mode="r")
         for v in vars_}
    files = {v: find_files(a.data_dir, v) for v in vars_}
    years = parse_range(a.years) if a.years else sorted(files[vars_[0]])
    members = parse_range(a.members)
    stream = 0 if a.freq == "day" else 1

    def out_path(mem, src):
        return os.path.join(a.out_dir, f"mem{mem:03d}", os.path.basename(src))

    # Loop order year -> variable -> member: each source file is read once and
    # reused for every member.  Results only depend on (seed, member, date),
    # so the loop order does not change the output.
    for y in years:
        # keys (one per day, or one per 3-hourly record) from the first var
        with xr.open_dataset(files[vars_[0]][y]) as ds:
            dk = day_keys(ds["time"])
        if a.freq == "day":
            keys, inv = np.unique(dk, return_inverse=True)
        else:
            keys = y * 100000 + np.arange(dk.size)       # record index
            inv = np.arange(dk.size)
        rec_idx = [np.nonzero(inv == j)[0] for j in range(len(keys))]
        Z = {mem: draw_z(a.seed, mem, keys, m, stream)  # same z for u and v
             for mem in members}

        for v in vars_:
            src = files[v][y]
            todo = [mem for mem in members
                    if a.overwrite or not os.path.exists(out_path(mem, src))]
            if not todo:
                print(f"{y} {v}: all members exist, skipping", flush=True)
                continue
            with xr.open_dataset(src) as ds:
                ds = ds.load()
            if not np.array_equal(day_keys(ds["time"]), dk):
                raise ValueError(f"time axis of {src} differs from {vars_[0]}")
            base = ds[v].values.copy()
            if base.shape[1:] != shape:
                raise ValueError(f"grid {base.shape[1:]} != stats grid {shape}")
            ds.attrs["perturbation_method"] = (
                "Mathiot et al. (2012) GMD 5:1501, Sect. 3.2.1: x_p = x_o + "
                "alpha*sqrt(1/m)*R_p^T z, z~N(0,I), same z for uas and vas")
            ds.attrs["perturbation_alpha"] = a.alpha
            ds.attrs["perturbation_seed"] = a.seed
            ds.attrs["perturbation_frequency"] = a.freq
            ds.attrs["perturbation_samples_m"] = m

            for mem in todo:
                P = perturbations(R[v], Z[mem])          # (n, nkeys)
                arr = base.copy()
                for j, idx in enumerate(rec_idx):
                    arr[idx] += (a.alpha * P[:, j]).reshape(shape).astype(arr.dtype)
                ds[v].values = arr
                ds.attrs["perturbation_member"] = mem
                out = out_path(mem, src)
                os.makedirs(os.path.dirname(out), exist_ok=True)
                tmp = out + ".tmp"
                ds.to_netcdf(tmp)
                os.replace(tmp, out)     # never leave a half-written file
                print(f"mem{mem:03d} {y} {v} -> {out}", flush=True)


# ----------------------------------------------------------------------------
def main():
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)

    b = sub.add_parser("build", help="sample winds and compute R_p for each component")
    b.add_argument("--data-dir", required=True)
    b.add_argument("--stats-dir", required=True)
    b.add_argument("--vars", nargs=2, default=["uas", "vas"])
    b.add_argument("--years", help="e.g. 1958-2023 (default: all files found)")
    b.add_argument("--start-doy", type=int, default=6, help="first sample day (6 = 6 Jan)")
    b.add_argument("--interval", type=int, default=11, help="days between samples")
    b.add_argument("--sample-stat", choices=["daymean", "snapshot"], default="daymean")
    b.set_defaults(func=cmd_build)

    q = sub.add_parser("perturb", help="write perturbed forcing files")
    q.add_argument("--data-dir", required=True)
    q.add_argument("--stats-dir", required=True)
    q.add_argument("--out-dir", required=True)
    q.add_argument("--members", default="1-25", help="e.g. 1-25, or a single member")
    q.add_argument("--years", help="e.g. 2005-2007 (default: all files found)")
    q.add_argument("--alpha", type=float, default=0.5)
    q.add_argument("--seed", type=int, default=2012)
    q.add_argument("--freq", choices=["day", "record"], default="day",
                   help="new z each day (default) or each 3-hourly record")
    q.add_argument("--overwrite", action="store_true",
                   help="rewrite outputs that already exist (default: skip them)")
    q.set_defaults(func=cmd_perturb)

    a = p.parse_args()
    a.func(a)


if __name__ == "__main__":
    main()