# Template for the GNU compilers on Monsoon (HPE Cray EX, AMD EPYC 7763 / Milan)
#
# Requires: PrgEnv-gnu, cray-hdf5, cray-netcdf (craype-x86-milan loaded by default)
# The Cray wrappers (ftn/cc) add MPI, netCDF/HDF5 and -march=znver3 automatically.
#
# Typical use with mkmf
# mkmf -t monsoon-gnu.mk -c "-Duse_libMPI -Duse_netCDF" path_names

############
# Commands Macros
############
FC = ftn
CC = cc
LD = ftn

#######################
# Build target macros
#
#    make REPRO=1 NETCDF=3

DEBUG =              # If non-blank, perform a debug build (Cannot be
                     # mixed with REPRO or TEST)

REPRO =              # If non-blank, perform a build that guarantees
                     # reproducibility from run to run.  Cannot be used
                     # with DEBUG or TEST

TEST  =              # If non-blank, use FFLAGS_TEST and CFLAGS_TEST.
                     # Cannot be used with REPRO or DEBUG

VERBOSE =            # If non-blank, add additional verbosity compiler options

OPENMP =             # If non-blank, compile with openmp enabled

NETCDF =             # If value is '3' and CPPDEFS contains
                     # '-Duse_netCDF', then the additional cpp macro
                     # '-Duse_LARGEFILE' is added to the CPPDEFS macro.

INCLUDES =           # A list of -I Include directories to be added to the
                     # the compile command.

ISA =                # Leave blank: craype-x86-milan already supplies
                     # -march=znver3 through the ftn/cc wrappers.

COVERAGE =           # Add the code coverage compile options.

# Need to use at least GNU Make version 3.81
need := 3.81
ok := $(filter $(need),$(firstword $(sort $(MAKE_VERSION) $(need))))
ifneq ($(need),$(ok))
$(error Need at least make version $(need).  Load module gmake/3.81)
endif

# REPRO, DEBUG and TEST need to be mutually exclusive of each other.
ifdef REPRO
ifneq ($(DEBUG),)
$(error Options REPRO and DEBUG cannot be used together)
else ifneq ($(TEST),)
$(error Options REPRO and TEST cannot be used together)
endif
else ifdef DEBUG
ifneq ($(TEST),)
$(error Options DEBUG and TEST cannot be used together)
endif
endif

# Required Preprocessor Macros:
CPPDEFS += -Duse_netCDF

# Additional Preprocessor Macros needed due to Autotools and CMake
CPPDEFS += -DHAVE_SCHED_GETAFFINITY -DHAVE_GETTID   # glibc >= 2.30 provides gettid()

# Macro for Fortran preprocessor
FPPFLAGS := -cpp -Wp,-w $(INCLUDES)
# Fortran Compiler flags for the NetCDF library (empty on Cray; harmless)
FPPFLAGS += $(shell nf-config --fflags)

# Base set of Fortran compiler flags
FFLAGS := -fcray-pointer -fdefault-double-8 -fdefault-real-8 -Waliasing \
          -ffree-line-length-none -fno-range-check \
          -fallow-argument-mismatch -fallow-invalid-boz -g -fbacktrace

# Flags based on performance target (production (OPT), reproduction (REPRO), or debug (DEBUG))
# REPRO follows GFDL's GNU production flags (note: an empty REPRO would mean -O0)
FFLAGS_OPT = -O3
FFLAGS_REPRO = -O2 -fno-expensive-optimizations
FFLAGS_DEBUG = -O0 -W -fcheck=bounds -ffpe-trap=invalid,zero,overflow -finit-real=snan

# Flags to add additional build options
FFLAGS_OPENMP = -fopenmp
FFLAGS_VERBOSE = -v -Wall
FFLAGS_COVERAGE = --coverage

# Macro for C preprocessor
CPPFLAGS := $(INCLUDES)
# C Compiler flags for the NetCDF library (empty on Cray; harmless)
CPPFLAGS += $(shell nc-config --cflags)

# Base set of C compiler flags
CFLAGS :=

# Flags based on performance target
CFLAGS_OPT = -O2
CFLAGS_REPRO = -O2
CFLAGS_DEBUG = -O0 -g

# Flags to add additional build options
CFLAGS_OPENMP = -fopenmp
CFLAGS_VERBOSE = -Wall
CFLAGS_COVERAGE = --coverage

# Optional Testing compile flags.
FFLAGS_TEST := $(FFLAGS_OPT)
CFLAGS_TEST := $(CFLAGS_OPT)

# Linking flags
LDFLAGS :=
LDFLAGS_OPENMP := -fopenmp
LDFLAGS_VERBOSE := -Wl,-V,--verbose,-cref,-M
LDFLAGS_COVERAGE = --coverage

# Start with blank LIBS
LIBS :=

# Get compile flags based on target macros.
ifdef REPRO
CFLAGS += $(CFLAGS_REPRO)
FFLAGS += $(FFLAGS_REPRO)
else ifdef DEBUG
CFLAGS += $(CFLAGS_DEBUG)
FFLAGS += $(FFLAGS_DEBUG)
else ifdef TEST
CFLAGS += $(CFLAGS_TEST)
FFLAGS += $(FFLAGS_TEST)
else
CFLAGS += $(CFLAGS_OPT)
FFLAGS += $(FFLAGS_OPT)
endif

ifdef OPENMP
CFLAGS += $(CFLAGS_OPENMP)
FFLAGS += $(FFLAGS_OPENMP)
LDFLAGS += $(LDFLAGS_OPENMP)
endif

ifdef ISA
CFLAGS += $(ISA)
FFLAGS += $(ISA)
endif

ifdef VERBOSE
CFLAGS += $(CFLAGS_VERBOSE)
FFLAGS += $(FFLAGS_VERBOSE)
LDFLAGS += $(LDFLAGS_VERBOSE)
endif

ifeq ($(NETCDF),3)
  # add the use_LARGEFILE cppdef
  CPPDEFS += -Duse_LARGEFILE
endif

ifdef COVERAGE
CFLAGS += $(CFLAGS_COVERAGE)
FFLAGS += $(FFLAGS_COVERAGE)
LDFLAGS += $(LDFLAGS_COVERAGE)
endif

LDFLAGS += $(LIBS)
# Empty on Cray (wrappers link netCDF); kept for portability
LDFLAGS += $(shell nf-config --flibs)

#---------------------------------------------------------------------------
# you should never need to change any lines below.

RM = rm -f
TMPFILES = .*.m *.B *.L *.i *.i90 *.l *.s *.mod *.opt

.SUFFIXES: .F .F90 .H .L .T .f .f90 .h .i .i90 .l .o .s .opt .x

.f.o:
	$(FC) $(FFLAGS) -c $*.f
.f.s:
	$(FC) $(FFLAGS) -S $*.f
.f.x:
	$(FC) $(FFLAGS) -o $*.x $*.f *.o $(LDFLAGS)
.f90.o:
	$(FC) $(FFLAGS) -c $*.f90
.f90.s:
	$(FC) $(FFLAGS) -c -S $*.f90
.f90.x:
	$(FC) $(FFLAGS) -o $*.x $*.f90 *.o $(LDFLAGS)
.F.f:
	$(FC) $(CPPDEFS) $(FPPFLAGS) -E -P $*.F > $*.f
.F.i:
	$(FC) $(CPPDEFS) $(FPPFLAGS) -E -P $*.F > $*.i
.F.o:
	$(FC) $(CPPDEFS) $(FPPFLAGS) $(FFLAGS) -c $*.F
.F.s:
	$(FC) $(CPPDEFS) $(FPPFLAGS) $(FFLAGS) -c -S $*.F
.F.x:
	$(FC) $(CPPDEFS) $(FPPFLAGS) $(FFLAGS) -o $*.x $*.F *.o $(LDFLAGS)
.F90.f90:
	$(FC) $(CPPDEFS) $(FPPFLAGS) -E -P $*.F90 > $*.f90
.F90.i90:
	$(FC) $(CPPDEFS) $(FPPFLAGS) -E -P $*.F90 > $*.i90
.F90.o:
	$(FC) $(CPPDEFS) $(FPPFLAGS) $(FFLAGS) -c $*.F90
.F90.s:
	$(FC) $(CPPDEFS) $(FPPFLAGS) $(FFLAGS) -c -S $*.F90
.F90.x:
	$(FC) $(CPPDEFS) $(FPPFLAGS) $(FFLAGS) -o $*.x $*.F90 *.o $(LDFLAGS)
