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

    new_dir="$dst/$(basename "$dir")"
    mkdir -p "$new_dir"

    for ((i=0; i<n; i++)); do
    #for ((i=0; i<1 && i<n; i++)); do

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

        # Strip metadata only after the final append step. This avoids NCO
        # reintroducing history/license/provenance metadata when it writes the file.
        ncatted -h -O \
            -a Conventions,global,d,c, \
            -a activity_id,global,d,c, \
            -a cell_measures,global,d,c, \
            -a comment,global,d,c, \
            -a contact,global,d,c, \
            -a creation_date,global,d,c, \
            -a data_specs_version,global,d,c, \
            -a dataset_category,global,d,c, \
            -a external_variables,global,d,c, \
            -a frequency,global,d,c, \
            -a further_info_url,global,d,c, \
            -a grid,global,d,c, \
            -a grid_label,global,d,c, \
            -a institution,global,d,c, \
            -a institution_id,global,d,c, \
            -a mpi_era,global,d,c, \
            -a nominal_resolution,global,d,c, \
            -a product,global,d,c, \
            -a realm,global,d,c, \
            -a region,global,d,c, \
            -a release_year,global,d,c, \
            -a source,global,d,c, \
            -a source_description,global,d,c, \
            -a source_id,global,d,c, \
            -a source_type,global,d,c, \
            -a source_version,global,d,c, \
            -a table_id,global,d,c, \
            -a table_info,global,d,c, \
            -a target_mip,global,d,c, \
            -a title,global,d,c, \
            -a tracking_id,global,d,c, \
            -a cmor_version,global,d,c, \
            -a references,global,d,c, \
            -a history,global,d,c, \
            -a history_of_appended_files,global,d,c, \
            -a license,global,d,c, \
            -a NCO,global,d,c, \
            "$out"

        # Optional: if the file still carries per-variable metadata, remove it too.
        #for var in $(ncdump -h "$out" 2>/dev/null | awk '/^\s*float|^\s*double|^\s*int|^\s*short|^\s*char/ {print $2}' | tr -d ';'); do
        #    ncatted -h -O -a :,${var},d,, "$out" >/dev/null 2>&1 || true
        #done

        echo "Created: $out"
    done
done
