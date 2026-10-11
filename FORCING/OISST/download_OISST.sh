#!/bin/bash

### BEGIN DOWNLOAD OISST sst and sic data ###
if [ ! -d raw ]; then
  mkdir -p raw
  mkdir -p 4MOM6
  mkdir -p 4NEMO
fi

for i in {1981..2024}; do echo $i; wget https://downloads.psl.noaa.gov/Datasets/noaa.oisst.v2.highres/sst.day.mean.${i}.nc ; done
for i in {1981..2024}; do echo $i; wget https://downloads.psl.noaa.gov/Datasets/noaa.oisst.v2.highres/icec.day.mean.${i}.nc ; done

### END DOWNLOAD OISST ###

mv *.day.mean*.nc raw/.