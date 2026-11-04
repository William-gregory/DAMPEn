import os
import sys
import glob
import argparse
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

def get(gi, m, name):
    return gi.get(f'cell{m}_{name}')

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

### OPTIONS ###
def noise_arg(text):
    """One standard deviation [cm], or 12 comma-separated values (Jan..Dec)."""
    try:
        vals = [float(v) for v in text.split(',')]
    except ValueError:
        raise argparse.ArgumentTypeError(f"not a number or comma-separated list: {text!r}")
    if len(vals) not in (1, 12) or min(vals) <= 0:
        raise argparse.ArgumentTypeError(f"give 1 or 12 positive values (cm), got {len(vals)}: {text!r}")
    return vals

def noise_var(vals, dates):
    """Error variance [m2] for the weekly-mean observation: the monthly variances averaged over
    the days in the window, so a week spanning two months gets a weighted mix."""
    if len(vals) == 1:
        return (vals[0] / 100.0)**2
    return float(np.mean([(vals[dt.month - 1] / 100.0)**2 for dt in dates]))

parser = argparse.ArgumentParser(description='Weekly perfect-model EAKF for OM4/SIS2 snow parameters')
parser.add_argument('--locrad', type=float, default=0.06,
                    help='Gaspari-Cohn cutoff radius in radians (half-width = locrad/2), used for any '
                         'variable group without its own radius below')
parser.add_argument('--locrad_params', type=float, default=None,
                    help='cutoff radius [rad] for Ks and rho (default: --locrad)')
parser.add_argument('--locrad_state', type=float, default=None,
                    help='cutoff radius [rad] for h_ice, h_snow and the freeboard obs-equivalents '
                         'in joint mode (default: --locrad)')
parser.add_argument('--obs_noise', type=noise_arg, default=[5.0],
                    help='observation error standard deviation assumed by the filter (R) in cm: '
                         'one value, or 12 comma-separated monthly values (Jan..Dec)')
parser.add_argument('--true_noise', type=noise_arg, default=[5.0],
                    help='standard deviation of the synthetic noise added to the truth in cm: '
                         'one value, or 12 comma-separated monthly values (Jan..Dec)')
parser.add_argument('--period', choices=['year-round', 'winter'], default='year-round',
                    help="'winter': no assimilation when the analysis date is in May-September")
parser.add_argument('--update', choices=['joint', 'parameters'], default='joint',
                    help="'joint': Ks, rho, h_ice, h_snow; 'parameters': Ks and rho only")
args = parser.parse_args()
locrad_params = args.locrad if args.locrad_params is None else args.locrad_params
locrad_state  = args.locrad if args.locrad_state  is None else args.locrad_state

print("Starting DA!",datetime.now())
print("Options: locrad_params=%g rad, locrad_state=%g rad, obs_noise=%s cm, true_noise=%s cm, period=%s, update=%s"
      % (locrad_params, locrad_state, ','.join('%g' % v for v in args.obs_noise), ','.join('%g' % v for v in args.true_noise),
         args.period, args.update))

### CURRENT MODEL TIME ###
y,m,d = np.genfromtxt('coupler.res',skip_header=1)[1,:3].astype(np.int32)
if args.period == 'winter' and 5 <= m <= 9:
    print("Analysis date %04d-%02d-%02d is outside the winter period (May-September), exiting..."
          % (y, m, d), datetime.now())
    sys.exit(0)
dates = [datetime(y,m,d)+timedelta(days=x) for x in range(-7,0)]
years = sorted({dt.year for dt in dates})
obs_files = [f'/data/users/william.gregory.ext/Larm_CS2/uit_cryosat2_L2_OM4grid_{yr}.nc' for yr in years]

### FILES ###
grid = xr.open_dataset('/data/users/william.gregory.ext/OM4_1deg_JRA55_spinup/history/ice.static.nc') #model grid
lon = grid.GEOLON.to_numpy()
lat = grid.GEOLAT.to_numpy()
ice_restarts = sorted(glob.glob('ice_model.res.ens_*'))
ice_history = sorted(glob.glob('../*ice_weekly.ens_*.nc'))
assert len(ice_history) == len(ice_restarts) == 30, (ice_history, ice_restarts)
hist = xr.open_mfdataset(ice_history, concat_dim='ens', combine='nested',
                       decode_times=False).isel(time=0)
rst_ds = xr.open_mfdataset(ice_restarts, concat_dim='ens', combine='nested',
                       decode_times=False)
rst = rst_ds.isel(Time=0)[['Ks_snow', 'rho_snow', 'h_ice', 'h_snow', 'part_size']].load()
rst_ds.close()                                        # restarts are rewritten below
hist['rho_snow'] = (hist['siconc'].dims, rst['rho_snow'].data)
prior = H(hist)
nmembers, xT, yT = prior.ens.shape[0], prior.xT.shape[0], prior.yT.shape[0]

# ice and snow mass per unit ice area at the end of the window (restart time)
ps     = rst['part_size'].isel(cat0=slice(1, None)).rename({'cat0': 'cat'}).assign_coords(cat=rst['cat'])   # pair by position: cat0 is 1..6, cat is 1..5
conc   = ps.sum('cat')
m_ice  = ((rst['h_ice']  * ps).sum('cat') / conc).where(conc > 0)
m_snow = ((rst['h_snow'] * ps).sum('cat') / conc).where(conc > 0)

### PARAMETERS ###
assim_var = 'radar_freeboard'

loc_dir = '/data/users/william.gregory.ext/EAKF_misc'
if not os.path.exists(loc_dir):
    os.makedirs(loc_dir)
obs = xr.open_mfdataset(obs_files, concat_dim='time', combine='nested').reindex(time=dates).mean('time')
obs_lon = ((lon.copy() + 180) % 360) - 180
obs_lat = lat.copy()
obs_data = np.full(obs_lon.shape, np.nan)
sample_locs = ~np.isnan(obs[assim_var].to_numpy())
truth = prior['F_radar'].isel(ens=0).to_numpy()
obs_data[sample_locs] = truth[sample_locs]
obs_data = obs_data.ravel()
if not np.all(np.isnan(obs_data)):
    obs_var  = noise_var(args.obs_noise, dates)       # R used by the filter [m2]
    true_var = noise_var(args.true_noise, dates)      # variance of the synthetic noise [m2]
    print("This window: R = (%.2f cm)^2, synthetic noise = (%.2f cm)^2"
          % (100 * np.sqrt(obs_var), 100 * np.sqrt(true_var)))

    obs_data = obs_data + \
            np.random.normal(0, np.sqrt(true_var), obs_data.shape) #add noise to truth to simulate observations
    prior = prior.isel(ens=slice(1,None)) #first member is our truth

    def load_grid_info(radius):
        loc_fp = loc_dir+'/gridinfo_OM4grid_locrad'+str(radius)+'.pkl'
        if not os.path.exists(loc_fp):
            preprocess(lon,lat,obs_lon,obs_lat,radius,loc_fp)
        with open(loc_fp, 'rb') as f:
            return pickle.load(f)

    gi_params = load_grid_info(locrad_params)
    gi_state  = gi_params if locrad_state == locrad_params else load_grid_info(locrad_state)

    obs_lonr = obs_lon.ravel()
    obs_latr = obs_lat.ravel()

    N = nmembers - 1 #minus 1 because we are using the truth as a member of the ensemble
    prior_obs = prior['F_radar'].to_numpy().reshape(N,xT*yT)
    prior_lnKs = np.log(rst['Ks_snow'].isel(ens=slice(1,None)).to_numpy().reshape(N,xT*yT))
    prior_lnrho = np.log(rst['rho_snow'].isel(ens=slice(1,None)).to_numpy().reshape(N,xT*yT))
    sd_prior = [x.std(axis=0, ddof=1) for x in (prior_lnKs, prior_lnrho)]

    # ice/snow mass state (log space, so rescaling keeps them positive); NaN where a member has no ice,
    # which leaves that column NaN through the update and the cell is then not rescaled
    mi_floor, ms_floor = 10.0, 1.0                    # kg m-2 per ice area (~1 cm ice, ~3 mm snow)
    prior_mi = m_ice.isel(ens=slice(1,None)).to_numpy().reshape(N,xT*yT)
    prior_ms = m_snow.isel(ens=slice(1,None)).to_numpy().reshape(N,xT*yT)
    lnmi_b = np.log(np.maximum(prior_mi, mi_floor))
    lnms_b = np.log(np.maximum(prior_ms, ms_floor))
    lnmi, lnms = lnmi_b.copy(), lnms_b.copy()

    # variables grouped by localisation radius. The freeboard obs-equivalents are mostly set by the
    # ice and snow mass, so in joint mode they follow the state radius; with parameters only, the
    # parameter radius.
    if args.update == 'joint':
        groups = [(gi_params, [prior_lnKs, prior_lnrho]),
                  (gi_state,  [lnmi, lnms, prior_obs])]
    else:
        groups = [(gi_params, [prior_lnKs, prior_lnrho, prior_obs])]
    for m in range(len(obs_data)):
        trim = get(gi_params, m, 'trim')                # nearest model cell: the same in every pickle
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

        # localised regression onto the state, each group with its own radius
        ha = priorH - priorH.mean()
        for gi, variables in groups:
            halo = np.atleast_1d(get(gi, m, 'halo'))
            W    = np.atleast_1d(get(gi, m, 'locMatrix'))
            for k in variables:
                X   = k[:, halo]
                cov = W * ((X - X.mean(axis=0)).T @ ha) / (N - 1)
                k[:, halo] = X + (cov / hvar)[None, :] * obs_inc[:, None]

    #Inflate the ensemble (parameters only; the model regenerates mass spread)
    alpha = 0.7
    prior_lnKs  = spread_floor(rtps(prior_lnKs,  sd_prior[0], alpha), 0.5 * 0.30)   # half the initial sigma_log(Ks)
    prior_lnrho = spread_floor(rtps(prior_lnrho, sd_prior[1], alpha), 0.5 * 0.12)   # half the initial sigma_log(rho)

    # bounds in physical units, applied in log space
    lnKs  = np.clip(prior_lnKs,  np.log(0.05), np.log(1.0))
    lnrho = np.clip(prior_lnrho, np.log(150.), np.log(550.))

    post_Ks  = np.exp(lnKs)
    post_rho = np.exp(lnrho)

    joint = args.update == 'joint'

    # multiplicative mass factors, applied to every category of a cell (enthalpy and salinity are
    # per kg, so temperatures are unchanged; part_size is left alone). No change where a member has
    # no ice, or less mass than the floor; capped at a factor of 2 per cycle to avoid shocks.
    if joint:
        with np.errstate(invalid='ignore', over='ignore'):
            fac_i = np.exp(lnmi - lnmi_b)
            fac_s = np.exp(lnms - lnms_b)
            fac_i = np.where(np.isfinite(fac_i) & (prior_mi > mi_floor), np.clip(fac_i, 0.5, 2.0), 1.0)
            fac_s = np.where(np.isfinite(fac_s) & (prior_ms > ms_floor), np.clip(fac_s, 0.5, 2.0), 1.0)
        for name, fac in (('ice', fac_i), ('snow', fac_s)):
            lf = np.abs(np.log(fac))
            upd = lf > 0
            if upd.any():
                print("%s factors: n=%d, mean|ln f|=%.4f, p99=%.4f, max=%.4f, at cap=%.2f%%" %
                      (name, upd.sum(), lf[upd].mean(), np.percentile(lf[upd], 99), lf[upd].max(),
                       100 * np.mean(lf[upd] >= np.log(2.0) - 1e-6)))

    for member,file in enumerate(ice_restarts[1:]):
        with netCDF4.Dataset(file, 'r+') as nc:
            for name, field in (('rho_snow', post_rho), ('Ks_snow', post_Ks)):
                var = nc.variables[name]
                var[...] = field[member].reshape(var.shape)
                if 'checksum' in var.ncattrs():
                    var.delncattr('checksum')
            for name, fac in ((('h_ice', fac_i), ('h_snow', fac_s)) if joint else ()):
                var = nc.variables[name]              # (Time, cat, lath, lonh)
                var[...] = var[...] * fac[member].reshape(yT, xT)[None, None, :, :]
                if 'checksum' in var.ncattrs():
                    var.delncattr('checksum')
    print("Finished DA!",datetime.now())
else:
    print("No observations found, exiting...",datetime.now())
