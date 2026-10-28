import os
import glob
import numpy as np
import xarray as xr
import netCDF4
import pickle
from global_land_mask import globe
from datetime import datetime,timedelta
from sklearn.metrics.pairwise import haversine_distances

def rtps(xa, sd_b, alpha):
    mean = xa.mean(axis=0)
    xp   = xa - mean
    sd_a = xp.std(axis=0, ddof=1)
    fac  = np.where(sd_a > 0, 1 + alpha * (sd_b - sd_a) / sd_a, 1.0)
    return mean + xp * fac

def spread_floor(x, sd_min):
    mean = x.mean(axis=0)
    xp   = x - mean
    sd   = xp.std(axis=0, ddof=1)
    fac  = np.where((sd > 0) & (sd < sd_min), sd_min / sd, 1.0)
    return mean + xp * fac

def get(m, name):
    return grid_info.get(f'cell{m}_{name}')

def preprocess(lon_mod,lat_mod,lon_obs,lat_obs,localization_radius=0.06,save='./grid_locs.pkl'):
    """
    pad the domain of the prior state variables and observations
    to appropriately handle the chosen localization distance.
    Then compute the localization matrix for this padded domain.

    Return the padded state variables, observations and
    localization matrix, and the indices of the original (unpadded) domain 
    """
    xT,yT = lon_obs.shape
    grid_info = {}
    
    mod_pos = np.deg2rad([lat_mod.ravel(),lon_mod.ravel()]).T
    m = 0
    for ix in range(xT):
        for jx in range(yT):
            if globe.is_ocean(lat_obs[ix,jx],lon_obs[ix,jx]):
                obs_pos = np.deg2rad([lat_obs[ix,jx],lon_obs[ix,jx]])[None]
                D = np.squeeze(haversine_distances(obs_pos,mod_pos))
                mod_loc = np.where(D==np.min(D))[0][0]
                halo = np.squeeze(np.where(D<=localization_radius))
                D = D[halo]
                W = np.copy(D)
                ratio = D/(localization_radius/2)
                cond1 = ratio<=1
                cond2 = ((ratio>1) & (ratio<=2))
                W[cond1] = -(ratio[cond1]**5) / 4 + ratio[cond1]**4 / 2 + 5 * ratio[cond1]**3 / 8 - 5 * ratio[cond1]**2 / 3 + 1
                W[cond2] = ratio[cond2]**5 / 12 - ratio[cond2]**4 / 2 + 5 * ratio[cond2]**3 / 8 + 5 * ratio[cond2]**2 / 3 - 5 * ratio[cond2] + 4 - 2 / 3 / ratio[cond2]
                W[D==0] = 1
                W[D>localization_radius] = 0

                grid_info['cell'+str(m)+'_locMatrix'] = W
                grid_info['cell'+str(m)+'_halo'] = halo
                grid_info['cell'+str(m)+'_trim'] = mod_loc
            
            m += 1
    
    with open(save, 'wb') as f:
        pickle.dump(grid_info, f)

def H(ds):
    rho_i, rho_w = 905.0, 1030.0                      # SIS2 RHO_ICE, RHO_OCEAN
    
    conc = ds['siconc']
    ice = conc > 0.15                                 # or a higher threshold to mimic product masking
    
    m_i = ds['simass'] / conc       # kg m-2 per unit ice area
    m_s = ds['sisnmass'] / conc
    rho_s = ds['rho_snow']                            # 2-D, kg m-3
    
    h_s   = m_s / rho_s                               # snow depth (m)
    ds['F_ice'] = m_i / rho_i - (m_i + m_s) / rho_w         # ice freeboard (m)
    
    #c_cs  = 1.28                                      # Kwok (2014), as in Lawrence et al. (2018) ...
    c_cs = (1 + 0.51 * rho_s / 1000.0)**1.5         # ... or density-dependent
    ds['F_radar'] = (ds['F_ice'] - h_s * (c_cs - 1)).where(ice)
    return ds

print("Starting DA!",datetime.now())
### FILES ###
grid = xr.open_dataset('/data/users/william.gregory.ext/OM4_1deg_JRA55_spinup/history/ice.static.nc') #model grid
lon = grid.GEOLON.to_numpy()
lat = grid.GEOLAT.to_numpy()
ice_restarts = sorted(glob.glob('ice_model.res.ens_*'))
ice_history = sorted(glob.glob('../*ice_weekly.ens_*.nc'))
hist = xr.open_mfdataset(ice_history, concat_dim='ens', combine='nested',
                       decode_times=False).isel(time=0)
rst = xr.open_mfdataset(ice_restarts, concat_dim='ens', combine='nested',
                       decode_times=False).isel(Time=0)
hist['rho_snow'] = (hist['siconc'].dims, rst['rho_snow'].data)
prior = H(hist)
nmembers, xT, yT = prior.ens.shape[0], prior.xT.shape[0], prior.yT.shape[0]

### CURRENT MODEL TIME ###
y,m,d = np.genfromtxt('coupler.res',skip_header=1)[1,:3].astype(np.int32)
dates = [datetime(y,m,d)+timedelta(days=x) for x in range(-7,0)]
years = sorted({dt.year for dt in dates})
obs_files = [f'/data/users/william.gregory.ext/Larm_CS2/uit_cryosat2_L2_OM4grid_{yr}.nc' for yr in years]


### PARAMETERS ###
localization_radius = 0.06 #radians
assim_var = 'radar_freeboard'

loc_fp = '/data/users/william.gregory.ext/EAKF_misc/gridinfo_OM4grid_locrad'+str(localization_radius)+'.pkl'
if not os.path.exists('/data/users/william.gregory.ext/EAKF_misc'):
    os.makedirs('/data/users/william.gregory.ext/EAKF_misc')
obs = xr.open_mfdataset(obs_files, concat_dim='time', combine='nested').reindex(time=dates).mean('time')
obs_lon = ((lon.copy() + 180) % 360) - 180
obs_lat = lat.copy()
obs_data = np.full(obs_lon.shape, np.nan)
sample_locs = ~np.isnan(obs[assim_var].to_numpy())
truth = prior['F_radar'].isel(ens=0).to_numpy()
obs_data[sample_locs] = truth[sample_locs]
obs_data = obs_data.ravel()
if not np.all(np.isnan(obs_data)):
    obs_var = 0.0025

    obs_data = obs_data + \
            np.random.normal(0, np.sqrt(obs_var), obs_data.shape) #add noise to truth to simulate observations
    prior = prior.isel(ens=slice(1,None)) #first member is our truth

    if os.path.exists(loc_fp):
        with open(loc_fp, 'rb') as f:
            grid_info = pickle.load(f)
    else:
        preprocess(lon,lat,obs_lon,obs_lat,localization_radius,loc_fp)
        with open(loc_fp, 'rb') as f:
            grid_info = pickle.load(f)

    obs_lonr = obs_lon.ravel()
    obs_latr = obs_lat.ravel()

    N = nmembers - 1 #minus 1 because we are using the truth as a member of the ensemble
    prior_obs = prior['F_radar'].to_numpy().reshape(N,xT*yT)
    prior_lnKs = np.log(rst['Ks_snow'].isel(ens=slice(1,None)).to_numpy().reshape(N,xT*yT))
    prior_lnrho = np.log(rst['rho_snow'].isel(ens=slice(1,None)).to_numpy().reshape(N,xT*yT))
    sd_prior = [x.std(axis=0, ddof=1) for x in (prior_lnKs, prior_lnrho)]
    state = [prior_lnKs, prior_lnrho, prior_obs]          # obs-equivalent updated too
    for m in range(len(obs_data)):
        trim = get(m, 'trim')
        if trim is None or not np.isfinite(obs_data[m]):
            continue                                  # land, or no obs in this bin

        priorH = prior_obs[:, trim].copy()
        if not np.all(np.isfinite(priorH)):
            continue                                  # model has no ice here in some member
        hvar = priorH.var(ddof=1)
        if hvar <= 0:
            continue

        # EAKF observation-space increment
        var_ratio = obs_var / (hvar + obs_var)
        new_mean  = var_ratio * (priorH.mean() + hvar * obs_data[m] / obs_var)
        obs_inc   = np.sqrt(var_ratio) * (priorH - priorH.mean()) + new_mean - priorH

        # localised regression onto the state
        halo = np.atleast_1d(get(m, 'halo'))
        W    = np.atleast_1d(get(m, 'locMatrix'))
        ha   = priorH - priorH.mean()
        for k in state:
            X   = k[:, halo]
            cov = W * ((X - X.mean(axis=0)).T @ ha) / (N - 1)
            k[:, halo] = X + (cov / hvar)[None, :] * obs_inc[:, None]

    #Inflate the ensemble
    alpha = 0.7
    prior_lnKs  = spread_floor(rtps(prior_lnKs,  sd_prior[0], alpha), 0.5 * 0.30)   # half the initial sigma_log(Ks)
    prior_lnrho = spread_floor(rtps(prior_lnrho, sd_prior[1], alpha), 0.5 * 0.12)   # half the initial sigma_log(rho)

    # bounds in physical units, applied in log space
    lnKs  = np.clip(prior_lnKs,  np.log(0.05), np.log(1.0))
    lnrho = np.clip(prior_lnrho, np.log(150.), np.log(550.))

    post_Ks  = np.exp(lnKs)
    post_rho = np.exp(lnrho)
    for member,file in enumerate(ice_restarts[1:]):
        with netCDF4.Dataset(file, 'r+') as nc:
            for name, field in (('rho_snow', post_rho), ('Ks_snow', post_Ks)):
                var = nc.variables[name]
                var[...] = field[member].reshape(var.shape)
                if 'checksum' in var.ncattrs():
                    var.delncattr('checksum')
    print("Finished DA!",datetime.now())
else:
    print("No observations found, exiting...",datetime.now())