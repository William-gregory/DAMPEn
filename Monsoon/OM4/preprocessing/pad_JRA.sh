#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

module load PrgEnv-gnu          # Lmod swaps out PrgEnv-cray automatically
module load cray-hdf5 cray-netcdf
module load nco
export LD_LIBRARY_PATH="${CRAY_LD_LIBRARY_PATH:-}:${LD_LIBRARY_PATH:-}"

# Flat directory of files named <var>_<year>.nc, e.g. rsds_1958.nc
src="/common/share/monsoon_ancils_nemo/SBC/JRA55"   # <-- set to the new source directory
dst="/data/users/william.gregory.ext/DAMPEn/FORCING/JRA/padded"

mkdir -p "$dst"

# Temporary files on scratch rather than /tmp (same filesystem as $dst,
# so the final mv into place is atomic)
tmpdir=$(mktemp -d "$dst/.nco-pad.XXXXXX")
trap 'rm -rf -- "$tmpdir"' EXIT

# friver is on the native JRA55do lat-lon grid, but the model's data_table
# uses "none" interpolation for it, so it must be regridded onto the OM4
# tripolar ocean grid before use.
mosaic_dir="/data/users/william.gregory.ext/DAMPEn/Input_Data/OM4/mosaic"
runoff_regrid_bin="/data/users/william.gregory.ext/DAMPEn/FRE-NCtools/build/src/runoff_regrid"

# ---------------------------------------------------------------------------
# Naming conventions
# ---------------------------------------------------------------------------

# Source variables to process, in order
src_vars=(slp t_10 u_10 v_10 snow rlds rsds friver precip prra)

# src name -> dst name
declare -A dst_name=(
    [slp]=psl
    [t_10]=tas
    [u_10]=uas
    [v_10]=vas
    [snow]=prsn
    [rlds]=rlds
    [rsds]=rsds
    [friver]=friver
    [precip]=ptot
    [prra]=prra
)

# dst name -> "start end" time stamps appended to YYYY0101 / YYYY1231
# (empty for daily data, giving YYYY0101_YYYY1231)
declare -A stamps=(
    [huss]="0000 2100"
    [tas]="0000 2100"
    [psl]="0000 2100"
    [uas]="0000 2100"
    [vas]="0000 2100"
    [prsn]="0130 2230"
    [prra]="0130 2230"
    [ptot]="0130 2230"
    [rlds]="0130 2230"
    [rsds]="0130 2230"
    [friver]=""
)

suffix="input4MIPs_atmosphericState_OMIP_MRI-JRA55-do-1-6-0_gr"

# True if netCDF file $1 contains variable $2
has_var() { ncks -m -v "$2" "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------
# Main loop
# ---------------------------------------------------------------------------

for svar in "${src_vars[@]}"; do

    dvar="${dst_name[$svar]}"

    # Strict pattern so e.g. "u_10" can't pick up unrelated files;
    # 4-digit years sort correctly in glob order
    files=( "$src/${svar}_y"[0-9][0-9][0-9][0-9].nc )
    n=${#files[@]}

    if (( n == 0 )); then
        echo "No files for '$svar' in $src, skipping" >&2
        continue
    fi

    # Name of the data variable *inside* the files (could be the src or dst name)
    if has_var "${files[0]}" "$svar"; then
        fvar="$svar"
    elif has_var "${files[0]}" "$dvar"; then
        fvar="$dvar"
    else
        echo "ERROR: neither '$svar' nor '$dvar' found in ${files[0]}" >&2
        exit 1
    fi

    read -r st en <<< "${stamps[$dvar]}"

    # Each dst variable gets its own subdirectory, e.g. $dst/rsds/
    new_dir="$dst/$dvar"
    mkdir -p "$new_dir"

    for ((i=0; i<n; i++)); do

        file="${files[i]}"
        base="$(basename "$file" .nc)"
        year="${base##*_y}"     # e.g. rsds_y1958 -> 1958

        out="$new_dir/${dvar}_${suffix}_${year}0101${st}-${year}1231${en}.nc"

        # Skip existing outputs before doing any work
        if [[ -e "$out" ]]; then
            echo "Exists, skipping: $out"
            continue
        fi

        work="$tmpdir/work.nc"
        parts=()

        # Previous file: last timestep
        if (( i > 0 )); then
            ncks -O --mk_rec_dmn time \
                -d time,-1 \
                "${files[i-1]}" "$tmpdir/prev.nc"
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
        fi
        parts+=("$tmpdir/prev.nc")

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
            "${parts[@]}" "$work"

        # Copy the original 2D bounds from the current file
        ncks -h -A -C -v lat_bnds,lon_bnds \
            "$file" "$work"

        # The per-variable 'comment' attr (e.g. rlds) can exceed 512 bytes, which
        # FMS mpp_io's reader rejects with FATAL "VAR ATT too long", so drop it.
        ncatted -h -O \
            -a comment,"$fvar",d,c, \
            "$work"

        if [[ "$dvar" == "friver" ]]; then
            "$runoff_regrid_bin" \
                --input_file "$work" \
                --input_fld_name "$fvar" \
                --maxxgrid 500000000 \
                --output_mosaic "$mosaic_dir/ocean_mosaic.nc" \
                --output_topog "$mosaic_dir/topog.nc" \
                --output_file "$tmpdir/regridded.nc" \
                --output_fld_name "$fvar"

            mv -f "$tmpdir/regridded.nc" "$work"
        fi

        # Only move into place once complete, so an interrupted run never
        # leaves a partial file that the existence check would then skip
        mv -f "$work" "$out"

        echo "Created: $out"
    done
done