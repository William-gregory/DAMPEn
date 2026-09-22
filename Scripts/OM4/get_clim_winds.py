import xarray as xr
import xesmf as xe

om4_grid = xr.open_dataset('/home/wg4031/DAMPEn/Data/ice.static.nc')
om4_grid = om4_grid.rename({"GEOLON": "lon", "GEOLAT": "lat"})

uas = ['/scratch/cimes/wg4031/DAMPEn/FORCING/JRA/raw/uas/uas_input4MIPs_atmosphericState_OMIP_MRI-JRA55-do-1-6-0_gr_'+str(year)+'01010000-'+str(year)+'12312100.nc' for year in range(1971,2001)]
vas = ['/scratch/cimes/wg4031/DAMPEn/FORCING/JRA/raw/vas/vas_input4MIPs_atmosphericState_OMIP_MRI-JRA55-do-1-6-0_gr_'+str(year)+'01010000-'+str(year)+'12312100.nc' for year in range(1971,2001)]
uas = xr.open_mfdataset(uas,concat_dim='time',combine='nested')
vas = xr.open_mfdataset(vas,concat_dim='time',combine='nested')
uas['speed'] = (uas['uas']**2 + vas['vas']**2)**0.5
uas = uas[['speed']]

regrid = xe.Regridder(uas, om4_grid, 'bilinear', periodic=True)
uas_regrid = regrid(uas).chunk({'time': -1, 'yT':16, 'xT':32})

clim_index = (uas_regrid.time.dt.dayofyear - 1) * 8 + (uas_regrid.time.dt.hour // 3)
uas_regrid = uas_regrid.groupby(clim_index).mean(dim="time").rename({"group": "time"})
uas_regrid["time"] = uas_regrid["time"].astype("float64")
uas_regrid = uas_regrid.chunk({'time':1, 'yT':-1, 'xT':-1})
uas_regrid.to_netcdf('/scratch/cimes/wg4031/DAMPEn/FORCING/JRA/raw/JRA55_3hr_climatology_windspeed_1971-2000_OM4grid.nc',encoding={'time': {'dtype': 'float64'}},unlimited_dims=['time'])