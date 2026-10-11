### Data Assimilation and Machine learning for online Parameter Estimation (DAMPEn)

This is the main repo for the Marie Skłodowska-Curie Actions (MSCA)-funded [DAMPEn](https://circabc.europa.eu/ui/group/9a4230a6-2769-4067-b136-3e238ae65fa6/library/775b3131-8f5d-400c-91aa-79996c205a3e/details) project. DAMPEn seeks to develop a new framework for sea ice model physics parameter estimation (PE) using large-scale remote sensing observations and AI. 

This PE framework is being developed and tested across two 1-degree horizontal resolution global ocean-sea-ice models, MOM6-SIS2 (OM4) and NEMO-SI3 (eORCA1). This README provides instructions of how to configure and run numerical simulations on the Princeton Stellar HPC and the UK Met Office / NERC Monsoon HPC. However, the scripts can be configured (with a bit of effort) to run on other systems.

## Stellar

The first step is to clone the repo

    cd /scratch/cimes/$USER
    git clone https://github.com/William-gregory/DAMPEn.git

### Compiling and Running OM4

#### Compile
The compile script `Stellar/OM4/compile_OM4.sh` clones the MOM6-SIS2 source code from GFDL's [MOM6-examples](https://github.com/NOAA-GFDL/MOM6-examples) repo and then swaps out the SIS2 source code for the [M2LInES fork](https://github.com/m2lines/SIS2) (where machine learning model infrastructure has already been implemented into SIS2). You can assign a name for the compiled code by changing the `proj` variable in the compile script. Note that this compile script is specific to the Princeton Stellar HPC, so the `build/env` will need to be updated to reflect available modules on your HPC. Similarly, the compile script also calls a modified `mkmf` template for Stellar. You may need to change this or use a different template found in `MOM6-examples/src/mkmf/templates`, depending on which fortran compilers are available on your HPC.

Once you have figured out the correct environment, you can simply execute:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/OM4
    chmod 777 compile_OM4.sh
    find . -type f -exec sed -i "s/wg4031/$USER/g" {} +
    ./compile_OM4.sh

#### Prepare Initial Conditions
The input data files, including coordinate information, `MOM_input` and `SIS_input` files are all saved in `Input_Data/OM4`. To download and generate the World Ocean Atlas (WOA) initial conditions you just need to execute the following:

    cd /scratch/cimes/$USER/DAMPEn/INITIAL_CONDITIONS/WOA/
    chmod 777 download_WOA.sh
    sed -i "s/wg4031/$USER/g" *
    ./download_WOA.sh

    # Need to create a new conda environment
    module load anaconda3/2026.7
    conda init

    ## after conda init you need to add `export NETRC=~/.netrc_conda` to ~/.bashrc and then 
    ## relaunch your terminal. Then create the conda environment:
    conda env create -f /scratch/cimes/$USER/DAMPEn/INITIAL_CONDITIONS/WOA/conda_env.yaml 
    conda activate dampen

    python create_initial_conditions_MOM6.py

Here we download the `decav71A0` WOA temperature and salinity data, which is a seasonal climatology over the period 1971-2000. The python script is borrowed from the National Oceanography Centre (NOC) [Near-Present-Day Repo](https://github.com/NOC-MSM/NOC_Near_Present_Day) (described below). This script combines all WOA data, converts to TEOS-10 and then conservatively remaps to the MOM6 1-degree ocean grid (horizontal and vertical).

#### Prepare Forcing Data
Simulations are run with prescribed atmospheric forcing from JRA-55do reanalysis. First, we need to download the necessary files. This can be done by executing the script `FORCING/JRA/download_JRA55do.py` in the following way:

    cd /scratch/cimes/$USER/DAMPEn/FORCING/JRA
    sed -i "s/wg4031/$USER/g" *
    python download_JRA55do.py \
        --variables huss,prra,prsn,psl,rlds,rsds,tas,uas,vas,friver,licalvf \
        --start-year 1958 \
        --end-year 2024 \
        --output raw

This may take some time to download. Ensure the `output` directory is somewhere with sufficient storage (i.e., not `$HOME`). Once the download is finished, we need to pad the time axis of each forcing file. For example, the forcing file for 1960 starts at 1960-01-01T00:00:00 and ends at 1960-12-31T21:00:00. The script `FORCING/JRA/pad.sh` will therefore pad this file so that its first time sample is 1959-12-31T21:00:00 and its last time sample is 1961-01-01T00:00:00. For 1958, because we have no 1957 file to get the last time sample, the script copies 1958-01-01T00:00:00 and gives it a time index of 1957-12-31T21:00:00 (hence the first two samples of the 1958 file are identical). The script also strips out variable attributes as these can trip-up fms and lead to `VAR ATT too long` FATAL errors. 

To execute the padding script, simply do:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/OM4/preprocessing
    chmod 777 pad_JRA.sh
    ./pad_JRA.sh

Note that `pad_JRA.sh` also regrids the `friver` and `licalvf` data using the `runoff-regrid` package from [FRE-NCtools](https://github.com/NOAA-GFDL/MOM6-examples). This does a conservative mapping from the JRA 0.25 grid, to the OM4 1deg grid.

#### Run a spin-up simulation
Now that we have the forcing data and initial conditions, we can run a spin-up simulation by executing the slurm job script:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/OM4/simulations
    sbatch OM4_1deg_JRA55_spinup

This is a 12-year simulation from 1958-1970. This provides sufficient time for spin-up of sea ice volume. Note that this simulation does not use salinity restoring.

#### Run a reference simulation
The reference simulation is effectively just a continuation of the spin-up, but I have configured them as separate jobs so that we can save more sea ice diagnostics (to preserve disk space, the spin-up run only saves sea ice concentration, thickness, and SST). The reference run is therefore initialized from the 1970-01-01 restart from the spin-up simulation and runs from 1970-2023. Execute by:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/OM4/simulations
    sbatch OM4_1deg_JRA55_reference

### Compiling and Running NEMO-SI3

#### Compile
The script `Stellar/NEMO-SI3/compile_NPD.sh` clones the NOC [Near-Present-Day Repo](https://github.com/NOC-MSM/NOC_Near_Present_Day) repo, which itself clones version 4.2 of NEMO. The compile script also builds a series of environment files specific to Stellar. These will need changing depending on the HPC.

    cd /scratch/cimes/$USER/DAMPEn/Stellar/NEMO-SI3/
    chmod 777 compile_NPD.sh
    find . -type f -exec sed -i "s/wg4031/$USER/g" {} +
    ./compile_NPD.sh

#### Prepare Initial Conditions
There are several input files which are needed to run NEMO-SI3 in eORCA1 configuration. These include:

    - domain_cfg.nc (grid definition)
    - shlat2d.nc (coastal/lateral friction)
    - goutorbe_1x1_0360_eORCA1_v2.2x.nc (geothermal heating)
    - eORCA1_runoff_GO6_icb.nc (river runoff and ice-shelf calving)
    - eddy_viscosity_3D.nc (for lateral momentum/tracer mixing scheme)
    - bfr_coef.nc (for ocean bottom drag)
    - zdfiwm_forcing_eORCA1.nc (for internal wave-driven mixing)
    - weights_JRA_eORCA1_bicub.nc (regridding weights for JRA55)
    - weights_JRA_eORCA1_bilin.nc (regridding weights for JRA55)
    - merged_ESACCI_BIOMER4V1R1_CHL_eORCA1.nc (chlorophyll concentration for ocean shortwave pen)

Unfortunately these are too big to host on GitHub. I will eventually put these on zenodo, but in the mean time, please email me at william.gregory@ucl.ac.uk and I can share upon request.

For the initial conditions, I make use of the same `decav71A0` WOA temperature and salinity data that was used for OM4. We just need to execute the python script which regrids the raw data to the eORCA1 grid.

    cd /scratch/cimes/$USER/DAMPEn/Stellar/NEMO-SI3/preprocessing
    python create_initial_conditions_eORCA1.py


#### Prepare Forcing Data
We are going to use the same JRA forcing data for our NEMO-SI3 simulation, so if you have already done the downloading and padding step above then you don't need to run that again. However, what you will need to do is regrid the `friver` and `licalvf` files to the eORCA grid. For this, we are going to follow something similar to what we did previously in FRE-NCtools, but our own python implementation, and we are just going to regrid the files that are already on the OM4 1-degree grid to the eORCA1 grid. To do this:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/NEMO-SI3/preprocessing
    python regrid_eORCA1.py

Note here that there is a file `ocean.static.nc`, which is used to get the OM4 grid cell area. If you have already run the OM4 spinup (or reference) simulation, then you should have that file in any one of the tar files within `/scratch/cimes/$USER/OM4_1deg_JRA55_spinup/history/`. We also need to generate a river-mouth mask for eORCA1, which we produce from the regridded `friver` data:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/NEMO-SI3/preprocessing
    python make_socoeff_eORCA1.py

Finally, NEMO expects total precipitation (frozen + liquid) as well as frozen. It then backs out the liquid fraction. Therefore, we need to sum `prra` and `prsn` to get a new `ptot` variable. For this, execute:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/NEMO-SI3/preprocessing
    ./ptot.sh

#### Run a spin-up simulation
Now that we have the forcing data and initial conditions, we can run a spin-up simulation by executing the slurm job script:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/NEMO-SI3/simulations
    sbatch eORCA1_JRA55_spinup

This is a 12-year simulation from 1958-1970. This is designed to be as consistent to the OM4 spinup as possible, using the same forcing and the same WOA initial conditions. The sea ice initial conditions in both are from a cold-start (zero sea ice).

#### Run a reference simulation
The reference simulation is effectively just a continuation of the spin-up, but I have configured them as separate jobs so that we can save more sea ice diagnostics (to preserve disk space, the spin-up run only saves sea ice concentration, thickness, and SST). The reference run is therefore initializsed from the 1970-01-01 restart from the spin-up simulation and runs from 1970-2023. Execute by:

    cd /scratch/cimes/$USER/DAMPEn/Stellar/NEMO-SI3/simulations
    sbatch eORCA1_JRA55_reference


## Monsoon
Compiling and running on Monsoon requires some modifications to the Stellar workflow including some manual hacks, because Monsoon's firewall prevents outbound connections to several addresses, including `gitlab.com` (for MEDUSA) and `esgf` (for downloading JRA).

The first step is to clone the repo

    cd $DATADIR
    git clone https://github.com/William-gregory/DAMPEn.git

### Compiling and Running OM4

#### Compile
Compiling OM4 is straightfoward and can be done by

    cd $DATADIR/DAMPEn/Monsoon/OM4
    chmod 777 compile_OM4.sh
    find . -type f -exec sed -i "s/william\.gregory\.ext/$USER/g" {} +
    ./compile_OM4.sh

Note here that the environment is different to Stellar as on Stellar we compiled the code using Intel compilers, while on Monsoon we use `gnu`. I therefore made a new make template in `Scripts/OM4/monsoon-gnu.mk`. This is all to say that if you run simulations on Stellar and compare them to simulations run on Monsoon, they will not bit-wise reproduce.

#### Prepare Initial Conditions
Same as on Stellar, to download and generate the World Ocean Atlas (WOA) initial conditions you just need to execute the following:

    cd $DATADIR/DAMPEn/INITIAL_CONDITIONS/WOA/
    chmod 777 download_WOA.sh
    sed -i "s/william.gregory.ext/$USER/g" *
    ./download_WOA.sh

    # Need to create a new conda environment
    module load conda
    conda init
    
    ## after conda init you need to add `export NETRC=~/.netrc_conda` to ~/.bashrc and then 
    ## relaunch your terminal. Then create the conda environment:
    conda env create -f $DATADIR/DAMPEn/INITIAL_CONDITIONS/WOA/conda_env.yaml 
    conda activate dampen

    python $DATADIR/DAMPEn/Monsoon/OM4/preprocessing/create_initial_conditions_MOM6.py

Alternatively, if you had already generated the initial condition files on Stellar, you can just copy these over to Monsoon manually.

#### Prepare Forcing Data
As I mentioned earlier, Monsoon blocks outbound communication with `esgf`, so it is not possible to download JRA data directly to Monsoon. However, all variables except `licalvf` already exist in a shared directory `/common/share/monsoon_ancils_nemo/SBC/JRA55/`; this includes `ptot` (named as `precip`). To execute the padding and regridding of `friver` to the OM4 grid, you can run:

    cd $DATADIR/DAMPEn/Monsoon/OM4/preprocessing
    chmod 777 pad_JRA.sh
    ./pad_JRA.sh

You will need to either copy your `licalvf` data over from Stellar or download them to your local machine and upload to Monsoon manually.

#### Run a spin-up simulation
Now that we have the forcing data and initial conditions, we can run a spin-up simulation by executing the pbs job script:

    cd $DATADIR/DAMPEn/Monsoon/OM4/simulations
    qsub OM4_1deg_JRA55_spinup

#### Run a reference simulation
As before, the reference run is initialized from the 1970-01-01 restart from the spin-up simulation and runs from 1970-2023. Execute by:

    cd $DATADIR/DAMPEn/Monsoon/OM4/simulations
    qsub OM4_1deg_JRA55_reference


### Compiling and Running NEMO-SI3

#### Compile
The script `Monsoon/NEMO-SI3/compile_NPD.sh` has been configured to run on Monsoon.

    cd /$DATADIR/DAMPEn/Monsoon/NEMO-SI3/
    chmod 777 compile_NPD.sh
    find . -type f -exec sed -i "s/wg4031/$USER/g" {} +
    ./compile_NPD.sh

#### Prepare Initial Conditions
Many of the eORCA1 input files do exist on Monsoon in the `/common` directory. However, many have inconsistent domains (some are padded across the Arctic bipolar fold). Again, please email me at william.gregory@ucl.ac.uk for these files.

To generate the WOA initial conditions on the eORCA1 grid, execute:

    # make sure you have configured your python environment (see Monsoon OM4 setup above)
    cd $DATADIR/DAMPEn/Monsoon/NEMO-SI3/preprocessing
    python create_initial_conditions_eORCA1.py


#### Prepare Forcing Data
We are going to use the same JRA forcing data for our NEMO-SI3 simulation, so if you have already done the downloading and padding step above then you don't need to run that again. However, what you will need to do is regrid the `friver` and `licalvf` files to the eORCA grid. For this, we are going to follow something similar to what we did previously in FRE-NCtools, but our own python implementation, and we are just going to regrid the files that are already on the OM4 1-degree grid to the eORCA1 grid. To do this:

    cd $DATADIR/DAMPEn/Monsoon/NEMO-SI3/preprocessing
    python regrid_eORCA1.py

Note here that there is a file `ocean.static.nc`, which is used to get the OM4 grid cell area. If you have already run the OM4 spinup (or reference) simulation, then you should have that file in any one of the tar files within `$DATADIR/OM4_1deg_JRA55_spinup/history/`. We also need to generate a river-mouth mask for eORCA1, which we produce from the regridded `friver` data:

    cd $DATADIR/DAMPEn/Monsoon/NEMO-SI3/preprocessing
    python make_socoeff_eORCA1.py

Finally, NEMO expects total precipitation (frozen + liquid) as well as frozen. It then backs out the liquid fraction. Therefore, we need to sum `prra` and `prsn` to get a new `ptot` variable. For this, execute:

    cd $DATADIR/DAMPEn/Monsoon/NEMO-SI3/preprocessing
    ./ptot.sh

#### Run a spin-up simulation
Now that we have the forcing data and initial conditions, we can run a spin-up simulation by executing the pbs job script:

    cd $DATADIR/DAMPEn/Monsoon/NEMO-SI3/simulations
    qsub eORCA1_JRA55_spinup

#### Run a reference simulation
As before, the reference run is initialized from the 1970-01-01 restart from the spin-up simulation and runs from 1970-2023. Execute by:

    cd $DATADIR/DAMPEn/Monsoon/NEMO-SI3/simulations
    qsub eORCA1_JRA55_reference