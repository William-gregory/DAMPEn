#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

set +u
module load PrgEnv-gnu
module load cray-hdf5 cray-netcdf
module load nco
set -u
export LD_LIBRARY_PATH="${CRAY_LD_LIBRARY_PATH:+$CRAY_LD_LIBRARY_PATH:}${LD_LIBRARY_PATH:-}"

base="/data/users/william.gregory.ext/DAMPEn/FORCING/JRA/padded"
prefix="input4MIPs_atmosphericState_OMIP_MRI-JRA55-do-1-6-0_gr"

mkdir -p "$base/ptot"

# Temporary files next to the output rather than /tmp
tmpdir=$(mktemp -d "$base/ptot/.nco-ptot.XXXXXX")
trap 'rm -rf -- "$tmpdir"' EXIT

for year in $(seq 1958 2023); do

    suffix="${prefix}_${year}01010130-${year}12312230.nc"
    rain="$base/prra/prra_${suffix}"
    snow="$base/prsn/prsn_${suffix}"
    out="$base/ptot/ptot_${suffix}"

    # Skip existing outputs
    [[ -e "$out" ]] && continue

    if [[ ! -f "$rain" || ! -f "$snow" ]]; then
        echo "WARNING: missing input for $year, skipping" >&2
        continue
    fi

    # Both files must share the same time axis, otherwise the sum is wrong
    if ! cmp -s <(ncdump -v time "$rain" | sed -n '/^data:/,$p') \
                <(ncdump -v time "$snow" | sed -n '/^data:/,$p'); then
        echo "ERROR: prra and prsn time axes differ for $year" >&2
        exit 1
    fi

    # Start from the rain file and add the snow field to it
    cp "$rain" "$tmpdir/both.nc"
    ncks -h -A -C -v prsn "$snow" "$tmpdir/both.nc"

    # ptot inherits prra's attributes, so fix the ones that describe rain only.
    # 'comment' is dropped as it is rain-specific and can exceed FMS's 512-byte
    # attribute limit.
    ncap2 -h -O -s 'ptot=prra+prsn;
                    ptot@standard_name="precipitation_flux";
                    ptot@long_name="Total Precipitation (rainfall + snowfall)";' \
        "$tmpdir/both.nc" "$tmpdir/sum.nc"
    ncatted -h -O -a comment,ptot,d,c, \
                  -a variable_id,global,o,c,ptot \
        "$tmpdir/sum.nc"

    # Keep only ptot (plus coordinates and bounds). ncap2 gives ptot a single
    # chunk spanning the whole year, which forces every NEMO rank to decompress
    # ~2.4 GB per read, so rechunk to one record per chunk like prra/prsn.
    ncks -h -O -4 -L 1 --cnk_plc=xpl --cnk_dmn time,1 --cnk_dmn lat,320 --cnk_dmn lon,640 \
        -x -v prra,prsn "$tmpdir/sum.nc" "$tmpdir/ptot.nc"

    mv -f "$tmpdir/ptot.nc" "$out"
    echo "Created: $out"
done