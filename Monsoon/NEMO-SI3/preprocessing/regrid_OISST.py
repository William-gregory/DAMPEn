"""
Regrid daily OISST v2.1 to the eORCA1 grid for NEMO SST restoring (namsbc_ssr).

Uses the same preparation as the OM4 files (FORCING/OISST/prep_OISST.py: ice
concentration > 0.3 -> -1.8 degC, land filled with nearest ocean value) but
WITHOUT the year-1/year+1 padding: NEMO's fldread ignores the time axis and
assumes record n of a 'yearly' file is day n, so each file holds exactly the
365/366 days of its year.

Remapping: every OISST cell is assigned to its nearest eORCA1 T point and each
T point takes the area-weighted mean of its cells. With ~16 OISST cells per
eORCA1 cell this approximates first-order conservative regridding, and keeps
cells that are entirely ice-covered at exactly -1.8. T points that receive no
OISST cell take the value of the nearest OISST cell.

Usage: python regrid_OISST_eORCA1.py [first_year last_year]   (default 1982 2023)
"""
import os
import sys

import numpy as np
import xarray as xr
from scipy.sparse import csr_matrix
from scipy.spatial import cKDTree

sys.path.insert(0, '/data/users/william.gregory.ext/DAMPEn/FORCING/OISST')
from prep_OISST import prepare, TFREEZE

src = '/data/users/william.gregory.ext/DAMPEn/FORCING/OISST/raw'
dst = '/data/users/william.gregory.ext/DAMPEn/FORCING/OISST/4NEMO'
dom = xr.open_dataset('/data/users/william.gregory.ext/DAMPEn/Input_Data/NEMO-SI3/domain_cfg.nc').squeeze()

years = range(int(sys.argv[1]), int(sys.argv[2]) + 1) if len(sys.argv) == 3 else range(1982, 2025)
os.makedirs(dst, exist_ok=True)


def xyz(lon, lat):
    lon, lat = np.deg2rad(lon), np.deg2rad(lat)
    return np.stack([np.cos(lat)*np.cos(lon), np.cos(lat)*np.sin(lon), np.sin(lat)], -1)


def build_weights(lon_src, lat_src):
    """Sparse (n_dst, n_src) matrix whose rows are area weights summing to 1."""
    # OISST cell areas on the sphere (relative): dlon * (sin(lat_n) - sin(lat_s))
    dlat = np.abs(lat_src[1] - lat_src[0])
    area_1d = np.sin(np.deg2rad(lat_src + dlat/2)) - np.sin(np.deg2rad(lat_src - dlat/2))
    lon2d, lat2d = np.meshgrid(lon_src, lat_src)
    area_src = np.broadcast_to(area_1d[:, None], lon2d.shape).ravel()
    pts_src = xyz(lon2d.ravel(), lat2d.ravel())

    # every eORCA1 T point (land included, so filled land values don't pile into coastal cells)
    pts_dst = xyz(dom.glamt.values.ravel(), dom.gphit.values.ravel())
    n_dst, n_src = len(pts_dst), len(pts_src)

    # each OISST cell -> nearest eORCA1 T point
    _, dst_of_src = cKDTree(pts_dst).query(pts_src)
    rows, cols, vals = dst_of_src, np.arange(n_src), area_src

    # eORCA1 T points with no OISST cell -> nearest OISST cell
    empty = np.flatnonzero(np.bincount(dst_of_src, minlength=n_dst) == 0)
    if empty.size:
        _, src_of_empty = cKDTree(pts_src).query(pts_dst[empty])
        rows = np.concatenate([rows, empty])
        cols = np.concatenate([cols, src_of_empty])
        vals = np.concatenate([vals, np.ones(empty.size)])
    print(f'{empty.size} eORCA1 points filled from nearest OISST cell')

    W = csr_matrix((vals, (rows, cols)), shape=(n_dst, n_src))
    rowsum = np.asarray(W.sum(axis=1)).ravel()
    W = csr_matrix((W.data / np.repeat(rowsum, np.diff(W.indptr)), W.indices, W.indptr), shape=W.shape)
    return W


W = None
ny, nx = dom.glamt.shape

for year in years:
    out = f'{dst}/sst_oidaily_v2_icec30_eORCA1_{year}.nc'
    if os.path.exists(out):
        print(f'Exists, skipping: {out}')
        continue

    time, lat, lon, sst = prepare(src, year, pad=False)

    ndays = 366 if (year % 4 == 0 and year % 100 != 0) or year % 400 == 0 else 365
    if len(time) != ndays:
        raise RuntimeError(f'{year}: {len(time)} records, expected {ndays}')

    if W is None:
        W = build_weights(lon, lat)

    nt = sst.shape[0]
    sst_dst = (W @ sst.reshape(nt, -1).T.astype('f8')).T.reshape(nt, ny, nx).astype('f4')

    ds = xr.Dataset(
        {'sst': (('time_counter', 'y', 'x'), sst_dst,
                 {'long_name': 'OISST v2.1 daily SST, ice>30% set to -1.8, land filled',
                  'units': 'degC'}),
         'nav_lon': (('y', 'x'), dom.nav_lon.values),
         'nav_lat': (('y', 'x'), dom.nav_lat.values)},
        coords={'time_counter': ('time_counter', time,
                                 {'units': 'days since 1901-01-01 00:00:00',
                                  'calendar': 'gregorian'})},
    )
    encoding = {v: {'_FillValue': None} for v in ['sst', 'nav_lon', 'nav_lat', 'time_counter']}
    ds.to_netcdf(out + '.tmp', unlimited_dims=['time_counter'], encoding=encoding)
    os.replace(out + '.tmp', out)

    print(f'{year}: {nt} records, range {sst_dst.min():.2f} to {sst_dst.max():.2f} degC, '
          f'{int((np.abs(sst_dst - TFREEZE) < 1e-4).sum())} points at {TFREEZE} degC -> {out}')