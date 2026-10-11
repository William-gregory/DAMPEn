#!/usr/bin/env bash
set -euo pipefail

# Requires the dampen conda environment to be active (for prep_OISST.py)

module load PrgEnv-gnu
module load cray-hdf5 cray-netcdf
module load nco
export LD_LIBRARY_PATH="${CRAY_LD_LIBRARY_PATH:-}:${LD_LIBRARY_PATH:-}"

src="$DATADIR/DAMPEn/FORCING/OISST/raw"
dst="$DATADIR/DAMPEn/FORCING/OISST/4MOM6"
mosaic_dir="$DATADIR/DAMPEn/Input_Data/OM4/mosaic"
fre_bin="$DATADIR/DAMPEn/FRE-NCtools/build/src"
script_dir="$DATADIR/DAMPEn/FORCING/OISST"

mkdir -p "$dst"

tmpdir=$(mktemp -d "$dst/.oisst-regrid.XXXXXX")
trap 'rm -rf -- "$tmpdir"' EXIT

# ---------------------------------------------------------------------------
# OISST 0.25 degree lat-lon mosaic (supergrid is 2x the cell count), and the
# remap file, which fregrid writes on the first call and reuses afterwards
# ---------------------------------------------------------------------------
grid_dir="$dst/oisst_grid"
remap_file="$grid_dir/remap_OISST_to_OM4_1deg.nc"

if [[ ! -e "$grid_dir/oisst_mosaic.nc" ]]; then
    mkdir -p "$grid_dir"
    (
        cd "$grid_dir"
        "$fre_bin/make_hgrid" \
            --grid_type regular_lonlat_grid \
            --nxbnd 2 --nybnd 2 \
            --xbnd 0,360 --ybnd -90,90 \
            --nlon 2880 --nlat 1440 \
            --grid_name oisst_grid
        "$fre_bin/make_solo_mosaic" \
            --num_tiles 1 --dir ./ \
            --mosaic_name oisst_mosaic \
            --tile_file oisst_grid.nc \
            --periodx 360
    )
fi

for year in {1982..2023}; do
    out="$dst/sst_oidaily_v2_icec30_OM4_1deg_${year}.nc"

    if [[ -e "$out" ]]; then
        echo "Exists, skipping: $out"
        continue
    fi

    # Concatenate year-1/year/year+1, threshold ice > 30% to -1.8 degC, fill land
    python "$script_dir/prep_OISST.py" "$src" "$year" "$tmpdir/prep.nc"

    # Conservative regrid onto the OM4 1 degree tripolar grid
    "$fre_bin/fregrid" \
        --input_mosaic "$grid_dir/oisst_mosaic.nc" \
        --output_mosaic "$mosaic_dir/ocean_mosaic.nc" \
        --input_dir "$tmpdir" --input_file prep.nc \
        --output_dir "$tmpdir" --output_file regridded.nc \
        --maxxgrid 500000000 \
        --scalar_field sst \
        --interp_method conserve_order1 \
        --remap_file "$remap_file"

    # Convert to netCDF-3 (64-bit offset) before renaming: renaming a dimension
    # together with its coordinate variable in a netCDF-4 file hits a known
    # netCDF/HDF5 bug that turns the data into fill values (NaN)
    ncks -O -6 "$tmpdir/regridded.nc" "$tmpdir/regridded3.nc"

    # Match the names MOM6 expects (SST_RESTORE_VARIABLE = "temp")
    ncrename -h -O \
        -d .lon,xh -v .lon,xh \
        -d .lat,yh -v .lat,yh \
        -v sst,temp \
        "$tmpdir/regridded3.nc"

    # Only move into place once complete, so an interrupted run never
    # leaves a partial file that the existence check would then skip
    mv -f "$tmpdir/regridded3.nc" "$out"
    rm -f "$tmpdir/prep.nc" "$tmpdir/regridded.nc"

    echo "Created: $out"
done