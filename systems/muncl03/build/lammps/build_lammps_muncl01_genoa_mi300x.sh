#!/bin/bash
# LAMMPS stable_22Jul2025_update5 with KOKKOS (HIP) + REAXFF for AMD Instinct MI355X (gfx950).
#
# The bundled Kokkos 4.7.1 of this tag has no Kokkos_ARCH_AMD_GFX950: Kokkos 4.7.03 (gfx950
# backport) is downloaded instead, and KOKKOS.cmake is patched so that the downloaded Kokkos
# target keeps its HIP compile flags. Run on a compute node with an MI355X.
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
exec > >(tee -i install-logfile-lammps-kokkos-hip-muncl03-${arch}-${gpu_model}-`date '+%Y%m%d-%H%M%S'`.txt)
exec 2>&1

# point to toolchain
export MODULEPATH=/home/application/cardiff_arcca/easybuild/x86_64/amd/$arch/modules/all
module load foss/2026.1
module load CMake/4.2.1-GCCcore-15.2.0
module list

export ROCM_PATH=/opt/rocm
export HIP_PATH=${ROCM_PATH}
# ---------------------------------------------------------------- versions and locations
VERSION=stable_22Jul2025_update5                  # SHA 9e42b6f0f2c68a092d5847d4127a053dc50e126a
GPU_ARCH=${GPU_TARGET}
MARCH=-march=znver5
VECTOR_WIDTH=-mprefer-vector-width=512
KOKKOS_VERSION=4.7.03
KOKKOS_MD5=b9ddc59f56cce8223246a0622522ba56
TOP=${TOP:-/tmp/$USER/lammps-${gpu_model}}
PREFIX=/home/application/cardiff_arcca/bin/lammps-kokkos-hip-muncl03-${arch}-${gpu_model}
J=${J:-16}

# ---------------------------------------------------------------- compiler environment
export CC=amdclang CXX=amdclang++ FC=amdflang F90=amdflang
export CFLAGS="-O3 ${MARCH} ${VECTOR_WIDTH}"
export CXXFLAGS="-O3 ${MARCH} ${VECTOR_WIDTH}"
export FFLAGS="-O3 ${MARCH} ${VECTOR_WIDTH}"
export CPPFLAGS="-DNDEBUG"
export LDFLAGS="-L${PREFIX}/lib64 -L${PREFIX}/lib -O3 ${MARCH} ${VECTOR_WIDTH}"
export MPICC=mpicc MPICXX=mpicxx MPIFC=mpif90
export OMPI_CC=${CC} OMPI_CXX=${CXX} OMPI_FC=${FC}
# ROCm 7 find_package(HIP) may otherwise emit gfx950:sramecc+:xnack-, which Kokkos rejects
export GPU_TARGETS=${GPU_ARCH} GPU_BUILD_TARGETS=${GPU_ARCH} AMDGPU_TARGETS=${GPU_ARCH}
# the python/*-aocl* module sets PYTHONHOME, which breaks the python3 LAMMPS' cmake calls
#unset PYTHONHOME PYTHONPATH
: "${ROCM_PATH:?ROCm must be loaded (ROCM_PATH is unset)}"
HIPCC=$(which hipcc)
echo "hipcc: ${HIPCC}" ; ${HIPCC} --version || true

rm -rf ${TOP}
mkdir -p ${TOP} ${PREFIX}
cd ${TOP}

# ---------------------------------------------------------------- 1. LAMMPS source
source_archive=stable_22Jul2025_update5.tar.gz
mkdir lammps
tar -xzf $HOME/bench_amd_2026/build/lammps/${source_archive} --strip-components=1 -C lammps

# ---------------------------------------------------------------- 2. patch KOKKOS.cmake
KCM=lammps/cmake/Modules/Packages/KOKKOS.cmake
if ! grep -q DOWNLOAD_KOKKOS_HIP_FLAGS_PATCH ${KCM} ; then
  INSERT='  if(Kokkos_ENABLE_HIP) # DOWNLOAD_KOKKOS_HIP_FLAGS_PATCH
    set_target_properties(LAMMPS::KOKKOSCORE PROPERTIES
      INTERFACE_COMPILE_OPTIONS "-fno-gpu-rdc;-x;hip;--offload-arch=${GPU_TARGETS}"
      INTERFACE_COMPILE_DEFINITIONS "KOKKOS_DEPENDENCE")
  endif()'
  awk -v marker='elseif(EXTERNAL_KOKKOS)' -v insert="${INSERT}" '
      index($0, marker) == 1 && !done { print insert ; done = 1 }
      { print }' ${KCM} > ${KCM}.new
  mv ${KCM}.new ${KCM}
  grep -q DOWNLOAD_KOKKOS_HIP_FLAGS_PATCH ${KCM}
fi

# ---------------------------------------------------------------- 3. OpenMP runtime of the toolchain
LIBOMP=${ROCM_PATH}/llvm/lib/libomp.so
[ -f ${LIBOMP} ] || LIBOMP=${ROCM_PATH}/lib/libomp.so
OMP_FLAGS="-fopenmp=libomp"
for d in ${ROCM_PATH}/llvm/include ${ROCM_PATH}/include ; do
  if [ -f ${d}/omp.h ] ; then OMP_FLAGS="${OMP_FLAGS} -I${d}" ; break ; fi
done

# ---------------------------------------------------------------- 4. configure
rm -rf build
cmake -S lammps/cmake -B build \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=${PREFIX} \
      -DCMAKE_CXX_STANDARD=17 \
      -DCMAKE_CXX_COMPILER=${HIPCC} \
      -DMPI_CXX_COMPILER=mpicxx \
      -DMPI_CXX_SKIP_MPICXX=ON \
      -DBUILD_MPI=ON \
      -DLAMMPS_SIZES=smallbig \
      -DPKG_KOKKOS=ON \
      -DPKG_REAXFF=ON \
      -DPKG_MOLECULE=ON \
      -DPKG_KSPACE=ON \
      -DPKG_MANYBODY=ON \
      -DPKG_RIGID=ON \
      -DFFT_KOKKOS=HIPFFT \
      -DKokkos_ENABLE_HIP=ON \
      -DKokkos_ENABLE_SERIAL=ON \
      -DKokkos_ENABLE_OPENMP=ON \
      -DKokkos_ENABLE_HWLOC=ON \
      -DKokkos_ENABLE_HIP_MULTIPLE_KERNEL_INSTANTIATIONS=ON \
      -DKokkos_ARCH_AMD_GFX950=ON \
      -DKokkos_ARCH_ZEN5=ON \
      -DGPU_TARGETS=${GPU_ARCH} \
      -DGPU_BUILD_TARGETS=${GPU_ARCH} \
      -DBUILD_OMP=ON \
      -DOpenMP_CXX=${HIPCC} \
      "-DOpenMP_CXX_FLAGS=${OMP_FLAGS}" \
      -DOpenMP_CXX_LIB_NAMES=omp \
      -DOpenMP_omp_LIBRARY=${LIBOMP} \
      "-DCMAKE_EXE_LINKER_FLAGS=${OMP_FLAGS} ${LDFLAGS}" \
      "-DCMAKE_SHARED_LINKER_FLAGS=${OMP_FLAGS}" \
      -DDOWNLOAD_KOKKOS=ON \
      -DKOKKOS_URL=https://github.com/kokkos/kokkos/archive/${KOKKOS_VERSION}.tar.gz \
      -DKOKKOS_MD5=${KOKKOS_MD5} \
      -DCMAKE_CXX_FLAGS="${MARCH} -munsafe-fp-atomics ${CXXFLAGS}" \
      -DKokkos_ENABLE_ROCTHRUST=OFF \
      -DCMAKE_CXX_STANDARD_LIBRARIES="-L${EBROOTHWLOC}/lib -lhwloc" \
      -DKokkos_HWLOC_DIR=${EBROOTHWLOC}
      #-Drocthrust_DIR=/opt/rocm/lib/cmake/rocthrust

# ---------------------------------------------------------------- 5. build and install
cmake --build build -j ${J} --target install
echo "lmp installed in ${PREFIX}/bin"
