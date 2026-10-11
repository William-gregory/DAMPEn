import glob
import numpy as np
import xarray as xr

# River-mouth mask for NEMO (sn_cnf / rnfmsk) built from the remapped JRA55-do friver.
# 0.5 at every point where friver is ever non-zero (1958-2023), 0 elsewhere.
# NEMO uses rnfmsk as (1 - 2*rnfmsk) for SSS restoring and 2*rn_avt_rnf*rnfmsk for
# the extra mixing, so 0.5 is the conventional "full river mouth" value.

dom = xr.open_dataset('/data/users/william.gregory.ext/DAMPEn/Input_Data/NEMO-SI3/domain_cfg_closea.nc').squeeze()
wet = dom.top_level.values > 0

mouth = np.zeros(wet.shape, dtype=bool)
files = sorted(glob.glob('/data/users/william.gregory.ext/DAMPEn/FORCING/JRA/padded/friver_eORCA/*.nc'))
for f in files:
    with xr.open_dataset(f) as ds:
        mouth |= (np.nan_to_num(ds.friver.values) > 0).any(0)

print(len(files), 'files,', mouth.sum(), 'river-mouth points,', (mouth & ~wet).sum(), 'on land')

socoeff = np.where(mouth & wet, 0.5, 0.0).astype('f4')
out = xr.Dataset(
    {'socoeff': (('y', 'x'), socoeff,
                 {'long_name': 'river mouth coefficient from JRA55-do friver', 'units': '1'}),
     'nav_lon': (('y', 'x'), dom.nav_lon.values),
     'nav_lat': (('y', 'x'), dom.nav_lat.values)})
out.to_netcdf('/data/users/william.gregory.ext/DAMPEn/Input_Data/NEMO-SI3/eORCA1_socoeff_JRA55do.nc')
