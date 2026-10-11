#!/usr/bin/env bash

module load PrgEnv-gnu
module load cray-hdf5 cray-netcdf
module load nco
export LD_LIBRARY_PATH="${CRAY_LD_LIBRARY_PATH:-}:${LD_LIBRARY_PATH:-}"

src = "$DATADIR/DAMPEn/FORCING/OISST/raw"
dst = "$DATADIR/DAMPEn/FORCING/OISST/4MOM6"

for year in {1982..2023}; do
  year2 = $year + 1
  year1 = $year - 1
  out = "$dst/sst_oidaily_v2_icec30_OM4_1deg_${year}.nc"

  ncrcat "$src/sst.day.mean.${year1}.nc" "$src/sst.day.mean.${year}.nc" "$src/sst.day.mean.${year2}.nc" "$src/tmp.sst.nc"
  ncrcat "$src/icec.day.mean.${year1}.nc" "$src/icec.day.mean.${year}.nc" "$src/icec.day.mean.${year2}.nc" "$src/tmp.icec.nc"

