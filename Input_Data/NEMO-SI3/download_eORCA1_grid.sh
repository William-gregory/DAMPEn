#!/bin/bash

wget -O eORCA1_zenodo.zip 'https://zenodo.org/records/14041098/files/data_repository.zip?download=1'
unzip eORCA1_zenodo.zip
rm -rf __MACOSX
mv data_repository/input_fields/domain_cfg.nc .
rm -rf data_repository
rm -f eORCA1_zenodo.zip