"""
create_initial_conditions_MOM6.py

Workflow for generating initial conditions for the MOM6 ocean general
circulation model by flood filling and interpolating the temperature
and salinity fields provided by World Ocean Atlas climate norms.

== Steps are as follows ==

1. Load World Ocean Atlas (WOA23) temperature and salinity data.
2. Compute or read flood fill indexes for NaN WOA23 land grid cells.
3. Merge full-depth and upper 1500m WOA23 temperature and salinity fields.
4. Flood fill NaN values in merged temperature and salinity fields.
5. Vertically interpolate WOA23 temperature and salinity fields onto MOM6 z-levels.
6. Calculate TEOS-10 Conservative Temperature and Absolute Salinity.
7. Regrid TEOS-10 Conservative Temperature and Absolute Salinity onto MOM6 tracer grid.
8. Save initial conditions to NetCDF file.

Created By: Ollie Tooth (oliver.tooth@noc.ac.uk)
Created On: 06/12/2024
"""
# ============================================ DEFINE USER INPUTS ============================================ #
# Define filepaths for WOA23 full-depth data:
working_dir = "/data/users/william.gregory.ext/DAMPEn/INITIAL_CONDITIONS/WOA/raw"
woa23_wa_temp_filepath = f"{working_dir}/woa23_decav_t13_04.nc"
woa23_wa_sal_filepath = f"{working_dir}/woa23_decav_s13_04.nc"

# Define climate norms decade for WOA23 temperature and salinity data:
woa23_decav = "decav71A0"
# Define upper 1500m filepaths:
woa23_1500m_temp_filepath = f"{working_dir}/woa23_{woa23_decav}_t*_04.nc"
woa23_1500m_sal_filepath = f"{working_dir}/woa23_{woa23_decav}_s*_04.nc"

# Define filepaths for MOM6 ocean grid:
mom6_hgrid_filepath = "/data/users/william.gregory.ext/DAMPEn/Input_Data/OM4/mosaic/ocean_hgrid.nc"
mom6_vgrid_filepath = "/data/users/william.gregory.ext/DAMPEn/Input_Data/OM4/vgrid_75_2m.nc"

# -- Define Boolean Flags -- #
# Set to True to calculate flood fill indexes:
calc_ffill_indexes = True
# Set to True to save flood fill indexes to netCDF file:
save_ffill_indexes = False
# Define filepath to read flood fill indexes from netCDF file - otherwise set to None:
ffill_indexes_filepath = f"{working_dir}/woa23_ffill_indexes.nc"

# Set to True to calculate flood-filled & vertically interpolated TEOS-10 temperature and salinity fields:
calc_woa23_TEOS10 = True
# Define filepath to read flood-filled & vertically interpolated TEOS-10 fields from netCDF file - otherwise set to None:
woa23_TEOS10_filepath = f"{working_dir}/woa23_{woa23_decav}_TS_TEOS10.nc"
# Set to True to save flood-filled & vertically interpolated TEOS-10 fields to netCDF file [uses woa23_TEOS10_filepath]:
save_woa23_TEOS10 = False

# -- Define output netCDF file parameters -- #
# Define output chunk sizes:
out_chunks = (1, 5, 32, 32)
# Define output file path:
output_filepath = f"/data/users/william.gregory.ext/DAMPEn/INITIAL_CONDITIONS/WOA/4MOM6/woa23_{woa23_decav}_TS_TEOS10_OM4.nc"

# ============================================ END OF USER INPUTS ============================================ #

# -- Import Python Packages -- #
import sys
import gsw
import logging
import xesmf as xe
import numpy as np
import xarray as xr

from pathlib import Path

# this file: DAMPEn/Stellar/OM4/preprocessing/<script>.py
# parents[0]=preprocessing, [1]=OM4, [2]=Stellar, [3]=DAMPEn
DAMPEN = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(DAMPEN / "INITIAL_CONDITIONS" / "WOA"))

# -- Import User Defined Functions -- #
from utils import get_ffill_indexes

# -- Step 0: Set up Logging -- #
def setup_logging():
    """
    Set up logging configuration for the run script.
    """
    logger = logging.getLogger(__name__)
    logging.basicConfig(
            stream=sys.stdout,
            format="~ Initial Conditions | %(levelname)10s | %(asctime)s | %(message)s",
            level=logging.INFO,
            datefmt="%Y-%m-%d %H:%M:%S",
        )

# -- Step 1: Load World Ocean Atlas Data -- #
def load_woa23_data(woa23_wa_temp_filepath, woa23_wa_sal_filepath):
    """
    Load full-depth World Ocean Atlas temperature and salinity data.
    """
    logging.info("Step 1: Reading full-depth World Ocean Atlas Data.")
    # Import WOA23 winter-average gridded temperature and salinity data:
    ds_full_temp = xr.open_dataset(woa23_wa_temp_filepath, decode_times=False)['t_an'].to_dataset()
    ds_full_sal = xr.open_dataset(woa23_wa_sal_filepath, decode_times=False)['s_an'].to_dataset()

    # Define 2-dimensional longitude and latitude arrays:
    lon, lat = np.meshgrid(ds_full_temp.lon.values, ds_full_temp.lat.values)
    # Construct Dataset with 2D longitude and latitude arrays:
    ds_full_TS = xr.Dataset(
        data_vars={'t_an': (('depth', 'y','x'), ds_full_temp.t_an.squeeze().values),
                's_an':(('depth', 'y','x'), ds_full_sal.s_an.squeeze().values)},
        coords={'depth':(('depth'), ds_full_temp.depth.data),
                'lat': (('y','x'), lat),
                'lon': (('y','x'), lon)}
                )

    # Expand time dimension to 12 months to merge WOA23 temperature and salinity datasets:
    ds_full_TS = ds_full_TS.expand_dims(dim={"time":12})

    # Remove used datasets from memory:
    del ds_full_temp, ds_full_sal

    return ds_full_TS

# -- Step 2 (Optional): Get flood-fill indexes for NaN land grid cells -- #
def prepare_ffill_indexes(calc_ffill_indexes, ds_full_temp, save_ffill_indexes, ffill_indexes_filepath):
    """
    Get or read 3D indexes to flood fill NaN land grid cells in WOA23 data.
    """
    if calc_ffill_indexes:
        logging.info("Step 2: Calculating 3D indexes to flood fill World Ocean Atlas Data on land.")
        # Get the 3D indexes to flood fill temperature and salinity NaN values on land:
        ds_3D_index = get_ffill_indexes(ds=ds_full_temp, var='t_an')

        if save_ffill_indexes:
            # Write the 3D index arrays Dataset to netCDF file:
            ds_3D_index.to_netcdf(ffill_indexes_filepath)

    else:
        logging.info("Step 2: Reading 3D indexes to flood fill World Ocean Atlas Data on land from netCDF file.")
        if ffill_indexes_filepath is not None:
            # Read the 3D index arrays Dataset from netCDF file:
            ds_3D_index = xr.open_dataset(ffill_indexes_filepath)

    return ds_3D_index

# -- Step 3: Merge WOA23 temperature and salinity fields -- #
def merge_woa23_data(woa23_1500m_temp_filepath, woa23_1500m_sal_filepath, ds_full_TS):
    """
    Merge full-depth and upper 1500m World Ocean Atlas 2023 data.
    """
    logging.info("Step 3: Merge full-depth and upper 1500m World Ocean Atlas data.")
    # Import Upper 1500m WOA gridded temperature data:
    # Define file paths for temperature and salinity data:
    woa23_1500m_temp_filepath=f"{working_dir}/woa23_{woa23_decav}_t*_04.nc"
    woa23_1500m_sal_filepath=f"{working_dir}/woa23_{woa23_decav}_s*_04.nc"

    # Open WOA23 monthly temperature and salinity climatology files as multi-file dataset:
    ds_u1500_temp = xr.open_mfdataset(woa23_1500m_temp_filepath, decode_times=False, preprocess=lambda ds: ds['t_an'])
    ds_u1500_sal = xr.open_mfdataset(woa23_1500m_sal_filepath, decode_times=False, preprocess=lambda ds: ds['s_an'])

    # Define 2-dimensional longitude and latitude arrays (y,x):
    lon, lat = np.meshgrid(ds_u1500_temp.lon.values, ds_u1500_temp.lat.values)
    # Construct Dataset with 2D longitude and latitude arrays & load into memory:
    ds_u1500_grid = xr.Dataset(
        data_vars={'t_an': (('time', 'depth', 'y', 'x'), ds_u1500_temp.t_an.data),
                's_an': (('time', 'depth', 'y', 'x'), ds_u1500_sal.s_an.data)},
        coords={'time':(('time'), ds_u1500_temp.time.data),
                'depth':(('depth'), ds_u1500_temp.depth.data),
                'lat': (('y', 'x'), lat),
                'lon': (('y', 'x'), lon)}
                ).load()

    # Remove used datasets from memory:
    del ds_u1500_temp, ds_u1500_sal

    # Replace full-depth temperature and salinity data with upper 1500m (upper 57 grid cells) data:
    ds_full_TS['t_an'] = ds_full_TS['t_an'].copy()
    ds_full_TS['s_an'] = ds_full_TS['s_an'].copy()
    ds_full_TS['s_an'][:,:57,:,:] = ds_u1500_grid['s_an']
    ds_full_TS['t_an'][:,:57,:,:] = ds_u1500_grid['t_an']

    # Store time values:
    time = ds_u1500_grid.time.values

    # Remove used datasets from memory:
    del ds_u1500_grid

    return ds_full_TS, time

# -- Step 4: Flood Fill Temperature and Salinity Fields -- #
def ffill_woa23_data(ds_full_TS, ds_3D_index):
    """
    Flood fill land NaN values in merged World Ocean Atlas 2023 temperature and salinity fields.
    """
    logging.info("Step 4: Flood fill land in merged World Ocean Atlas temperature and salinity fields.")
    # Flood fill land NaN values in temperature and salinity data with nearest sea point values:
    # 1. Full-depth Temperature:
    ds_full_TS['t_an'] = ds_full_TS['t_an'].isel(y=ds_3D_index.y_index, x=ds_3D_index.x_index)
    # 2. Full-depth Salinity:
    ds_full_TS['s_an'] = ds_full_TS['s_an'].isel(y=ds_3D_index.y_index, x=ds_3D_index.x_index)

    return ds_full_TS

# -- Step 5: Vertical Interpolation of Temperature and Salinity Fields -- #
def vinterp_woa23_data(mom6_vgrid_filepath, ds_full_TS):
    """
    Vertically interpolate merged, flood filled World Ocean Atlas 2023 data onto MOM6 z-level grid.
    """
    logging.info("Step 5: Vertically interpolate merged, flood filled World Ocean Atlas data onto MOM6 grid.")
    # Read MOM6 vertical grid file storing z-level cell thicknesses (dz):
    ds_vgrid = xr.open_dataset(mom6_vgrid_filepath)

    # Compute cell-center depths from cumulative layer thicknesses:
    dz = ds_vgrid['dz'].values
    depth_center = np.cumsum(dz) - 0.5 * dz

    # Vertical interpolation of temperature and salinity data to MOM6 z-level grid:
    # NOTE: Interpolation fill_value set to 'extrapolate' to avoid NaN values.
    ds_full_TS_vinterp = ds_full_TS.interp(depth=depth_center,
                                           method='linear',
                                           kwargs={'fill_value': 'extrapolate'}
                                           )

    # Replace depth coord and convert data types to float32:
    for var in ds_full_TS_vinterp.data_vars:
        ds_full_TS_vinterp[var] = ds_full_TS_vinterp[var].astype('float32')
    # Rename variable depth to deptht:
    ds_full_TS_vinterp = ds_full_TS_vinterp.rename({'depth': 'deptht'})

    # Remove used datasets from memory:
    del ds_full_TS

    return ds_full_TS_vinterp, ds_vgrid

# -- Step 5b: Load MOM6 Tracer Grid -- #
def load_mom6_grid(mom6_hgrid_filepath):
    """
    Load MOM6 tracer (T-point) longitude and latitude from the ocean supergrid file.
    """
    # Read MOM6 ocean supergrid mosaic file:
    ds_hgrid = xr.open_dataset(mom6_hgrid_filepath)

    # Extract T-point longitude & latitude from supergrid (every other point, offset by 1):
    lon_t = ds_hgrid['x'].values[1::2, 1::2]
    lat_t = ds_hgrid['y'].values[1::2, 1::2]

    # Construct Dataset storing MOM6 tracer grid coordinates:
    ds_mom6_grid = xr.Dataset(
        coords={'nav_lon': (('y', 'x'), lon_t),
                'nav_lat': (('y', 'x'), lat_t)}
                )

    return ds_mom6_grid

# -- Step 6: Calculate TEOS-10 Conservative Temperature and Absolute Salinity -- #
def convert_to_TEOS10(ds_full_TS_vinterp, save_woa23_TEOS10, woa23_TEOS10_filepath):
    logging.info("Step 6: Convert World Ocean Atlas temperature and salinity to TEOS-10.")
    # Compute TEOS-10 Absolute Salinity - note latitudes cannot south of than -86N otherwise NaN, so we fill with -86N:
    ds_full_TS_vinterp['s_abs']=gsw.SA_from_SP(SP=ds_full_TS_vinterp['s_an'],
                                            p=ds_full_TS_vinterp['deptht'],
                                            lon=ds_full_TS_vinterp['lon'],
                                            lat=ds_full_TS_vinterp['lat'].where(cond=ds_full_TS_vinterp['lat'] >= -86, other=-86))

    # Compute TEOS-10 Conservative Temperature:
    ds_full_TS_vinterp['t_con'] = gsw.CT_from_t(SA=ds_full_TS_vinterp['s_abs'], t=ds_full_TS_vinterp['t_an'], p=ds_full_TS_vinterp['deptht'])

    # Write TEOS-10 WOA23 Conservative Temperature and Absolute Salinity fields to netCDF file:
    if save_woa23_TEOS10:
        # NOTE: No encoding is specfied for the output variables:
        ds_full_TS_vinterp.to_netcdf(woa23_TEOS10_filepath, unlimited_dims="time")

    return ds_full_TS_vinterp

# -- Step 7: Regrid to MOM6 Tracer Grid -- #
def write_regridded_woa23_data_to_dataset(ds_full_TS_vinterp, ds_mom6_grid, time, out_filepath, out_chunks):
    logging.info("Step 7: Regrid TEOS-10 World Ocean Atlas temperature and salinity onto MOM6 grid.")
    # Define xesmf regrid function from WOA23 grid to MOM6 tracer grid:
    regridder = xe.Regridder(ds_full_TS_vinterp,
                            ds_mom6_grid.rename({'nav_lon':'lon','nav_lat':'lat'}),
                            'bilinear',
                            periodic=True
                            )

    # Regrid WOA23 temperature and salinity fields to MOM6 tracer grid:
    ds_TS_out = regridder(ds_full_TS_vinterp['s_abs']).to_dataset(name='salinity')
    ds_TS_out['temperature'] = regridder(ds_full_TS_vinterp['t_con'])

    # -- Step 8: Save Initial Conditions to NetCDF File -- #
    logging.info("Step 8: Writing regrided TEOS-10 World Ocean Atlas temperature and salinity to netCDF file.")
    # Add coordinates with values from MOM6 tracer grid:
    ds_TS_out = ds_TS_out.assign_coords({'time':(('time'), time), 'nav_lat':(('y', 'x'), ds_mom6_grid['nav_lat'].data), 'nav_lon':(('y', 'x'), ds_mom6_grid['nav_lon'].data)})
    # Convert data types to float32:
    for var in ds_TS_out.data_vars:
        ds_TS_out[var] = ds_TS_out[var].astype('float32')

    # 1D coordinate variables expected by the regridding code
    if "x" not in ds_TS_out:
        ds_TS_out["x"] = xr.DataArray(np.arange(ds_TS_out.sizes["x"], dtype=float), dims=("x",))
    if "y" not in ds_TS_out:
        ds_TS_out["y"] = xr.DataArray(np.arange(ds_TS_out.sizes["y"], dtype=float), dims=("y",))

    # Keep the 2D lat/lon grid
    if "lat" not in ds_TS_out:
        if "latitude" in ds_TS_out:
            ds_TS_out = ds_TS_out.rename({"latitude": "lat"})
    if "lon" not in ds_TS_out:
        if "longitude" in ds_TS_out:
            ds_TS_out = ds_TS_out.rename({"longitude": "lon"})

    # Attach them as coordinates
    ds_TS_out = ds_TS_out.set_coords(["x", "y", "lat", "lon"])

    # Clear stale coordinate metadata
    for v in ["salinity", "temperature"]:
        if v in ds_TS_out:
            ds_TS_out[v].attrs.pop("coordinates", None)
            ds_TS_out[v].encoding.pop("coordinates", None)
            ds_TS_out[v].attrs["coordinates"] = "y x lat lon"

    # Write WOA23 initial conditions to netCDF file:
    # NOTE: _FillValue is set explicitly to a real sentinel (not NaN) since MOM6's
    # horiz_interp_and_extrap_tracer treats NaN _FillValue as "always missing" (any
    # comparison against NaN is false), which corrupts every point of the field.
    ds_TS_out.to_netcdf(
        out_filepath,
        encoding={
            "temperature": {"chunksizes": out_chunks, "zlib": True, "complevel": 4, "_FillValue": 1.0e20},
            "salinity": {"chunksizes": out_chunks, "zlib": True, "complevel": 4, "_FillValue": 1.0e20},
        },
        unlimited_dims="time",
    )

# ============================================ MAIN WORKFLOW ============================================ #
if __name__ == "__main__":
    # Step 0: Set up logging configuration:
    setup_logging()

    if calc_woa23_TEOS10:
        # Step 1: Load World Ocean Atlas Data:
        ds_full_TS = load_woa23_data(woa23_wa_temp_filepath, woa23_wa_sal_filepath)
        # Step 2: Get or read flood-fill indexes for NaN land grid cells:
        ds_3D_index = prepare_ffill_indexes(calc_ffill_indexes, ds_full_TS[['t_an']], save_ffill_indexes, ffill_indexes_filepath)
        # Step 3: Merge WOA23 temperature and salinity fields:
        ds_full_TS, time = merge_woa23_data(woa23_1500m_temp_filepath, woa23_1500m_sal_filepath, ds_full_TS)
        # Step 4: Flood Fill Temperature and Salinity Fields:
        ds_full_TS = ffill_woa23_data(ds_full_TS, ds_3D_index)
        # Step 5: Vertical Interpolation of Temperature and Salinity Fields:
        ds_full_TS_vinterp, ds_vgrid = vinterp_woa23_data(mom6_vgrid_filepath, ds_full_TS)
        # Step 6: Calculate TEOS-10 Conservative Temperature and Absolute Salinity:
        ds_full_TS_vinterp = convert_to_TEOS10(ds_full_TS_vinterp, save_woa23_TEOS10, woa23_TEOS10_filepath)

    else:
        logging.info("Steps 1-6: Reading flood-filled and vertically interpolated TEOS-10 World Ocean Atlas data from netCDF file.")
        # Read flood-filled and vertically interpolated TEOS-10 fields from netCDF file:
        ds_full_TS_vinterp = xr.open_dataset(woa23_TEOS10_filepath)
        # Extract time values:
        time = ds_full_TS_vinterp.time.values

    # Step 5b: Load MOM6 tracer grid coordinates:
    ds_mom6_grid = load_mom6_grid(mom6_hgrid_filepath)

    # Step 7-8: Regrid to MOM6 tracer grid & Write to netCDF file:
    write_regridded_woa23_data_to_dataset(ds_full_TS_vinterp, ds_mom6_grid, time, output_filepath, out_chunks)

    logging.info("✔ Created WOA23 initial conditions for MOM6 grid successfully ✔")

# ============================================ MAIN WORKFLOW ============================================ #
