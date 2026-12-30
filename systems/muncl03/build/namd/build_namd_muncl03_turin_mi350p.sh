#!/bin/bash
# NAMD 3.1 alpha 2, GPU-resident single-node HIP build for AMD Instinct MI355X (gfx950).
#
# Run on an MI355X compute node: the host code is compiled with -march=native.
# The NAMD repository is not anonymously cloneable; either register an SSH key on
# gitlab.com with access to tcbgUIUC/namd, or point NAMD_SRC to a NAMD source tree:
#   NAMD_SRC=$HOME/src/namd ./build_namd.sh
set -euo pipefail
# Automatic build script

arch=turin
gpu_model=mi350p
# gfx950 -- MI350p -- turin -- muncl03
# gfx942 -- MI300X -- genoa
# gfx90a -- MI210, MI250 -- rome, milan
GPU_TARGET=$(rocminfo | awk '/Name:[[:space:]]*gfx/{print $2}' | sort -u | head -1)
if [[ ${GPU_TARGET} == "gfx950" ]]; then
  echo "GPU_TARGET=$GPU_TARGET"
else
  echo "Error unrecognised GPU_TARGET: $GPU_TARGET"
  exit 1
fi

# Copy output to file for reference.
exec > >(tee -i install-logfile-namd-hip-muncl03-${arch}-${gpu_model}-`date '+%Y%m%d-%H%M%S'`.txt)
exec 2>&1

# ---------------------------------------------------------------- software environment
# point to toolchain
export MODULEPATH=/home/application/cardiff_arcca/easybuild/x86_64/amd/$arch/modules/all
module load foss/2026.1
module load CMake/4.2.1-GCCcore-15.2.0
module list

export ROCM_PATH=/opt/rocm
export HIP_PATH=${ROCM_PATH}
# ---------------------------------------------------------------- versions and locations
NAMD_VERSION=3.0.0
#NAMD_REPO=git@gitlab.com:tcbgUIUC/namd.git
NAMD_ARCHIVE=NAMD_3.0.3_Source.tar.gz
NAMD_SOURCE_PATH=`pwd`  # NAMD download requires registration: https://www.ks.uiuc.edu/Development/Download/download.cgi?PackageName=NAMD
CHARM_VERSION=8.0.0
CHARM_ARCH=multicore-linux-x86_64
FFTW_VERSION=2.1.5
TCL_VERSION=8.5.9
GPU_ARCH=${GPU_TARGET}
MARCH="-march=native -mno-avxvnni"
TOP=${TOP:-/tmp/$USER/namd-${gpu_model}}
PREFIX=/home/application/cardiff_arcca/bin/namd-hip-muncl03-${arch}-${gpu_model}
J=${J:-8}

# ---------------------------------------------------------------- compiler environment
export CC=gcc CXX=g++ FC=gfortran
export CFLAGS="-O3 ${MARCH}"
export CXXFLAGS="-O3 ${MARCH}"
export FFLAGS="-O3 ${MARCH}"
export CPPFLAGS="-DNDEBUG"
export LDFLAGS="-O3 ${MARCH}"
export MPICC=mpicc MPICXX=mpicxx MPIFC=mpif90
export OMPI_CC=${CC} OMPI_CXX=${CXX} OMPI_FC=${FC}
: "${ROCM_PATH:?ROCm must be loaded (ROCM_PATH is unset)}"

rocm_agent_enumerator | grep -x ${GPU_ARCH} > /dev/null || \
  { echo "no ${GPU_ARCH} accelerator on $(hostname): build on an MI300X node" ; exit 1 ; }

mkdir -p ${TOP} ${PREFIX}/bin
cd ${TOP}

# fetch <url> <dir>: download a tarball once and unpack it into <dir>
fetch () {
  [ -d $2 ] && return 0
  wget -q -O $2.tar.gz $1
  mkdir -p $2
  tar xzf $2.tar.gz -C $2 --strip-components 1
}

# ---------------------------------------------------------------- 1. NAMD source
if [ ! -f ${NAMD_SOURCE_PATH}/${NAMD_ARCHIVE} ]; then
    echo "Download NAMD source code from:"
    echo "https://www.ks.uiuc.edu/Development/Download/download.cgi?PackageName=NAMD"
    exit 1
fi

NAMD_DIR=${TOP}/namd
if [ ! -d ${NAMD_DIR} ] ; then
  if [ -z "${NAMD_SRC:-}" ] ; then
    mkdir -p ${NAMD_DIR} 
    echo "Using NAMD archive:" ${NAMD_SOURCE_PATH}/${NAMD_ARCHIVE}
    tar -xzf ${NAMD_SOURCE_PATH}/${NAMD_ARCHIVE} -C ${NAMD_DIR} --strip-components=1
    #git clone -b ${NAMD_VERSION} ${NAMD_REPO} ${NAMD_DIR}
  elif [ -d ${NAMD_SRC}/.git ] ; then
    git clone -b ${NAMD_VERSION} ${NAMD_SRC} ${NAMD_DIR}
  else
    cp -r ${NAMD_SRC} ${NAMD_DIR}
  fi
fi

# ---------------------------------------------------------------- 2. patch the HIP arch file
# Replace the hard-coded GPU list and host ISA by HIPARCH / HIPMARCH, set in Make.config below.
sed -e 's/--offload-arch=[^ ]*/--offload-arch=$(HIPARCH)/g' \
    -e 's/-march=native/$(HIPMARCH)/g' \
    -i ${NAMD_DIR}/arch/Linux-x86_64.hip

# ---------------------------------------------------------------- 3. Charm++ 8.0.0 (multicore)
CHARM_DIR=${TOP}/charm-${CHARM_VERSION}
#fetch http://charm.cs.illinois.edu/distrib/charm-${CHARM_VERSION}.tar.gz ${CHARM_DIR} -- doesn't work!
cp ${NAMD_DIR}/charm-${CHARM_VERSION}.tar ${TOP}
mkdir -p ${CHARM_DIR}
tar xf ${CHARM_DIR}.tar -C ${CHARM_DIR} --strip-components 1
if [ ! -f ${CHARM_DIR}/${CHARM_ARCH}/lib/libconverse.a ] ; then
  cd ${CHARM_DIR}
  BUILD=./buildold ; [ -x ${BUILD} ] || BUILD=./build
  ${BUILD} charm++ ${CHARM_ARCH} --with-production \
           -m64 -std=c++0x -O3 -fexpensive-optimizations -ffast-math ${MARCH} -j${J}
  cd ${TOP}
fi

# ---------------------------------------------------------------- 4. FFTW 2.1.5 (single precision)
FFTW_DIR=${TOP}/fftw-${FFTW_VERSION}
FFTW_PFX=${TOP}/fftw
fetch http://www.fftw.org/fftw-${FFTW_VERSION}.tar.gz ${FFTW_DIR}
if [ ! -f ${FFTW_PFX}/lib/libsfftw.a ] ; then
  cd ${FFTW_DIR}
  ./configure CC=gcc \
      CFLAGS="-m64 -O3 -fexpensive-optimizations -ffast-math ${MARCH} \
              -Wno-implicit-function-declaration -Wno-implicit-int -Wno-return-mismatch" \
      --enable-type-prefix --enable-float --prefix=${FFTW_PFX}
  make -j ${J} install
  cd ${TOP}
fi

# ---------------------------------------------------------------- 5. TCL 8.5.9 (threaded)
TCL_PFX=${TOP}/tcl-threaded
fetch https://www.ks.uiuc.edu/Research/namd/libraries/tcl${TCL_VERSION}-linux-x86_64-threaded.tar.gz \
      ${TCL_PFX}

# ---------------------------------------------------------------- 6. configure NAMD
NAMD_BUILD=${NAMD_DIR}/Linux-x86_64-g++.hip
if [ ! -d ${NAMD_BUILD} ] ; then
  cd ${NAMD_DIR}
  ./config Linux-x86_64-g++.hip \
           --charm-base ${CHARM_DIR} \
           --charm-arch ${CHARM_ARCH} \
           --with-single-node-hip \
           --rocm-prefix ${ROCM_PATH} \
           --with-tcl --tcl-prefix ${TCL_PFX} \
           --with-fftw --fftw-prefix ${FFTW_PFX}
  cat >> ${NAMD_BUILD}/Make.config << EOF
CHARMBASE = ${CHARM_DIR}
CHARMARCH = ${CHARM_ARCH}
HIPDIR = ${ROCM_PATH}
HIPARCH = ${GPU_ARCH}
HIPMARCH = ${MARCH}
HIPCCOPTS += -fPIE
CXXOPTS += ${MARCH}
COPTS += ${MARCH}
EXTRADEFINES += -DUSE_TABLE_ARRAYS
CUDAFLAGS += -DUSE_TABLE_ARRAYS
TCLLIB = -L\$(TCLDIR)/lib -ltcl${TCL_VERSION%.*} -ldl -lpthread
EOF
  cd ${TOP}
fi
cat ${NAMD_BUILD}/Make.config

# ---------------------------------------------------------------- 7. build and install
make -C ${NAMD_BUILD} -j ${J}

for bin in namd3 charmrun flipbinpdb flipdcd psfgen sortreplicas ; do
  if [ -x ${NAMD_BUILD}/${bin} ] ; then
    cp -f ${NAMD_BUILD}/${bin} ${PREFIX}/bin/
  fi
done

echo "namd3 installed in ${PREFIX}/bin"
