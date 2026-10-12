"""
Prepare one year of daily OISST v2.1 for regridding, following the GFDL
SPEAR/ECDA recipe (make_oiv21_year_icecorr30_latlon_fill):

  1. concatenate the last day of year-1, all of year, and the first day of
     year+1, so the model can time-interpolate across the year boundary
     (MOM6/FMS only; NEMO ignores the time axis and needs unpadded files,
     see prepare(..., pad=False))
  2. set SST to -1.8 degC wherever ice concentration > 0.3 (this is the value
     MOM6's SPEAR_ECDA_SST_RESTORE_TFREEZE looks for)
  3. fill land with the nearest ocean value, first along longitude then along
     latitude (equivalent to Ferret's i=@FNR,j=@FNR), so that conservative
     regridding near coasts is not contaminated by missing values
  4. centre the daily means at 12:00 and write time as days since 1901-01-01
     (julian and gregorian calendars agree from 1901-01-01 to 2100-02-28; 1900 is a leap year in julian only)

Usage: python prep_OISST.py <src_dir> <year> <outfile>
"""
import sys
import os
from datetime import date

import numpy as np
import xarray as xr

ICE_THRESHOLD = 0.3
TFREEZE = -1.8


def open_var(src, prefix, yr, var):
    return xr.open_dataset(os.path.join(src, f"{prefix}.day.mean.{yr}.nc"), decode_times=False)[var]


def concat_years(src, year, prefix, var, pad):
    """All of year, plus (if pad) the last day of year-1 and first day of year+1 when they exist."""
    parts = []
    if pad and os.path.exists(os.path.join(src, f"{prefix}.day.mean.{year-1}.nc")):
        parts.append(open_var(src, prefix, year - 1, var).isel(time=[-1]))
    parts.append(open_var(src, prefix, year, var))
    if pad and os.path.exists(os.path.join(src, f"{prefix}.day.mean.{year+1}.nc")):
        parts.append(open_var(src, prefix, year + 1, var).isel(time=[0]))
    return xr.concat(parts, dim="time")


def nearest_valid_index(valid, axis):
    """Index along `axis` of the nearest valid point (-1 if the line has none)."""
    v = np.moveaxis(valid, axis, -1)
    n = v.shape[-1]
    ar = np.broadcast_to(np.arange(n), v.shape)
    prev = np.maximum.accumulate(np.where(v, ar, -1), axis=-1)
    nxt = np.minimum.accumulate(np.where(v, ar, n)[..., ::-1], axis=-1)[..., ::-1]
    dprev = np.where(prev >= 0, ar - prev, n + 1)
    dnext = np.where(nxt < n, nxt - ar, n + 1)
    idx = np.where(dprev <= dnext, prev, nxt)
    idx = np.where((prev < 0) & (nxt >= n), -1, idx)
    return np.moveaxis(idx, -1, axis)


def fill_map(valid):
    """Flat source index for every (y, x) cell: itself if valid, otherwise its
    nearest valid neighbour along x, or failing that along y."""
    ny, nx = valid.shape
    flat = np.arange(ny * nx).reshape(ny, nx)
    jj, ii = np.meshgrid(np.arange(ny), np.arange(nx), indexing="ij")

    idx_x = nearest_valid_index(valid, axis=1)
    map1 = np.where(valid, flat, np.where(idx_x >= 0, jj * nx + idx_x, -1))
    valid1 = map1 >= 0

    idx_y = nearest_valid_index(valid1, axis=0)
    map2 = np.where(valid1, map1, np.where(idx_y >= 0, map1[np.maximum(idx_y, 0), ii], -1))
    if (map2 < 0).any():
        raise RuntimeError("land fill left unfilled points")
    return map2


def prepare(src, year, pad=True):
    """Return (time, lat, lon, sst) for one year: ice-thresholded, land-filled SST
    on the OISST 0.25 degree grid, time in days since 1901-01-01 centred on 12:00."""
    sst = concat_years(src, year, "sst", "sst", pad)
    icec = concat_years(src, year, "icec", "icec", pad)

    lat = sst["lat"].values
    lon = sst["lon"].values
    if lat[0] > lat[-1]:
        raise RuntimeError("expected latitudes ordered south to north")

    # time: convert to days since 1901-01-01 and centre daily means on 12:00
    units = sst["time"].attrs["units"]
    ref = date.fromisoformat(units.split("since")[1].strip()[:10])
    time = sst["time"].values.astype("f8") - (date(1901, 1, 1) - ref).days
    if np.all(time % 1 == 0):
        time = time + 0.5

    sst_v = sst.values.astype("f4")
    ice_v = np.nan_to_num(icec.values.astype("f4"), nan=0.0)
    if np.nanmax(ice_v) > 1.5:  # guard against concentration given in percent
        ice_v = ice_v / 100.0

    sst_v = np.where(ice_v > ICE_THRESHOLD, np.float32(TFREEZE), sst_v)

    valid = ~np.isnan(sst_v).any(axis=0)
    src_idx = fill_map(valid).ravel()
    nt, ny, nx = sst_v.shape
    sst_v = sst_v.reshape(nt, -1)[:, src_idx].reshape(nt, ny, nx)

    return time, lat, lon, sst_v


if __name__ == "__main__":
    src, year, outfile = sys.argv[1], int(sys.argv[2]), sys.argv[3]

    time, lat, lon, sst_v = prepare(src, year, pad=True)

    ds = xr.Dataset(
        {"sst": (("time", "lat", "lon"), sst_v,
                 {"long_name": "OISST v2.1 daily SST, ice>30% set to -1.8, land filled",
                  "units": "degC"})},
        coords={
            "time": ("time", time, {"units": "days since 1901-01-01 00:00:00",
                                    "calendar": "julian", "axis": "T",
                                    "cartesian_axis": "T"}),
            "lat": ("lat", lat, {"units": "degrees_north", "axis": "Y"}),
            "lon": ("lon", lon, {"units": "degrees_east", "axis": "X"}),
        },
    )
    encoding = {v: {"_FillValue": None} for v in ["sst", "time", "lat", "lon"]}
    ds.to_netcdf(outfile, unlimited_dims=["time"], encoding=encoding)

    print(f"{year}: {len(time)} records, {int((np.abs(sst_v - TFREEZE) < 1e-4).sum())} points at {TFREEZE} degC")