#!/bin/bash

workdir=/data/users/william.gregory.ext/DAMPEn
proj=OM4_eqdsnow
cd $workdir

chmod 777 Scripts/OM4/fre_scripts/*

#for convenience on eventual runs, tar these here.
if [ ! -f "Input_Data/OM4/mosaic.tar" ]; then
  cd Input_Data/OM4/mosaic
  tar -cf mosaic.tar *
  mv mosaic.tar ../.
  cd $workdir
fi

if [ ! -d "MOM6-examples" ]; then
  git clone --recursive https://github.com/NOAA-GFDL/MOM6-examples.git MOM6-examples

  cd MOM6-examples/src
  rm -rf SIS2
  git clone https://github.com/William-gregory/SIS2.git SIS2

  cd $workdir/MOM6-examples
  mkdir build

fi   

cd $workdir
if [ ! -d "FRE-NCtools" ]; then
  git clone https://github.com/William-gregory/FRE-NCtools.git

  set -euo pipefail

  # Builds the FRE-NCtools runoff_regrid tool against the same module stack
  # used by the OM4 runs. runoff_regrid.c has been patched to add a real
  # --maxxgrid CLI flag (the compile-time MAXXGRID macro never actually
  # reached the exchange-grid size check in create_xgrid.c, which was
  # hardcoded to 1e6). Pass --maxxgrid at run time instead; it must stay
  # below INT_MAX (2147483647) since get_maxxgrid() narrows to a 32-bit int.
  
  module load PrgEnv-gnu          # Lmod swaps out PrgEnv-cray automatically
  module load cray-hdf5 cray-netcdf
  module load nco
  export LD_LIBRARY_PATH="${CRAY_LD_LIBRARY_PATH:-}:${LD_LIBRARY_PATH:-}"
  
  repo="$workdir/FRE-NCtools"
  build="$repo/build"
  
  cd "$repo"
  [ -x ./configure ] || autoreconf -i
  
  mkdir -p "$build"
  cd "$build"
  CC=cc FC=ftn ../configure --prefix="$build/../install"
  
  make -C lib clean >/dev/null 2>&1 || true
  make -C src clean >/dev/null 2>&1 || true
  
  make -j4 -C lib
  make -j4 -C src runoff_regrid fregrid make_hgrid make_solo_mosaic
  
  echo "Built: $build/src/runoff_regrid"
  fi

cd $workdir/MOM6-examples
cat > build/env <<'EOFA'
module load PrgEnv-gnu          # Lmod swaps out PrgEnv-cray automatically
module load cray-hdf5 cray-netcdf
module load nco
export LD_LIBRARY_PATH="${CRAY_LD_LIBRARY_PATH:-}:${LD_LIBRARY_PATH:-}"
EOFA

source build/env

# FMS patch: in ensemble runs (ensemble_nml), data_override/time_interp_external
# read each member's own forcing file (e.g. INPUT/JRA_uas.ens_01.nc) if it exists,
# otherwise the file shared by all members. Applied only once; the FMS library
# must be rebuilt (rm -rf build/fms) if it was compiled before the patch.
fms_patch="$workdir/Scripts/OM4/fms_ensemble_forcing.patch"
if git -C src/FMS1 apply --check "$fms_patch" 2>/dev/null; then
  git -C src/FMS1 apply "$fms_patch"
  echo "Applied $fms_patch"
fi

if [ ! -d "build/fms" ]; then
  mkdir -p build/fms/
  (cd build/fms; rm -f path_names; \
  ../../src/mkmf/bin/list_paths -l ../../src/FMS; \
  ../../src/mkmf/bin/mkmf -t $workdir/Scripts/OM4/monsoon-gnu.mk -p libfms.a -c "-Duse_libMPI -Duse_netCDF" path_names)

  (cd build/fms/; source ../env; make NETCDF=3 REPRO=1 libfms.a -j)
fi

cd $workdir/MOM6-examples

if [ ! -d "build/$proj" ]; then
  mkdir -p build/$proj/
  (cd build/$proj/; rm -f path_names; \
  ../../src/mkmf/bin/list_paths -l ./ ../../src/MOM6/config_src/{infra/FMS1,memory/dynamic_nonsymmetric,drivers/FMS_cap,external} ../../src/SIS2/config_src/dynamic ../../src/MOM6/src/{*,*/*}/ ../../src/{atmos_null,coupler,land_null,ice_param,icebergs/src,SIS2,FMS/coupler,FMS/include}/)
  (cd build/$proj/; \
  ../../src/mkmf/bin/mkmf -t $workdir/Scripts/OM4/monsoon-gnu.mk -o '-I../fms' -p $proj -l '-L../fms -lfms' -c '-Duse_AM3_physics -D_USE_LEGACY_LAND_' path_names )

  (cd build/$proj/; source ../env; make REPRO=1 $proj -j)
fi
