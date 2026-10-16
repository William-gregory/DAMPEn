import numpy as np, xarray as xr, shutil

R = 6371.0  # km

def grf(lon, lat, L_km, rng, M=4000):
    """Unit-variance Gaussian random field with correlation exp(-d^2 / 2L^2) (d = chord distance),
    built from random Fourier features in 3-D Cartesian space, so valid on any grid."""
    la, lo = np.deg2rad(lat), np.deg2rad(lon)
    X = R * np.stack([np.cos(la)*np.cos(lo), np.cos(la)*np.sin(lo), np.sin(la)], -1)
    w = rng.normal(scale=1.0/L_km, size=(M, 3))
    b = rng.uniform(0, 2*np.pi, M)
    f = np.zeros(lon.shape)
    for k in range(0, M, 500):                      # chunk to limit memory
        f += np.cos(X @ w[k:k+500].T + b[k:k+500]).sum(-1)
    f *= np.sqrt(2.0/M)
    return (f - f.mean()) / f.std()

# OM4 T-points from the supergrid
hg  = xr.open_dataset('/data/users/william.gregory.ext/DAMPEn/Input_Data/OM4/mosaic/ocean_hgrid.nc')
lon = hg.x.values[1::2, 1::2]
lat = hg.y.values[1::2, 1::2]

n_ens    = 30
L_km     = 500.0     # correlation length
sig_Ks   = 0.30      # std of log(Ks):  ~95% of values in 0.17-0.56 W m-1 K-1
sig_rho  = 0.12      # std of log(rho): ~95% of values in 260-420 kg m-3
r_Ks_rho = 0.5       # optional correlation between the two fields (e.g. 0.5; denser snow conducts better)

rng = np.random.default_rng(2025)                 # fixed seed -> reproducible ensemble
shared = '/data/users/william.gregory.ext/OM4_1deg_JRA55_reference/restart/ens/ice_model.res.nc'                 # the shared restart from 20050101.tar

for m in range(1, n_ens + 1):
    print('ensemble:',m)
    g1 = grf(lon, lat, L_km, rng)
    g2 = grf(lon, lat, L_km, rng)
    g_rho = r_Ks_rho*g1 + np.sqrt(1 - r_Ks_rho**2)*g2

    Ks  = 0.31  * np.exp(sig_Ks  * g1)
    rho = 330.0 * np.exp(sig_rho * g_rho)

    out = f'/data/users/william.gregory.ext/OM4_1deg_JRA55_reference/restart/ens/ice_model.res.ens_{m:02d}.nc'
    shutil.copy(shared, out)
    ds = xr.open_dataset(out, decode_times=False).load(); ds.close()
    dims = ds['h_snow'].dims                      # e.g. (Time, zaxis_1, yaxis_1, xaxis_1)
    d2 = (dims[0], dims[-2], dims[-1])            # drop the category axis -> (Time, y, x)
    ds['Ks_snow']  = (d2, Ks[None].astype('f8'),  {'long_name': 'The thermal conductivity of snow', 'units': 'W m-1 K-1'})
    ds['rho_snow'] = (d2, rho[None].astype('f8'), {'long_name': 'The density of snow', 'units': 'kg m-3'})
    ds.to_netcdf(out, format=ds.encoding.get('format', 'NETCDF3_64BIT'))
