#!/bin/bash
##SBATCH -J gromacs-build
##SBATCH -n 8
##SBATCH --gpus=1
##SBATCH --partition=MI350P_450W
##SBATCH -t 04:00:00

set -e
# Automatic build script

arch=turin
gpu_model=mi350p
# gfx950 -- MI350p -- turin -- muncl03
# gfx942 -- MI300X -- genoa
# gfx90a -- MI210, MI250 -- rome, milan
#GPU_TARGET=`rocminfo | grep "Name:[[:space:]]*gfx" | tr -s '[:space:]' | cut -d' ' -f3`
GPU_TARGET=$(rocminfo | awk '/Name:[[:space:]]*gfx/{print $2}' | sort -u | head -1)
if [[ ${GPU_TARGET} == "gfx950" ]]; then
  echo "GPU_TARGET=$GPU_TARGET"
else
  echo "Error unrecognised GPU_TARGET: $GPU_TARGET"
  exit 1
fi

# Copy output to file for reference.
exec > >(tee -i install-logfile-gromacs-mpi-hip-muncl03-${arch}-${gpu_model}-`date '+%Y%m%d-%H%M%S'`.txt)
exec 2>&1

# point to toolchain
export MODULEPATH=/home/application/cardiff_arcca/easybuild/x86_64/amd/$arch/modules/all
module load foss/2026.1
module load CMake/4.2.1-GCCcore-15.2.0
module list

export ROCM_PATH=/opt/rocm
export HIP_PATH=${ROCM_PATH}
# Make the Open MPI wrappers use AMD clang underneath
export OMPI_CC=amdclang
export OMPI_CXX=amdclang++

install_dir=/home/application/cardiff_arcca/bin/gromacs-mpi-hip-muncl03-${arch}-${gpu_model}
source_archive=gromacs-2026.4.tar.gz
build_dir=/tmp/$USER/gromacs

rm -rf ${build_dir}
mkdir -p ${build_dir}
cd ${build_dir}

cp $HOME/bench_amd_2026/build/gromacs/${source_archive} ${build_dir}
tar -xzf ${source_archive} --strip-components=1

mkdir -p build
cd build/

# Stage 1: single-node, thread-MPI, HIP
cmake .. \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=amdclang \
  -DCMAKE_CXX_COMPILER=amdclang++ \
  -DCMAKE_HIP_COMPILER=amdclang++ \
  -DCMAKE_INSTALL_PREFIX=${install_dir} \
  -DGMX_GPU=HIP \
  -DGMX_HIP_TARGET_ARCH=${GPU_TARGET} \
  -DGMX_MPI=OFF \
  -DGMX_THREAD_MPI=ON \
  -DGMX_BUILD_OWN_FFTW=ON \
  -DGMX_OPENMP=ON \
  -DCMAKE_PREFIX_PATH="${ROCM_PATH}"

make -j${SLURM_NTASKS}
make install

