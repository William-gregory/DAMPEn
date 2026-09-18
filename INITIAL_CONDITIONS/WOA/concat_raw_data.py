"""
create_initial_conditions.py

Workflow for generating initial conditions for NEMO ocean general
circulation models by flood filling and interpolating the temperature
and salinity fields provided by World Ocean Atlas climate norms.

== Steps are as follows ==

1. Load World Ocean Atlas (WOA23) temperature and salinity data.
2. Compute or read flood fill indexes for NaN WOA23 land grid cells.
3. Merge full-depth and upper 1500m WOA23 temperature and salinity fields.
4. Flood fill NaN values in merged temperature and salinity fields.
5. Vertically interpolate WOA23 temperature and salinity fields onto NEMO eORCA grid.
6. Calculate TEOS-10 Conservative Temperature and Absolute Salinity.
7. Regrid TEOS-10 Conservative Temperature and Absolute Salinity onto NEMO eORCA grid.
8. Save initial conditions to NetCDF file.

Created By: Ollie Tooth (oliver.tooth@noc.ac.uk)
Created On: 06/12/2024
"""
# ============================================ DEFINE USER INPUTS ============================================ #
# Define filepaths for WOA23 full-depth data:
working_dir = "/scratch/cimes/wg4031/DAMPEn/INITIAL_CONDITIONS/WOA/raw"
woa23_wa_temp_filepath = f"{working_dir}/woa23_decav_t13_04.nc"
woa23_wa_sal_filepath = f"{working_dir}/woa23_decav_s13_04.nc"

# Define climate norms decade for WOA23 temperature and salinity data:
woa23_decav = "decav71A0"
# Define upper 1500m filepaths:
woa23_1500m_temp_filepath = f"{working_dir}/woa23_{woa23_decav}_t*_04.nc"
woa23_1500m_sal_filepath = f"{working_dir}/woa23_{woa23_decav}_s*_04.nc"

# -- Define output netCDF file parameters -- #
# Define output chunk sizes:
out_chunks = (1, 5, 32, 32)

# ============================================ END OF USER INPUTS ============================================ #

# -- Import Python Packages -- #
import sys
import gsw
import logging
import xesmf as xe
import numpy as np
import xarray as xr
from tqdm import tqdm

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

# -- Step 2: Merge WOA23 temperature and salinity fields -- #
def merge_woa23_data(woa23_1500m_temp_filepath, woa23_1500m_sal_filepath, ds_full_TS):
    """
    Merge full-depth and upper 1500m World Ocean Atlas 2023 data.
    """
    logging.info("Step 2: Merge full-depth and upper 1500m World Ocean Atlas data.")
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

# -- Step 3: Calculate TEOS-10 Conservative Temperature and Absolute Salinity -- #
def convert_to_TEOS10(ds_full_TS):
    logging.info("Step 3: Convert World Ocean Atlas temperature and salinity to TEOS-10.")
    # Compute TEOS-10 Absolute Salinity - note latitudes cannot south of than -86N otherwise NaN, so we fill with -86N:
    ds_full_TS['s_abs']=gsw.SA_from_SP(SP=ds_full_TS['s_an'],
                                            p=ds_full_TS['depth'],
                                            lon=ds_full_TS['lon'],
                                            lat=ds_full_TS['lat'].where(cond=ds_full_TS['lat'] >= -86, other=-86))

    # Compute TEOS-10 Conservative Temperature:
    ds_full_TS['t_con'] = gsw.CT_from_t(SA=ds_full_TS['s_abs'], t=ds_full_TS['t_an'], p=ds_full_TS['depth'])

    return ds_full_TS


# -- Step 4: Write data -- #
def write_woa23_data_to_dataset(ds_full_TS, time, out_filepath, out_chunks):
    logging.info("Step 4: Regrid TEOS-10 World Ocean Atlas temperature and salinity onto eORCA grid.")

    # Regrid WOA23 temperature and salinity fields to NEMO eORCA grid:
    ds_TS_out = ds_full_TS['s_abs'].to_dataset(name='salinity')
    ds_TS_out['temperature'] = ds_full_TS['t_con']

    # -- Step 8: Save Initial Conditions to NetCDF File -- #
    logging.info("Step 8: Writing regrided TEOS-10 World Ocean Atlas temperature and salinity to netCDF file.")
    # Add coordinates with values from WOA23 temperature and salinity data:
    ds_TS_out = ds_TS_out.assign_coords({'time':(('time'), time)})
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
    ds_TS_out.to_netcdf(out_filepath, encoding={"temperature": {"chunksizes": out_chunks, "zlib":True, "complevel":4}, "salinity": {"chunksizes": out_chunks, "zlib":True, "complevel":4}}, unlimited_dims="time")

# ============================================ MAIN WORKFLOW ============================================ #
if __name__ == "__main__":
    # Step 0: Set up logging configuration:
    setup_logging()

    # Step 1: Load World Ocean Atlas Data:
    ds_full_TS = load_woa23_data(woa23_wa_temp_filepath, woa23_wa_sal_filepath)
    # Step 2: Merge WOA23 temperature and salinity fields:
    ds_full_TS, time = merge_woa23_data(woa23_1500m_temp_filepath, woa23_1500m_sal_filepath, ds_full_TS)
    # Step 3: Calculate TEOS-10 Conservative Temperature and Absolute Salinity:
    ds_full_TS = convert_to_TEOS10(ds_full_TS)
    # Step 4: Write data to netCDF file:
    write_woa23_data_to_dataset(ds_full_TS, time, f"{working_dir}/woa23_decav71A0_TS_TEOS10_native.nc", out_chunks)

# ============================================ MAIN WORKFLOW ============================================ #