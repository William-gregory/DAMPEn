#!/bin/bash

cd /scratch/cimes/wg4031/DAMPEn
proj=NEMO_reference
export NEMO_EXE="${proj}.exe" # NEMO executable name in BLD/bin (read by FCM, makenemo and mkslurm_NPD)

if [ ! -d "NOC_Near_Present_Day" ]; then
    git clone https://github.com/William-gregory/NOC_Near_Present_Day.git
fi


### BEGIN BUILD XIOS on HPC ###
if [ ! -d "xios" ]; then
    git clone https://gitlab.in2p3.fr/ipsl/projets/xios-projects/xios.git

    cd xios/arch

    cat > arch-STELLAR_INTELMPI.path << 'EOFA'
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

    cat > arch-STELLAR_INTELMPI.fcm << 'EOFA'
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

    cat > arch-STELLAR_INTELMPI.env << 'EOFA'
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
fi

### BEGIN COMPILE NEMO ON HPC ###
cd /scratch/cimes/wg4031/DAMPEn/NOC_Near_Present_Day
if [ ! -d "nemo" ]; then
    cd /scratch/cimes/wg4031/DAMPEn/NOC_Near_Present_Day/arch/NOC/

    cat > arch-Stellar-intel-xios3.fcm << 'EOFA'
    %NCDF_HOME           $NETCDF_HOME
    %HDF5_HOME           $HDF5_HOME
    %XIOS_HOME           $XIOS_HOME

    %NCDF_INC            -I%NCDF_HOME/include -I%HDF5_HOME/include
    %NCDF_LIB            -L%NCDF_HOME/lib -lnetcdff -lnetcdf \
                        -L%HDF5_HOME/lib -lhdf5_hl -lhdf5 -lz

    %XIOS_INC            -I%XIOS_HOME/inc
    %XIOS_LIB            -L%XIOS_HOME/lib -lxios -lstdc++

    %OASIS_LIB
    %OASIS_INC

    %CPP                 cpp
    %FC                  mpiifort -c -fpp -Dkey_xios3 -Wp,-P,-traditional
    %FCFLAGS             -i4 -r8 -O3 -fp-model precise -fno-alias
    %FFLAGS              %FCFLAGS
    %LD                  mpiifort
    %LDFLAGS
    %FPPFLAGS            -P -traditional
    %AR                  ar
    %ARFLAGS             rs
    %MK                  gmake

    %USER_INC            %XIOS_INC %OASIS_INC %NCDF_INC
    %USER_LIB            %XIOS_LIB %OASIS_LIB %NCDF_LIB

    %CC                  mpiicc
    %CFLAGS              -O0
EOFA

    cd /scratch/cimes/wg4031/DAMPEn/NOC_Near_Present_Day/scripts/

    cat > compile_nemo_Stellar << 'EOFA'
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

    chmod 777 compile_nemo_Stellar

    cat > compile_tools_Stellar << 'EOFA'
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

    chmod 777 compile_tools_Stellar

    cd python

    cat > mkslurm_NPD_Stellar << 'EOFA'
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

    chmod 777 mkslurm_NPD_Stellar

    cd ..

    cat > setup << 'main_setup_EOFA'
    #!/bin/bash

    WD=$PWD

    SYSTEM=Stellar

    BRANCH=branch_4.2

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
    git clone https://github.com/William-gregory/nemo.git -b "$BRANCH" "$NEMODIR" || exit
    cd "$NEMODIR"
    git remote add upstream https://forge.nemo-ocean.eu/nemo/nemo.git
    git checkout npd_reference # 4.2.2 + NPD's GLOBAL_QCO MY_SRC folded into src/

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

    cd ..
    ./setup -s Stellar
    ### END COMPILE NEMO ON HPC ###
fi

# Compile NEMO as ${NEMO_EXE} if it doesn't already exist for every configuration
cd /scratch/cimes/wg4031/DAMPEn/NOC_Near_Present_Day/nemo

# Have FCM build the executable directly as $NEMO_EXE (FCM expands environment
# variables in bld*.cfg) and makenemo link EXP00/nemo to it. Safe to re-run.
sed -i -e 's/^bld::target .*/bld::target $NEMO_EXE/' \
       -e 's/^bld::exe_name::.*/bld::exe_name::nemo $NEMO_EXE/' mk/bld.cfg mk/bldxag.cfg
sed -i 's#BLD/bin/nemo\.exe#BLD/bin/${NEMO_EXE}#g' makenemo

# NPD's GLOBAL_QCO MY_SRC is already in the fork's src/, so remove the copies
# setup put in cfgs/*/MY_SRC; otherwise makenemo uses them in place of src/.
# GLOBAL_QCO_MEDUSA keeps only its MEDUSA/TOP-specific extras.
for f in ../cfgs/GLOBAL_QCO/MY_SRC/*.F90; do
    rm -f "cfgs/GLOBAL_QCO/MY_SRC/$(basename "$f")" "cfgs/GLOBAL_QCO_MEDUSA/MY_SRC/$(basename "$f")"
done

missing=0
while read -r LINE; do
    CFG=${LINE%% *}
    [ -f "cfgs/${CFG}/BLD/bin/${NEMO_EXE}" ] || missing=1
done < cfgs/work_cfgs.txt

if [ "$missing" -eq 1 ]; then
    echo "Compiling NEMO as ${NEMO_EXE}"
    ../scripts/compile_nemo || exit
else
    echo "${NEMO_EXE} already exists for all configurations; skipping compile"
fi
### END COMPILE NEMO ON HPC ###