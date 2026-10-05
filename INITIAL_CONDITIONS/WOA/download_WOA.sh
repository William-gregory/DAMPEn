#!/bin/bash

# -------------------------------------------------------------------------
# download_woa23_climatologies.sh
#
# Description: Download the World Ocean Atlas 2023 30-year climatologies
# using URLs provided by the National Centers for Environmental Information.
# WOA23 provides Climate Normals for temperature and salinity at 0.25 degree
# resolution as 30-year averages for initialising models.
#
# Created By: Ollie Tooth (oliver.tooth@noc.ac.uk)
# Created On: 2024-11-21
#
# -------------------------------------------------------------------------

### BEGIN DOWNLOAD WOA23 CLIMATOLOGIES ###
if [ ! -d raw ]; then
  mkdir -p raw
  mkdir -p 4MOM6
  mkdir -p 4NEMO
fi

for i in {01..12}; do echo $i; wget https://www.ncei.noaa.gov/data/oceans/woa/WOA23/DATA/temperature/netcdf/decav71A0/0.25/woa23_decav71A0_t${i}_04.nc ; done
for i in {01..12}; do echo $i; wget https://www.ncei.noaa.gov/data/oceans/woa/WOA23/DATA/salinity/netcdf/decav71A0/0.25/woa23_decav71A0_s${i}_04.nc ; done
wget https://www.ncei.noaa.gov/data/oceans/woa/WOA23/DATA/temperature/netcdf/decav/0.25/woa23_decav_t13_04.nc
wget https://www.ncei.noaa.gov/data/oceans/woa/WOA23/DATA/salinity/netcdf/decav/0.25/woa23_decav_s13_04.nc
### END DOWNLOAD WOA23 CLIMATOLOGIES ###

mv woa23* raw/.