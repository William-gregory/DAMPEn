import glob, os
import numpy as np
import xarray as xr
from scipy.spatial import cKDTree

dom = xr.open_dataset('/data/users/william.gregory.ext/DAMPEn/Input_Data/NEMO-SI3/domain_cfg.nc').squeeze()
ost = xr.open_dataset('/data/users/william.gregory.ext/OM4_1deg_JRA55_spinup/history/ocean.static.nc')   # areacello is in m2

def xyz(lon, lat):
    lon, lat = np.deg2rad(lon), np.deg2rad(lat)
    return np.stack([np.cos(lat)*np.cos(lon), np.cos(lat)*np.sin(lon), np.sin(lat)], -1)

# eORCA1 surface wet points and areas
wet = dom.top_level.values > 0
area_dst = (dom.e1t * dom.e2t).values
ny, nx = wet.shape
wet_idx = np.flatnonzero(wet)
tree = cKDTree(xyz(dom.glamt.values[wet], dom.gphit.values[wet]))

# OM4 source cells -> nearest eORCA1 wet point (computed once)
lon_src, lat_src = ost.geolon.values, ost.geolat.values
area_src = np.nan_to_num(ost.areacello.values)
_, nn = tree.query(xyz(lon_src.ravel(), lat_src.ravel()))
dst_flat = wet_idx[nn]

def remap(flux):                       # flux: (ny_src, nx_src), kg m-2 s-1
    mass = np.nan_to_num(flux).ravel() * area_src.ravel()        # kg/s
    out = np.bincount(dst_flat, weights=mass, minlength=ny*nx).reshape(ny, nx)
    return out / area_dst

variables = ['friver','licalvf']
for var in variables:
    outdir = '/data/users/william.gregory.ext/DAMPEn/FORCING/JRA/'+var+'_eORCA/'
    for f in sorted(glob.glob(f'/data/users/william.gregory.ext/DAMPEn/FORCING/JRA/padded/{var}/*.nc')):
        ds = xr.open_dataset(f).drop_isel(time=[0,-1]) #drop time padding, NEMO does not expect this.
        src = ds[var].values
        assert src.shape[1:] == lon_src.shape
        dst = np.stack([remap(src[t]) for t in range(src.shape[0])])

        # conservation check (kg/s)
        print(os.path.basename(f),
            np.nansum(np.nan_to_num(src[0]) * area_src), np.sum(dst[0] * area_dst))

        out = xr.Dataset(
            {var: (('Time', 'y', 'x'), dst.astype('f4'), ds[var].attrs),
            'nav_lon': (('y', 'x'), dom.nav_lon.values),
            'nav_lat': (('y', 'x'), dom.nav_lat.values)},
            coords={'Time': ds.Time})
        out.to_netcdf(outdir + os.path.basename(f), unlimited_dims=['Time'])
