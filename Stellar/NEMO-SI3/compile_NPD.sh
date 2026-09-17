#!/bin/bash

mkdir -p /scratch/cimes/wg4031/DAMPEn
cd /scratch/cimes/wg4031/DAMPEn

git clone https://github.com/William-gregory/NOC_Near_Present_Day.git


### BEGIN BUILD XIOS on HPC ###
git clone https://gitlab.in2p3.fr/ipsl/projets/xios-projects/xios.git
cd xios/arch

cat > arch-STELLAR_INTELMPI.path << EOFA
NETCDF_INCDIR="-I${NETCDFDIR}/include"
NETCDF_LIBDIR="-L${NETCDFDIR}/lib64"
NETCDF_LIB="-lnetcdff -lnetcdf"

HDF5_INCDIR="-I${NETCDFDIR}/include"
HDF5_LIBDIR="-L${NETCDFDIR}/lib64"
HDF5_LIB="-lhdf5_hl -lhdf5 -lz"

MPI_INCDIR=""
MPI_LIBDIR=""
MPI_LIB=""

OASIS_INCDIR=""
OASIS_LIBDIR=""
OASIS_LIB=""
EOFA

cat > arch-STELLAR_INTELMPI.fcm << EOFA
%CCOMPILER      mpiicpc
%FCOMPILER      mpiifort
%LINKER         mpiifort -nofor-main

%BASE_CFLAGS    -D__XIOS_EXCEPTION
%PROD_CFLAGS    -O3 -DBOOST_DISABLE_ASSERTS
%DEV_CFLAGS     -g -traceback
%DEBUG_CFLAGS   -DBZ_DEBUG -g -traceback -fno-inline

%BASE_FFLAGS    -D__NONE__
%PROD_FFLAGS    -O3
%DEV_FFLAGS     -g -O2 -traceback
%DEBUG_FFLAGS   -g -traceback

%BASE_INC       -D__NONE__
%BASE_LD        -lstdc++ -lz -lcurl

%CPP            mpiicpc -EP
%FPP            cpp -P
%MAKE           gmake
EOFA

cat > arch-STELLAR_INTELMPI.env << EOFA
#!/bin/bash

# Load this environment before invoking make_xios on Stellar.
module purge
module load intel/2021.1
module load intel-mpi/intel/2021.13
module load hdf5/intel-2021.1/intel-mpi/1.10.6
module load netcdf/intel-2021.1/hdf5-1.10.6/intel-mpi/4.7.4

# The NetCDF module supplies NetCDF-C and NetCDF-Fortran. Load the matching
# parallel HDF5 module separately because libnetcdf references its MPI symbols.
export NETCDF_DIR=${NETCDFDIR}
export HDF5_DIR=${HDF5DIR}
EOFA

cd ..

./make_xios --arch STELLAR_INTELMPI --cmake --netcdf_lib netcdf4_par --job 4 --full
### END BUILD XIOS ON HPC ###


### BEGIN COMPILE NEMO ON HPC ###
cd /scratch/cimes/wg4031/DAMPEn/NOC_Near_Present_Day/scripts/

cat > compile_nemo_Stellar << EOFA
#!/bin/bash

set -euo pipefail

# Set environment
module purge
module load intel/2021.1
module load intel-mpi/intel/2021.13
module load hdf5/intel-2021.1/intel-mpi/1.10.6
module load netcdf/intel-2021.1/hdf5-1.10.6/intel-mpi/4.7.4

export OMP_NUM_THREADS="${OMP_NUM_THREADS:-1}"
export NETCDF_HOME="${NETCDF_HOME:-${NETCDFDIR}}"
export HDF5_HOME="${HDF5_HOME:-${HDF5DIR}}"
if [[ -z "${XIOS_HOME:-}" ]]; then
	if [[ -d "${PWD}/../xios" ]]; then
		export XIOS_HOME="${PWD}/../xios"
	else
		export XIOS_HOME="${PWD}/../../xios"
	fi
fi

module list
printf 'NETCDF_HOME=%s\nHDF5_HOME=%s\nXIOS_HOME=%s\n' \
	"$NETCDF_HOME" "$HDF5_HOME" "$XIOS_HOME"

# Compile all configurations listed in cfgs/work_cfgs.txt.
while read -r LINE; do
	CFG=${LINE%% *}
	./makenemo -m Stellar-intel-xios3 -j "${NEMO_JOBS:-4}" -r "$CFG"
done < cfgs/work_cfgs.txt
EOFA

cat > compile_tools_Stellar << EOFA
#!/bin/bash

set -euo pipefail

# Set environment
module purge
module load intel/2021.1
module load intel-mpi/intel/2021.13
module load hdf5/intel-2021.1/intel-mpi/1.10.6
module load netcdf/intel-2021.1/hdf5-1.10.6/intel-mpi/4.7.4

export OMP_NUM_THREADS="${OMP_NUM_THREADS:-1}"
export NETCDF_HOME="${NETCDF_HOME:-${NETCDFDIR}}"
export HDF5_HOME="${HDF5_HOME:-${HDF5DIR}}"
if [[ -z "${XIOS_HOME:-}" ]]; then
	if [[ -d "${PWD}/../xios" ]]; then
		export XIOS_HOME="${PWD}/../xios"
	else
		export XIOS_HOME="${PWD}/../../xios"
	fi
fi

module list
printf 'NETCDF_HOME=%s\nHDF5_HOME=%s\nXIOS_HOME=%s\n' \
	"$NETCDF_HOME" "$HDF5_HOME" "$XIOS_HOME"

for TOOL in DOMAINcfg REBUILD_NEMO WEIGHTS; do
	./maketools -m Stellar-intel-xios3 -j "${NEMO_JOBS:-4}" -n "$TOOL"
done
EOFA

cd python

cat > mkslurm_NPD_Stellar << EOFA
#!/usr/bin/env python3
"""Generate a SLURM run script for NPD simulations on Stellar."""

import argparse
import math
from textwrap import dedent


def main(args):
    nodes = max(1, math.ceil((args.S + args.C) / args.N))
    account = f"    #SBATCH --account={args.a}\n" if args.a else ""
    command = "mkslurm_NPD " + " ".join(
        f"{'-' if len(name) == 1 else '--'}{name.replace('_', '-')} {value}"
        for name, value in vars(args).items()
    )

    script = f"""\
    #!/bin/bash
    #SBATCH --job-name={args.j}
    #SBATCH --time={args.t}
{account}    #SBATCH --partition={args.p}
    #SBATCH --nodes={nodes}
    #SBATCH --ntasks-per-core=1
    # Created by: {command}

    # ========================================================
    # PARAMETERS TO SET
    FREQRST=CHANGEME
    LENGTH=CHANGEME
    IT000=CHANGEME
    SCRIPTNAME=CHANGEME
    # ========================================================

    get_var () {{
        VARNAME=$1
        NAMNAME=$2
        VAR=$(grep "^\\s*${{VARNAME}}\\s*=.*" "$NAMNAME" | sed "s/[', ]//g")
        VAR=${{VAR%%!*}}
        VAR=${{VAR#*=}}
        echo "$VAR"
    }}

    edit_var () {{
        VARNAME=$1
        VAR=$2
        NAMNAMES=${{*:3}}
        CMD=$(echo sed -i "\\"s|^\\s*${{VARNAME}}\\s*=.*|\\t${{VARNAME}} = ${{VAR}},|g\\"" "$NAMNAMES")
        eval "$CMD"
    }}

    get_timestep () {{
        TIMENAME=$1
        TIMESTEP=$(grep -Eo '[0-9\\.]+' "$TIMENAME")
        echo "$TIMESTEP"
    }}

    if [ "$FREQRST" -lt 0 ]; then FREQRST=$(( FREQRST * -24 )); fi
    if [ "$LENGTH" -lt 0 ]; then LENGTH=$(( LENGTH * -24 )); fi

    if [ "$IT000" -eq 0 ]; then
        RESUBMIT=true
        if test -f time.step; then IT000=$(get_timestep time.step); fi
        IT000=$(( IT000 + 1 ))
    else
        RESUBMIT=false
    fi

    DT=$(get_var rn_dt namelist_cfg)
    DT=${{DT%.*}}

    if [ "$IT000" -gt 1 ]; then
        edit_var ln_rstart ".true." ./namelist_cfg
        edit_var ln_tsd_init ".false." ./namelist_cfg
        TSTEP=$(( IT000 - 1 ))
        edit_var nn_it000 "$(( TSTEP + 1 ))" ./namelist_cfg
        EXP=$(get_var cn_exp ./namelist_cfg)
        OCERST_IN=${{EXP}}_$(printf "%08d" "$TSTEP")_restart
        edit_var cn_ocerst_in "'${{OCERST_IN}}'" ./namelist_cfg
        edit_var cn_icerst_in "'${{OCERST_IN}}_ice'" ./namelist_ice_cfg
    else
        edit_var ln_rstart ".false." ./namelist_cfg
        edit_var ln_tsd_init ".true." ./namelist_cfg
        edit_var cn_ocerst_in "'dummy'" ./namelist_cfg
        edit_var cn_icerst_in "'dummy'" ./namelist_ice_cfg
        edit_var nn_it000 "1" ./namelist_cfg
    fi

    IT000=$(get_var nn_it000 ./namelist_cfg)
    DT=$(get_var rn_dt ./namelist_cfg)
    DT=${{DT%.*}}
    ITEND=$(( IT000 - 1 + FREQRST * 60 * 60 / DT ))
    FINAL=$(( LENGTH * 60 * 60 / DT ))
    if [ "$ITEND" -ge "$FINAL" ]; then ITEND=$FINAL; fi
    edit_var nn_itend "$ITEND" ./namelist_cfg

    if [ "$ITEND" -lt "$FINAL" ] && [ "$RESUBMIT" = true ]; then
        sbatch --dependency=afterok:"$SLURM_JOB_ID" "$SCRIPTNAME"
    fi

    mkdir -p RESTARTS OUTPUT

    module purge
    module load intel/2021.1
    module load intel-mpi/intel/2021.13
    module load hdf5/intel-2021.1/intel-mpi/1.10.6
    module load netcdf/intel-2021.1/hdf5-1.10.6/intel-mpi/4.7.4
    export OMP_NUM_THREADS=1

    if [ -z "${{XIOS_HOME:-}}" ]; then
        echo "ERROR: XIOS_HOME must point to the XIOS installation" >&2
        exit 1
    fi
    ln -fs "${{XIOS_HOME}}/bin/xios_server.exe" xios_server.exe
    ln -fs ../BLD/bin/nemo.exe nemo

    mpiexec.hydra -bootstrap slurm -print-rank-map \\
        -ppn {args.m} -np {args.S} ./xios_server.exe : \\
        -np {args.C} ./nemo

    mkdir -p LOGS/"$SLURM_JOB_ID"
    mv {{*.dat,*output*,*.stat*,communication_report.txt}} LOGS/"$SLURM_JOB_ID" 2>/dev/null || true

    for NAMELIST in *namelist_cfg; do
        OUTNAME=${{NAMELIST//namelist_cfg/ocean.output}}
        OUTNAME=LOGS/"$SLURM_JOB_ID"/"$OUTNAME"
        if [ ! -f "$OUTNAME" ]; then
            echo "E R R O R : $OUTNAME is missing."
            exit 1
        fi
        if [ "$(grep "E R R O R" "$OUTNAME" | wc -l)" -gt 0 ]; then
            echo "E R R O R : errors found in $OUTNAME"
            exit 1
        fi
        TIMENAME=${{NAMELIST//namelist_cfg/time.step}}
        if [ ! -f "$TIMENAME" ]; then
            echo "E R R O R : $TIMENAME is missing."
            exit 1
        fi
        EXPECTED=$(get_var nn_itend "$NAMELIST")
        ACTUAL=$(get_timestep "$TIMENAME")
        if [ "$ACTUAL" -lt "$EXPECTED" ]; then
            echo "E R R O R : $TIMENAME is $ACTUAL (expecting $EXPECTED)"
            exit 1
        fi
    done
    """
    print(dedent(script))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        prog="mkslurm_NPD",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
        description="Generate an NPD SLURM run script for Stellar.",
    )
    parser.add_argument("-S", help="number of XIOS servers", type=int, default=1)
    parser.add_argument("-m", help="MPI processes per node", type=int, default=1)
    parser.add_argument("-C", help="number of NEMO processes", type=int, default=8)
    parser.add_argument("-N", help="cores per node", type=int, default=64)
    parser.add_argument("-t", help="time limit", default="00:10:00")
    parser.add_argument("-a", help="SLURM account", default="")
    parser.add_argument("-j", help="job name", default="nemo_test")
    parser.add_argument("-p", help="SLURM partition", default="compute")
    main(parser.parse_args())
EOFA

cd ..

cat > setup << main_setup_EOFA
#!/bin/bash

WD=$PWD

SYSTEM=Stellar

BRANCH=branch_4.2
#COMMIT=b1b3d9e142670c8358f240a8eeb13979600d8039
TAG=4.2.2

MEDUSA_Br=16-medusa-nemo4-2-1-3
MEDDIR=${WD}/MEDUSA_git
NEMODIR=${WD}/nemo
USE_EXISTING_NEMO=0
STOP=0

# Handle arguments
usage() { echo "Usage: $0 [-b branch] [-c commit | -t tag] [-d directory] [-s system] [-u use_existing_nemo] [-x stop_after_download]" 1>&2; exit 1; }
while getopts ":b:c:t:d:s:u:x" o; do
    case "${o}" in
        b)
            BRANCH=${OPTARG}
            ;;
        c)
            COMMIT=${OPTARG}
            ;;
        t)
            TAG=${OPTARG}
            ;;
        d)
            NEMODIR=$(realpath "${OPTARG}")
            ;;
        s)
            SYSTEM=${OPTARG}
            ;;
        u)
            USE_EXISTING_NEMO=1
            ;;
        x)
            STOP=1
            ;;
        *)
            usage
            ;;
    esac
done
shift $((OPTIND-1))

# Check only one of "-c" or "-t" is specified
if [ -n "${COMMIT}" ] && [ -n "${TAG}" ]; then
    echo "Specify only one of "-c" or "-t"."
    exit
fi

# Check system is supported and ensure 'correct' case of $SYSTEM
if [[ "$SYSTEM" =~ ^([sS][tT][eE][lL][lL][aA][rR])$ ]]; then
      SYSTEM=Stellar
    elif [[ "$SYSTEM" =~ ^([aA][nN][eE][mM][oO][nN][eE])$ ]]; then
      SYSTEM=Anemone
    elif [[ "$SYSTEM" =~ ^([aA][rR][cC][hH][eE][rR][2])$ ]]; then
      SYSTEM=Archer2
    else
      echo "System not recognised. Options are: Anemone, Archer2"
    exit
fi



if [[ "$USE_EXISTING_NEMO" == 0 ]]; then
# Download NEMO
 echo "Downloading NEMO"

# Checking out from NEMO GitLab
 git clone https://forge.nemo-ocean.eu/nemo/nemo.git -b "$BRANCH" "$NEMODIR" || exit

 if [ -n "${COMMIT}" ]; then
     cd "$NEMODIR" || exit
     git reset --hard "$COMMIT" || exit
     cd "$WD" || exit
 fi

 if [ -n "${TAG}" ]; then
     cd "$NEMODIR" || exit
     git reset --hard "$TAG" || exit
     cd "$WD" || exit
 fi

else
 if [ -d "${NEMODIR}" ]; then
  cd "$NEMODIR" || exit
  echo "Using existing clone of nemo"
 else
  echo "Request to use non-existent clone of nemo"
  exit
 fi
fi

if [[ "$STOP" == 1 ]]; then
    exit
fi

# Download MEDUSA
echo "Downloading MEDUSA"

# Checking out from MEDUSA gitlab
git clone https://gitlab.com/nocacuk/OCM/medusa.git -b ${MEDUSA_Br} ${MEDDIR} || exit 

##########################################
# put MEDUSA files at the right place :
##########################################
cd ${WD}
./scripts/add_msa_to_NPD_nemo



###########################################
# SYSTEM
###########################################
# System specific options

cd ${WD}

echo "Setting up configuration and scripts for ${SYSTEM}"

echo $PWD

ln -sfT compile_nemo_${SYSTEM} scripts/compile_nemo
ln -sfT compile_tools_${SYSTEM} scripts/compile_tools
ln -sfT mkslurm_NPD_${SYSTEM} scripts/python/mkslurm_NPD

ln -sfT INPUT_eORCA1_${SYSTEM} data/INPUT_eORCA1
ln -sfT INPUT_eORCA025_${SYSTEM} data/INPUT_eORCA025
ln -sfT INPUT_eORCA12_${SYSTEM} data/INPUT_eORCA12


# Copy
if [[ "$USE_EXISTING_NEMO" == 0 ]]; then
  echo "Copying customized files into ${NEMODIR}"
  CP_ARG="-r"
else
  echo "Updating customized files in ${NEMODIR}"
  CP_ARG="-ru"
fi

cp "$CP_ARG" "${WD}"/{arch,cfgs,data,ext,scripts,tools} "$NEMODIR"/. || exit

cp "$CP_ARG" "${WD}"/scripts/TIDY "$NEMODIR"/cfgs/GLOBAL_QCO/eORCA1/.
cp "$CP_ARG" "${WD}"/scripts/TIDY "$NEMODIR"/cfgs/GLOBAL_QCO/eORCA025/.
cp "$CP_ARG" "${WD}"/scripts/TIDY "$NEMODIR"/cfgs/GLOBAL_QCO/eORCA12/.

###########################################
# TOOLS
###########################################
# Compile tools
#echo "Compiling tools"
#cd "$NEMODIR"/tools || exit
#../scripts/compile_tools || exit

###########################################
# CONFIGURATIONS
###########################################

# Add and compile cfgs
echo "Compiling NEMO"
cd "$NEMODIR" || exit
../scripts/compile_nemo || exit

# Bye-Bye
squeue -u "$USER"
cd "$WD" || exit
main_setup_EOFA

./setup -s Stellar -u
### END COMPILE NEMO ON HPC ###


### BEGIN DOWNLOAD WOA23 CLIMATOLOGIES ###
mkdir -p /scratch/cimes/wg4031/DAMPEn/data/INITIAL_CONDITIONS
cd /scratch/cimes/wg4031/DAMPEn/data/INITIAL_CONDITIONS
for i in {01..12}; do echo $i; wget https://www.ncei.noaa.gov/data/oceans/woa/WOA23/DATA/temperature/netcdf/decav71A0/0.25/woa23_decav71A0_t${i}_04.nc ; done
for i in {01..12}; do echo $i; wget https://www.ncei.noaa.gov/data/oceans/woa/WOA23/DATA/salinity/netcdf/decav71A0/0.25/woa23_decav71A0_s${i}_04.nc ; done
wget https://www.ncei.noaa.gov/data/oceans/woa/WOA23/DATA/temperature/netcdf/decav/0.25/woa23_decav_t13_04.nc
wget https://www.ncei.noaa.gov/data/oceans/woa/WOA23/DATA/salinity/netcdf/decav/0.25/woa23_decav_s13_04.nc
### END DOWNLOAD WOA23 CLIMATOLOGIES ###


### GET eORCA1 GRID INFO FROM PREVIOUS STUDY ###
mkdir -p /scratch/cimes/wg4031/DAMPEn/data/eORCA1_GRID
cd /scratch/cimes/wg4031/DAMPEn/data/eORCA1_GRID
wget -O eORCA1_zenodo.zip 'https://zenodo.org/records/14041098/files/data_repository.zip?download=1'
unzip eORCA1_zenodo.zip
rm -rf __MACOSX
### END GET eORCA1 GRID INFO FROM PREVIOUS STUDY ###


### REGRID INITIAL CONDITIONS TO eORCA1 GRID ###
cd /scratch/cimes/wg4031/DAMPEn/NOC_Near_Present_Day/scripts/INITIAL_CONDITIONS
conda env create --file env_initial_conditions.yml
activate env_initial_conditions

cat > create_initial_conditions.py << EOFA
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
working_dir = "/scratch/cimes/wg4031/DAMPEn/data/INITIAL_CONDITIONS"
woa23_wa_temp_filepath = f"{working_dir}/woa23_decav_t13_04.nc"
woa23_wa_sal_filepath = f"{working_dir}/woa23_decav_s13_04.nc"

# Define climate norms decade for WOA23 temperature and salinity data:
woa23_decav = "decav71A0"
# Define upper 1500m filepaths:
woa23_1500m_temp_filepath = f"{working_dir}/woa23_{woa23_decav}_t*_04.nc"
woa23_1500m_sal_filepath = f"{working_dir}/woa23_{woa23_decav}_s*_04.nc"

# Define filepaths for NEMO model grid:
nemo_grid_filepath = "/scratch/cimes/wg4031/DAMPEn/data/eORCA1_GRID/data_repository/input_fields/domain_cfg.nc"
# nemo_grid_filepath = "/dssgfs01/working/atb299/NEMO_cfgs/NPD_eORCA025_v4.2/domcfg.nc"
# nemo_grid_filepath = "/dssgfs01/working/atb299/NEMO_cfgs/NPD_eORCA12_v4.2/domain_cfg.nc"

# -- Define Boolean Flags -- #
# Set to True to calculate flood fill indexes:
calc_ffill_indexes = True
# Set to True to save flood fill indexes to netCDF file:
save_ffill_indexes = True
# Define filepath to read flood fill indexes from netCDF file - otherwise set to None:
ffill_indexes_filepath = f"{working_dir}/woa23_ffill_indexes.nc"

# Set to True to calculate flood-filled & vertically interpolated TEOS-10 temperature and salinity fields:
calc_woa23_TEOS10 = True
# Define filepath to read flood-filled & vertically interpolated TEOS-10 fields from netCDF file - otherwise set to None:
woa23_TEOS10_filepath = f"{working_dir}/woa23_{woa23_decav}_TS_TEOS10.nc"
# Set to True to save flood-filled & vertically interpolated TEOS-10 fields to netCDF file [uses woa23_TEOS10_filepath]:
save_woa23_TEOS10 = True

# -- Define output netCDF file parameters -- #
# Define output chunk sizes:
out_chunks = (1, 5, 32, 32)
# Define output file path:
output_filepath = f"{working_dir}/woa23_{woa23_decav}_TS_TEOS10_eORCA1.nc"
# output_filepath = f"{working_dir}/woa23_{woa23_decav}_TS_TEOS10_eORCA025.nc"
# output_filepath = f"{working_dir}/woa23_{woa23_decav}_TS_TEOS10_eORCA12.nc"
# Set to True to save initial conditions to separate (JFM, AMJ, JAS, OND) netCDF files [eORCA12]:
save_multi_files = False

# ============================================ END OF USER INPUTS ============================================ #

# -- Import Python Packages -- #
import sys
import gsw
import logging
import xesmf as xe
import numpy as np
import xarray as xr
from tqdm import tqdm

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
def vinterp_woa23_data(nemo_grid_filepath, ds_full_TS):
    """
    Vertically interpolate merged, flood filled World Ocean Atlas 2023 data onto eORCA vertical grid.
    """
    logging.info("Step 5: Vertically interpolate merged, flood filled World Ocean Atlas data onto eORCA grid.")
    # Read target NEMO eORCA grid mesh_mask file:
    ds_mesh_mask = xr.open_dataset(nemo_grid_filepath)
    ds_mesh_mask['gdept_1d'] = ds_mesh_mask['nav_lev']
    ds_mesh_mask['nav_lon'] = ds_mesh_mask['glamt'].squeeze()
    ds_mesh_mask['nav_lat'] = ds_mesh_mask['gphit'].squeeze()

    # Vertical interpolation of temperature and salinity data to NEMO eORCA vertical grid:
    # NOTE: Interpolation fill_value set to 'extrapolate' to avoid NaN values.
    ds_full_TS_vinterp = ds_full_TS.interp(depth=ds_mesh_mask['gdept_1d'].squeeze().values,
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

    return ds_full_TS_vinterp, ds_mesh_mask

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

# -- Step 7: Regrid to NEMO eORCA grid -- #
def write_regridded_woa23_data_to_mfdataset(ds_full_TS_vinterp, ds_mesh_mask, time, out_filepath, out_chunks):
    logging.info("Step 7: Regrid TEOS-10 World Ocean Atlas temperature and salinity onto eORCA grid.")
    # Define xesmf regrid function from WOA23 grid to NEMO eORCA grid:
    regridder = xe.Regridder(ds_full_TS_vinterp,
                            ds_mesh_mask.rename({'nav_lon':'lon','nav_lat':'lat'}),
                            'bilinear',
                            periodic=True
                            )

    # -- Step 8: Save Initial Conditions to NetCDF File -- #
    logging.info("Step 8: Writing regrided TEOS-10 World Ocean Atlas temperature and salinity to netCDF file.")
    # Define months for output file names:
    months = ['m01', 'm02', 'm03', 'm04']
    # Iterate over 12-month climatology in 3-month chunks:
    for nt in tqdm(range(0, 12, 3)):
        # Regrid WOA23 temperature and salinity fields to NEMO eORCA grid:
        ds_TS_out = regridder(ds_full_TS_vinterp['s_abs'].isel(time=slice(nt, nt+3))).to_dataset(name='salinity')
        ds_TS_out['temperature'] = regridder(ds_full_TS_vinterp['t_con'].isel(time=slice(nt, nt+3)))
        # Add NEMO eORCA grid coordinates:
        ds_TS_out = ds_TS_out.assign_coords({'time':(('time'), time[nt:nt+3]), 'nav_lat':(('y', 'x'), ds_mesh_mask['nav_lat'].data), 'nav_lon':(('y', 'x'), ds_mesh_mask['nav_lon'].data)})
        ds_TS_out = ds_TS_out.drop_vars(['y', 'x'])
        # Convert data types to float32:
        for var in ds_TS_out.data_vars:
            ds_TS_out[var] = ds_TS_out[var].astype('float32')
        # Write WOA23 initial conditions to intermediate .netcdf files:
        out_filepath = output_filepath.replace(".nc", f"_{months[nt//3]}.nc")
        ds_TS_out.to_netcdf(out_filepath, encoding={"temperature": {"chunksizes": out_chunks, "zlib":True, "complevel":4}, "salinity": {"chunksizes": out_chunks, "zlib":True, "complevel":4}}, unlimited_dims="time")

# -- Step 7: Regrid to NEMO eORCA grid -- #
def write_regridded_woa23_data_to_dataset(ds_full_TS_vinterp, ds_mesh_mask, time, out_filepath, out_chunks):
    logging.info("Step 7: Regrid TEOS-10 World Ocean Atlas temperature and salinity onto eORCA grid.")
    # Define xesmf regrid function from WOA23 grid to NEMO eORCA grid:
    regridder = xe.Regridder(ds_full_TS_vinterp,
                            ds_mesh_mask.rename({'nav_lon':'lon','nav_lat':'lat'}),
                            'bilinear',
                            periodic=True
                            )

    # Regrid WOA23 temperature and salinity fields to NEMO eORCA grid:
    ds_TS_out = regridder(ds_full_TS_vinterp['s_abs']).to_dataset(name='salinity')
    ds_TS_out['temperature'] = regridder(ds_full_TS_vinterp['t_con'])

    # -- Step 8: Save Initial Conditions to NetCDF File -- #
    logging.info("Step 8: Writing regrided TEOS-10 World Ocean Atlas temperature and salinity to netCDF file.")
    # Add coordinates with values from WOA23 temperature and salinity data:
    ds_TS_out = ds_TS_out.assign_coords({'time':(('time'), time), 'nav_lat':(('y', 'x'), ds_mesh_mask['nav_lat'].data), 'nav_lon':(('y', 'x'), ds_mesh_mask['nav_lon'].data)})
    # Convert data types to float32:
    for var in ds_TS_out.data_vars:
        ds_TS_out[var] = ds_TS_out[var].astype('float32')

    # Write WOA23 initial conditions to netCDF file:
    ds_TS_out.to_netcdf(out_filepath, encoding={"temperature": {"chunksizes": out_chunks, "zlib":True, "complevel":4}, "salinity": {"chunksizes": out_chunks, "zlib":True, "complevel":4}}, unlimited_dims="time")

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
        ds_full_TS_vinterp, ds_mesh_mask = vinterp_woa23_data(nemo_grid_filepath, ds_full_TS)
        # Step 6: Calculate TEOS-10 Conservative Temperature and Absolute Salinity:
        ds_full_TS_vinterp = convert_to_TEOS10(ds_full_TS_vinterp, save_woa23_TEOS10, woa23_TEOS10_filepath)

    else:
        logging.info("Steps 1-6: Reading flood-filled and vertically interpolated TEOS-10 World Ocean Atlas data from netCDF file.")
        # Read flood-filled and vertically interpolated TEOS-10 fields from netCDF file:
        ds_full_TS_vinterp = xr.open_dataset(woa23_TEOS10_filepath)
        # Read NEMO eORCA grid mesh_mask file:
        ds_mesh_mask = xr.open_dataset(nemo_grid_filepath)
        # Extract time values:
        time = ds_full_TS_vinterp.time.values

    # Step 7-8: Regrid to NEMO eORCA grid & Write to netCDF file:
    if save_multi_files:
        write_regridded_woa23_data_to_mfdataset(ds_full_TS_vinterp, ds_mesh_mask, time, output_filepath, out_chunks)
    else:
        write_regridded_woa23_data_to_dataset(ds_full_TS_vinterp, ds_mesh_mask, time, output_filepath, out_chunks)

    logging.info("✔ Created WOA23 initial conditions for eORCA grid successfully ✔")

# ============================================ MAIN WORKFLOW ============================================ #
EOFA

cat > utils.py << EOFA
"""
utils.py

Utility functions for generating initial conditions for NEMO ocean 
general circulation models using World Ocean Atlas climate norms.

Created By: Ollie Tooth (oliver.tooth@noc.ac.uk)
Created On: 25/11/2024
"""
# -- Import Python Packages -- #
import xoak
from tqdm import tqdm
import cf_xarray
import numpy as np
import xarray as xr 

# -- Determine indexes of nearest non-NaN grid points to NaN grid points -- #
def get_ffill_indexes(ds:xr.Dataset, var:str = 't_an') -> xr.Dataset:
    """
    Find indexes (y,x) of nearest non-NaN grid points to NaN grid points
    to flood fill NaN values at each depth level.

    Parameters
    ----------
    ds : xr.Dataset
        Dataset containing 1D longitude (lon) and latitude (lat) arrays
        and variable (e.g. temperature / salinity) containing NaNs.
    var : str
        Name of variable to be filled.
    """
    # -- Verify input arguments -- #
    if isinstance(ds, xr.Dataset) is False:
        raise TypeError("ds must be an xarray Dataset.")
    if 'lon' not in ds.coords or 'lat' not in ds.coords:
        raise ValueError("ds must contain longitude (lon) and latitude (lat) coordinates.")
    if 'depth' not in ds.dims:
        raise ValueError("ds must contain depth dimension.")
    if isinstance(var, str) is False:
        raise TypeError("var must be a string.")
    if var not in ds:
        raise ValueError(f"{var} not found in ds.")

    # -- Define 2D (lat, lon) grid -- #
    if ds.lon.ndim == 2 and ds.lat.ndim == 2:
        # lon/lat are already 2D (y,x) arrays:
        lon, lat = ds.lon.values, ds.lat.values
    else:
        # Define 2-dimensional longitude and latitude arrays from 1D coords:
        lon, lat = np.meshgrid(ds.lon.values, ds.lat.values)

    # Create a Dataset with 2D lon and lat arrays:
    ds_3D_grid = xr.Dataset(coords={'lat': (('y', 'x'), lat), 'lon': (('y', 'x'), lon)})
    # Add x/y_index coordinates:
    for key, value in ds_3D_grid.sizes.items():
        ds_3D_grid[f"{key}_index"] = xr.DataArray(range(value), dims=key)
    ds_3D_grid = ds_3D_grid.cf.guess_coord_axis()

    # Expand dimensions to (depth,y,x):
    ds_3D_grid['x_index'] = ds_3D_grid['x_index'].expand_dims(dim={"depth":ds.sizes["depth"], "y": ds_3D_grid.sizes['y']}).transpose('depth', 'y', 'x')
    ds_3D_grid['y_index'] = ds_3D_grid['y_index'].expand_dims(dim={"depth":ds.sizes["depth"], "x": ds_3D_grid.sizes['x']}).transpose('depth', 'y', 'x')

    # Define 3D index arrays in terms of (depth,y,x) using deep copy:
    x_3D_index = xr.DataArray(ds_3D_grid['x_index'].values.copy(), dims=('depth', 'y', 'x'))
    y_3D_index = xr.DataArray(ds_3D_grid['y_index'].values.copy(), dims=('depth', 'y', 'x'))

    # Iterate over WOA depth levels:
    for nd in tqdm(range(ds.sizes['depth'])):
        # Subset the WOA temperature array to 2D (y,x):
        t_an_2D = ds[var].isel(depth=nd).values
        # Drop any remaining non-spatial leading dims (e.g. time) - land/sea mask is time-invariant:
        while t_an_2D.ndim > 2:
            t_an_2D = t_an_2D[0]
        # Create a mask for land and sea points on WOA grid:
        mask_land = np.where(np.isnan(t_an_2D))
        mask_sea = np.where(~np.isnan(t_an_2D))
        # Extract 1D longitude and latitude arrays for sea points:
        lon_sea = lon[mask_sea].flatten()
        lat_sea = lat[mask_sea].flatten()

        # Create a Dataset with the longitude and latitude arrays for sea points:
        ds_1D_grid = xr.Dataset(coords={'lat': (('xs'), lat_sea), 'lon': (('xs'), lon_sea)})
        # Add 1D index coordinate xs:
        for key, value in ds_1D_grid.sizes.items():
            ds_1D_grid[f"{key}_index"] = xr.DataArray(range(value), dims=key)
        ds_1D_grid = ds_1D_grid.cf.guess_coord_axis()

        # Set index using xoak using the py2sindex based on s2 geometry:
        ds_1D_grid.xoak.set_index(('lat', 'lon'), 's2point')

        # Extract 1D longitude and latitude arrays for land points:
        lon_land = lon[mask_land].flatten()
        lat_land = lat[mask_land].flatten()

        # Get the 1D index coordinates of the nearest sea point to all land points:
        ds_index = ds_1D_grid.xoak.sel(lat=xr.DataArray(lat_land), lon=xr.DataArray(lon_land))

        # Transform 1D index coordinates in (xs) to 2D index coordinates in (y,x):
        x_index = ds_3D_grid.x_index.isel(depth=nd).values[mask_sea][ds_index.xs_index.values]
        y_index = ds_3D_grid.y_index.isel(depth=nd).values[mask_sea][ds_index.xs_index.values]

        # Update the 2D index coordinates (y,x) of land points with nearest sea point (y,x):
        x_3D_index.isel(depth=nd).values[mask_land] = ds_3D_grid.x_index.isel(depth=nd).values[y_index, x_index]
        y_3D_index.isel(depth=nd).values[mask_land] = ds_3D_grid.y_index.isel(depth=nd).values[y_index, x_index]

        ds_3D_index = xr.Dataset({'x_index': x_3D_index, 'y_index': y_3D_index})

    return ds_3D_index
EOFA

python create_initial_conditions.py


cat > create_sss_restoring_climatology.py << EOFA
"""
create_sss_restoring_climatology.py

Workflow for generating sea surface salinity restoring climatology for NEMO ocean
general circulation models by flood filling and interpolating the upper 10m mean
salinity field provided by World Ocean Atlas climate norms.

== Steps are as follows ==

1. Load World Ocean Atlas (WOA23) upper 1500m salinity data.
2. Compute or read flood fill indexes for NaN WOA23 land grid cells.
3. Flood fill NaN values in merged salinity fields.
4. Compute depth-average of upper 10m salinity field.
5. Calculate TEOS-10 upper 10m average Absolute Salinity.
7. Regrid TEOS-10 upper 10m average Absolute Salinity onto NEMO eORCA grid.
8. Save SSS restoring climatology to NetCDF file.

Created By: Ollie Tooth (oliver.tooth@noc.ac.uk)
Created On: 06/12/2024
"""
# ============================================ DEFINE USER INPUTS ============================================ #
# Define file directory for WOA23 data:
working_dir = "/scratch/cimes/wg4031/DAMPEn/data/INITIAL_CONDITIONS"

# Define NEMO grid file path:
nemo_grid_filepath = "/scratch/cimes/wg4031/DAMPEn/data/eORCA1_GRID/data_repository/input_fields/domain_cfg.nc"
# nemo_grid_filepath = "/dssgfs01/working/atb299/NEMO_cfgs/eORCA025_RK3/mesh_mask.nc"
# nemo_grid_filepath = "/dssgfs01/working/atb299/NEMO_cfgs/NPD_eORCA12_v4.2/domain_cfg.nc"

# Define climate norms decade for WOA23 salinity data:
woa23_decav = "decav71A0"
# Define upper 1500m filepaths:
woa23_1500m_sal_filepath=f"{working_dir}/woa23_{woa23_decav}_s*_04.nc"

# -- Define Boolean Flags -- #
# Set to True to calculate flood fill indexes:
calc_ffill_indexes = False
# Set to True to save flood fill indexes to netCDF file:
save_ffill_indexes = False
# Define filepath to read flood fill indexes from netCDF file - otherwise set to None:
ffill_indexes_filepath = f"{working_dir}/woa23_ffill_indexes.nc"

# -- Define output netCDF file parameters -- #
# Define output chunk sizes:
out_chunks = (1, 32, 32)
# Define output file path:
out_filepath = f"{working_dir}/woa23_{woa23_decav}_sss_TEOS10_eORCA1.nc"
# out_filepath = f"{working_dir}/woa23_{woa23_decav}_sss_TEOS10_eORCA025.nc"
# out_filepath = f"{working_dir}/woa23_{woa23_decav}_sss_TEOS10_eORCA12.nc"

# ============================================ END OF USER INPUTS ============================================ #

# -- Import Python Packages -- #
import sys
import gsw
import logging
import xesmf as xe
import numpy as np
import xarray as xr

# -- Import User Defined Functions -- #
from utils import get_ffill_indexes

# -- Step 0: Set up Logging -- #
def setup_logging():
    """
    Set up logging configuration to output to stdout.
    """
    logger = logging.getLogger(__name__)
    logging.basicConfig(
            stream=sys.stdout,
            format="~ SSS Restoring | %(levelname)10s | %(asctime)s | %(message)s",
            level=logging.INFO,
            datefmt="%Y-%m-%d %H:%M:%S",
        )

# -- Step 1: Load WOA23 upper 1500m salinity fields -- #
def load_woa23_data(woa23_1500m_sal_filepath):
    """
    Load World Ocean Atlas 2023 upper 1500m salinity data.
    """
    logging.info("Step 1: Reading upper 1500m World Ocean Atlas salinity data.")
    # Open WOA23 monthly upper 10m [0,5,10] salinity climatology files as multi-file dataset:
    ds_u10_sal = xr.open_mfdataset(woa23_1500m_sal_filepath, decode_times=False, preprocess=lambda ds: ds['s_an'].isel(depth=slice(0, 3)))

    # Define 2-dimensional longitude and latitude arrays (y,x):
    lon, lat = np.meshgrid(ds_u10_sal.lon.values, ds_u10_sal.lat.values)
    # Construct Dataset with 2D longitude and latitude arrays & load into memory:
    ds_u10_grid = xr.Dataset(
        data_vars={'s_an': (('time', 'depth', 'y', 'x'), ds_u10_sal.s_an.data)},
        coords={'time':(('time'), ds_u10_sal.time.data),
                'depth':(('depth'), ds_u10_sal.depth.data),
                'lat': (('y', 'x'), lat),
                'lon': (('y', 'x'), lon)}
                ).load()

    # Store time values:
    time = ds_u10_grid.time.values

    return ds_u10_grid, time

# -- Step 2 (Optional): Get flood-fill indexes for NaN land grid cells -- #
def prepare_ffill_indexes(calc_ffill_indexes, ds_u10_sal, save_ffill_indexes, ffill_indexes_filepath):
    """
    Calculate or read 3D indexes to flood fill World Ocean Atlas 2023 data on land.
    """
    if calc_ffill_indexes:
        logging.info("Step 2: Calculating 3D indexes to flood fill World Ocean Atlas Data on land.")
        # Get the 3D indexes to flood fill temperature and salinity NaN values on land:
        ds_3D_index = get_ffill_indexes(ds=ds_u10_sal.isel(time=0), var='s_an')

        if save_ffill_indexes:
            # Write the 3D index arrays Dataset to netCDF file:
            ds_3D_index.to_netcdf(ffill_indexes_filepath)

    else:
        logging.info("Step 2: Reading 3D indexes to flood fill World Ocean Atlas Data on land from netCDF file.")
        if ffill_indexes_filepath is not None:
            # Read the 3D index arrays Dataset from netCDF file:
            ds_3D_index = xr.open_dataset(ffill_indexes_filepath)

    return ds_3D_index

# -- Step 3: Flood Fill Salinity Fields -- #
def ffill_woa23_data(ds_u10_grid, ds_3D_index):
    """
    Flood fill NaN values in merged World Ocean Atlas 2023 temperature and salinity fields.
    """
    logging.info("Step 3: Flood fill land in merged World Ocean Atlas temperature and salinity fields.")
    # Flood fill land NaN values in salinity data with nearest sea point values:
    # Upper 1500m Salinity:
    ds_u10_grid['s_an'] = ds_u10_grid['s_an'].isel(y=ds_3D_index.y_index.isel(depth=slice(0, 3)), x=ds_3D_index.x_index.isel(depth=slice(0, 3)))

    return ds_u10_grid

# -- Step 4: Compute Depth-Average Salinity Field -- #
def calc_depth_avg_salinity(ds_u10_grid):
    """
    Calculate upper 10m depth-average of flood filled World Ocean Atlas 2023 salinity.
    """
    logging.info("Step 4: Calculate upper 10m depth-average of flood filled World Ocean Atlas salinity.")
    # Read target NEMO eORCA grid mesh_mask file:
    ds_u10_grid['s_abs'] = ds_u10_grid['s_an'].mean(dim='depth')

    # Replace depth coord and convert data types to float32:
    for var in ds_u10_grid.data_vars:
        ds_u10_grid[var] = ds_u10_grid[var].astype('float32')
    # Rename variable depth to deptht:
    ds_u10_grid = ds_u10_grid.rename({'depth': 'deptht'})

    return ds_u10_grid

# -- Step 5: Calculate TEOS-10 Conservative Temperature and Absolute Salinity -- #
def convert_to_TEOS10(ds_u10_grid):
    """
    Convert World Ocean Atlas 2023 upper 10m average salinity to TEOS-10.
    """
    logging.info("Step 5: Convert World Ocean Atlas upper 10m average salinity to TEOS-10.")
    # Compute TEOS-10 Absolute Salinity - note latitudes cannot south of than -86N otherwise NaN, so we fill with -86N:
    ds_u10_grid['s_abs']=gsw.SA_from_SP(SP=ds_u10_grid['s_abs'],
                                        p=5,
                                        lon=ds_u10_grid['lon'],
                                        lat=ds_u10_grid['lat'].where(cond=ds_u10_grid['lat'] >= -86, other=-86))
    return ds_u10_grid

# -- Step 6: Regrid to NEMO eORCA grid -- #
def regrid_woa23_data(ds_u10_grid, nemo_grid_filepath):
    """
    Regrid TEOS-10 World Ocean Atlas upper 10m average salinity onto NEMO eORCA grid.
    """
    logging.info("Step 6: Regrid TEOS-10 World Ocean Atlas upper 10m average salinity onto eORCA grid.")
    # Read target NEMO eORCA grid mesh_mask file:
    ds_mesh_mask = xr.open_dataset(nemo_grid_filepath)
    ds_mesh_mask['nav_lon'] = ds_mesh_mask['glamt'].squeeze()
    ds_mesh_mask['nav_lat'] = ds_mesh_mask['gphit'].squeeze()

    # Define xesmf regrid function from WOA23 grid to NEMO eORCA grid:
    regridder = xe.Regridder(ds_u10_grid,
                            ds_mesh_mask.rename({'nav_lon':'lon','nav_lat':'lat'}),
                            'bilinear',
                            periodic=True
                            )

    # Regrid WOA23 temperature and salinity fields to NEMO eORCA grid:
    ds_sss_out = regridder(ds_u10_grid['s_abs']).to_dataset(name='salinity')

    return ds_sss_out, ds_mesh_mask

# -- Step 7: Save Initial Conditions to NetCDF File -- #
def write_regridded_woa23_data_to_dataset(ds_sss_out, ds_mesh_mask, time, out_filepath, out_chunks):
    """
    Save regrided TEOS-10 World Ocean Atlas upper 10m average salinity to netCDF file.
    """
    logging.info("Step 7: Writing regrided TEOS-10 World Ocean Atlas upper 10m average salinity to netCDF file.")
    # Add time coordinate with values from WOA23 temperature and salinity data:
    ds_sss_out = ds_sss_out.assign_coords({'time':(('time'), time), 'nav_lat':(('y', 'x'), ds_mesh_mask['nav_lat'].data), 'nav_lon':(('y', 'x'), ds_mesh_mask['nav_lon'].data)})
    # Convert data types to float32:
    for var in ds_sss_out.data_vars:
        ds_sss_out[var] = ds_sss_out[var].astype('float32')

    # Write output to netCDF file:
    ds_sss_out.to_netcdf(out_filepath, encoding={"salinity": {"chunksizes":out_chunks, "zlib":True, "complevel":4}}, unlimited_dims="time")

# ============================================ MAIN WORKFLOW ============================================ #
if __name__ == "__main__":
    # Step 0: Set up logging configuration:
    setup_logging()
    # Step 1: Load World Ocean Atlas 2023 upper 1500m salinity data:
    ds_u10_grid, time = load_woa23_data(woa23_1500m_sal_filepath)
    # Step 2: Get flood-fill indexes for NaN land grid cells:
    ds_3D_index = prepare_ffill_indexes(calc_ffill_indexes, ds_u10_grid['s_an'], save_ffill_indexes, ffill_indexes_filepath)
    # Step 3: Flood fill NaN values in merged World Ocean Atlas 2023 salinity fields:
    ds_u10_grid = ffill_woa23_data(ds_u10_grid, ds_3D_index)
    # Step 4: Compute depth-average of upper 10m salinity field:
    ds_u10_grid = calc_depth_avg_salinity(ds_u10_grid)
    # Step 5: Calculate TEOS-10 upper 10m average Absolute Salinity:
    ds_u10_grid = convert_to_TEOS10(ds_u10_grid)
    # Step 6: Regrid TEOS-10 upper 10m average Absolute Salinity onto NEMO eORCA grid:
    ds_sss_out, ds_mesh_mask = regrid_woa23_data(ds_u10_grid, nemo_grid_filepath)
    # Step 7: Save SSS restoring climatology to NetCDF file:
    write_regridded_woa23_data_to_dataset(ds_sss_out, ds_mesh_mask, time, out_filepath, out_chunks)

    logging.info("✔ Created WOA23 SSS restoring climatology for eORCA grid successfully ✔")

# ============================================ MAIN WORKFLOW ============================================ #
EOFA

python create_sss_restoring_climatology.py

