#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob


module load PrgEnv-gnu
module load cray-hdf5 cray-netcdf
module load nco
export LD_LIBRARY_PATH="${CRAY_LD_LIBRARY_PATH:-}:${LD_LIBRARY_PATH:-}"

src="/data/users/william.gregory.ext/DAMPEn/FORCING/JRA/raw"
dst="/data/users/william.gregory.ext/DAMPEn/FORCING/JRA/padded"

if [ ! -d "$dst" ]; then
  mkdir -p "$dst"
fi

# Temporary files on scratch rather than /tmp
tmpdir=$(mktemp -d "$dst/.nco-pad.XXXXXX")
trap 'rm -rf -- "$tmpdir"' EXIT

# friver/licalvf are on the native JRA55do lat-lon grid, but the model's
# data_table uses "none" interpolation for them, so they must be regridded
# onto the OM4 tripolar ocean grid before use.
mosaic_dir="/data/users/william.gregory.ext/DAMPEn/Input_Data/OM4/mosaic"
runoff_regrid_bin="/data/users/william.gregory.ext/DAMPEn/FRE-NCtools/build/src/runoff_regrid"

for dir in "$src"/*/; do

    files=( "$dir"*.nc )
    n=${#files[@]}

    (( n > 0 )) || continue

    varname="$(basename "$dir")"
    new_dir="$dst/$varname"
    mkdir -p "$new_dir"

    for ((i=0; i<n; i++)); do

        file="${files[i]}"
        out="$new_dir/$(basename "$file")"

        # Skip existing outputs
        [[ -e "$out" ]] && continue

        # Collect files to concatenate
        parts=()

        # Previous file: last timestep
        if (( i > 0 )); then
            ncks -O --mk_rec_dmn time \
                -d time,-1 \
                "${files[i-1]}" "$tmpdir/prev.nc"

            parts+=("$tmpdir/prev.nc")
        else
            # No earlier file exists for the very first record in the whole
            # series, but the model's first coupling step needs forcing
            # before this record's timestamp (e.g. rlds starts at 01:30, not
            # 00:00). Synthesize one persistence-extrapolated timestep one
            # period earlier so time_interp_external has a valid bracket.
            ncks -O -d time,0,1 "$file" "$tmpdir/two.nc"
            ncap2 -O -s 'time(0)=2*time(0)-time(1); if(exists(time_bnds)) time_bnds(0,:)=2*time_bnds(0,:)-time_bnds(1,:);' \
                "$tmpdir/two.nc" "$tmpdir/two_mod.nc"
            ncks -O --mk_rec_dmn time -d time,0 "$tmpdir/two_mod.nc" "$tmpdir/prev.nc"

            parts+=("$tmpdir/prev.nc")
        fi

        # Current file: all timesteps
        ncks -O --mk_rec_dmn time \
            "$file" "$tmpdir/current.nc"

        parts+=("$tmpdir/current.nc")

        # Next file: first timestep
        if (( i+1 < n )); then
            ncks -O --mk_rec_dmn time \
                -d time,0 \
                "${files[i+1]}" "$tmpdir/next.nc"

            parts+=("$tmpdir/next.nc")
        fi

        # Concatenate everything except the bounds variables
        ncrcat -O -C -x -v lat_bnds,lon_bnds \
            "${parts[@]}" "$out"

        # Copy the original 2D bounds from the current file
        ncks -h -A -C -v lat_bnds,lon_bnds \
            "$file" "$out"

        # The per-variable 'comment' attr (e.g. rlds) can exceed 512 bytes, which
        # FMS mpp_io's reader rejects with FATAL "VAR ATT too long", so drop it.
        ncatted -h -O \
            -a comment,"$varname",d,c, \
            "$out"

        if [[ "$varname" == "friver" || "$varname" == "licalvf" ]]; then
            "$runoff_regrid_bin" \
                --input_file "$out" \
                --input_fld_name "$varname" \
                --maxxgrid 500000000 \
                --output_mosaic "$mosaic_dir/ocean_mosaic.nc" \
                --output_topog "$mosaic_dir/topog.nc" \
                --output_file "$tmpdir/regridded.nc" \
                --output_fld_name "$varname"

            mv -f "$tmpdir/regridded.nc" "$out"
        fi

        echo "Created: $out"
    done
done
