#!/usr/bin/env python3
"""Add NEMO 4.2 closed-sea masks to a domain_cfg.nc that only has the 4.0 `closea_mask`.

Every closed sea in closea_mask (values 1..N) is set up for 'glo' treatment:
its net E-P-R is removed each time step and spread over the whole open ocean.

Usage: add_closea_42.py domain_cfg.nc     (modifies the file in place; work on a copy)
"""
import sys
import numpy as np
import netCDF4 as nc

d = nc.Dataset(sys.argv[1], 'a')
cm = np.ma.filled(d['closea_mask'][:], 0).squeeze().astype('i4')
cm[cm > 1000] = 0                                   # guard against fill values
ocean = np.ma.filled(d['bottom_level'][:], 0).squeeze() > 0

masks = {
    'mask_opensea':  (ocean & (cm == 0)).astype('i4'),   # 1 over the open ocean
    'mask_csundef':  np.zeros_like(cm),                   # no undefined closed seas
    'mask_csglo':    np.where(ocean, cm, 0),              # source: closed-sea ids
    'mask_csgrpglo': np.where(ocean, np.maximum(cm, 1), 0),  # group 1 + whole open ocean = target
    'mask_csrnf':    np.zeros_like(cm),
    'mask_csgrprnf': np.zeros_like(cm),
    'mask_csemp':    np.zeros_like(cm),
    'mask_csgrpemp': np.zeros_like(cm),
}
if cm.max() > 1:
    sys.exit('closea_mask has >1 closed sea; mask_csgrpglo needs one group per sea - edit the script')

dims = d['closea_mask'].dimensions
for name, arr in masks.items():
    v = d[name] if name in d.variables else d.createVariable(name, 'i4', dims)
    v[:] = arr.reshape(v.shape)
    print(f'{name:14s} sum={int(arr.sum())}')
d.close()
