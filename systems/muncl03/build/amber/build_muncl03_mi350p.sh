#!/bin/bash
##SBATCH -J amber24-build
##SBATCH -e %x-muncl03-mi350p.log.%j
##SBATCH -o %x-muncl03-mi350p.log.%j
##SBATCH -n 16
##SBATCH --partition=MI350P_450W
##SBATCH -t 04:00:00


set -euo pipefail
# Automatic build script

arch=turin
gpu_model=mi350p
# gfx950 -- MI350p -- turin
# gfx942 -- MI300X -- genoa
# gfx90a -- MI210, MI250 -- rome, rome
GPU_TARGET=$(rocminfo | awk '/Name:[[:space:]]*gfx/{print $2}' | sort -u | head -1)
if [[ ${GPU_TARGET} == "gfx942" ]] || [[ ${GPU_TARGET} == "gfx90a" ]] ||  [[ ${GPU_TARGET} == "gfx950" ]]; then
  echo "GPU_TARGET=$GPU_TARGET"
else
  echo "Error unrecognised GPU_TARGET: $GPU_TARGET"
  exit 1
fi

# Copy output to file for reference.
exec > >(tee -i install-logfile-amber-hip-muncl01-${arch}-${gpu_model}-`date '+%Y%m%d-%H%M%S'`.txt)
exec 2>&1

# ---------------------------------------------------------------- software environment
# point to toolchain
export MODULEPATH=/home/application/cardiff_arcca/easybuild/x86_64/amd/$arch/modules/all
module load foss/2026.1
module load CMake/4.2.1-GCCcore-15.2.0
module load bzip2/1.0.8-GCCcore-15.2.0
module list

export ROCM_PATH=/opt/rocm
export HIP_PATH=${ROCM_PATH}

mpicc --showme
mpicxx --showme

install_dir=/home/application/cardiff_arcca/bin/amber-hip-muncl03-${arch}-${gpu_model}
archive1=pmemd26.tar.bz2
archive2=ambertools26.tar.bz2
work_dir=`pwd`
build_dir=/tmp/$USER/amber

rm -rf ${build_dir}
mkdir -p ${build_dir}
cd ${build_dir}

tar xjf $work_dir/$archive1 || exit 20


cd pmemd26_src/
./update_pmemd --update
cd build

cmake --log-level=STATUS $build_dir/pmemd26_src \
    -D CMAKE_BUILD_TYPE=Release \
    -D COMPILER=AUTO \
    -D CMAKE_C_COMPILER=gcc \
    -D CMAKE_CXX_COMPILER=g++ \
    -D CMAKE_Fortran_COMPILER=gfortran \
    -D CMAKE_CXX_FLAGS="-O3 " \
    -D CMAKE_C_FLAGS="-O3 " \
    -D CMAKE_Fortran_FLAGS="-O3" \
    -D DISABLE_WARNINGS=ON \
    -D USE_FFT=ON \
    -D BUILD_PYTHON=OFF \
    -D CHECK_UPDATES=OFF \
    -D DOWNLOAD_MINICONDA=OFF \
    -D HIP=ON \
    -D GTI=TRUE \
    -D VKFFT=ON \
    -D HIP_RDC=ON \
    -D HIP_TOOLKIT_ROOT_DIR=${ROCM_PATH} \
    -D HIPCUDA_EMULATE_VERSION="10.1" \
    -D CMAKE_HIP_ARCHITECTURES=${GPU_TARGET} \
    -D CUDA_NVCC_FLAGS_RELEASE="-fno-fast-math" \
    -D BUILD_HOST_TOOLS=OFF \
    -D INSTALL_TESTS=FALSE \
    -D BUILD_GUI=FALSE \
    -D CMAKE_SHARED_LIBRARY_CREATE_HIP_FLAGS=-shared \
    -D PMEMD_ONLY=ON \
    -D CMAKE_INSTALL_PREFIX=${install_dir} \
    2>&1 | tee  ${work_dir}/cmake.log

make -j 16 install
