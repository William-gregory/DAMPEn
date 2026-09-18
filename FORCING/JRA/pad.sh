#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

module load intel/2021.1.2 openmpi/intel-2021.1/4.1.0 hdf5/intel-2021.1/1.10.6 netcdf/intel-19.1/hdf5-1.10.6/4.7.4 nco/netcdf-4.7.4/hdf5-1.10.6/5.0.3

src="/scratch/cimes/wg4031/DAMPEn/data/FORCING/JRA55do"
dst="/scratch/cimes/wg4031/DAMPEn/data/FORCING/JRA55do_pad"

if [ ! -d "$dst" ]; then
  mkdir -p "$dst"
fi

# Temporary files on scratch rather than /tmp
tmpdir=$(mktemp -d "$dst/.nco-pad.XXXXXX")
trap 'rm -rf -- "$tmpdir"' EXIT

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

        echo "Created: $out"
    done
done
