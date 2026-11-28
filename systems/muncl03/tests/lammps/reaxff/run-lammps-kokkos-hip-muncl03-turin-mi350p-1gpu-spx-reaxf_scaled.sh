#!/bin/bash
#SBATCH -J lammps-kokkos-hip-muncl03-turin-mi350p-1gpu-reaxff_scaled
#SBATCH -o o.%x.%j 
#SBATCH -e e.%x.%j 
#SBATCH --partition=MI350P_450W
#SBATCH --ntasks=1
#SBATCH --ntasks-per-node=1
#SBATCH --cpus-per-task=8
#SBATCH --threads-per-core=1
#SBATCH --time=00:20:00
#SBATCH -d singleton
#SBATCH -w turin005

set -euo pipefail

arch=turin
gpu_model=mi350p
cluster=muncl03
# gfx950 -- MI350p
# gfx942 -- MI300X
# gfx90a -- MI210, MI250
GPU_NAME=MI350P
GPU_TARGET=$(rocminfo | awk '/Name:[[:space:]]*gfx/{print $2}' | sort -u | head -1)
if [[ ${GPU_TARGET} == "gfx942" ]] || [[ ${GPU_TARGET} == "gfx90a" ]] || [[ ${GPU_TARGET} == "gfx950" ]]; then
  echo "GPU_TARGET=$GPU_TARGET"
else
  echo "Error unrecognised GPU_TARGET: $GPU_TARGET"
  exit 1
fi

# point to EB toolchain
export MODULEPATH=/home/application/cardiff_arcca/easybuild/x86_64/amd/$arch/modules/all
module load foss/2026.1
module list
export LD_LIBRARY_PATH=/opt/rocm/lib:$LD_LIBRARY_PATH

LMP_PFX=/home/application/cardiff_arcca/bin/lammps-kokkos-hip-${cluster}-${arch}-${gpu_model}/
EXE=${LMP_PFX}/bin/lmp
MODE=SPX                         # GPU slicing, SPX: single slice (only this works in this script), DPX: two slices, QPX: four slices (not supported on MI350p), CPX: max slices (4 on MI350p)
POWER=600                        # GPU power setting (W)
NREP=1                           # 1 replica in SPX mode
TPR=${SLURM_CPUS_PER_TASK:-1}    # worker threads per replica

# ROCR_VISIBLE_DEVICES is not set on MI350P, forcing it to index 0 for single GPU tests
export ROCR_VISIBLE_DEVICES=0

if [ -z ${ROCR_VISIBLE_DEVICES+x} ]; then
    echo "ROCR_VISIBLE_DEVICES is unset"
else
    echo "ROCR_VISIBLE_DEVICES is set to '$ROCR_VISIBLE_DEVICES'"
    NGPUS=`echo $ROCR_VISIBLE_DEVICES | rev | cut -d, -f1`
    NGPUS=`echo $((NGPUS+1))`
fi

#-----------------------------------------------------------------  Benchmark settings
# Base PETN system has 58 atoms
# scale up using x,y,z variables
# nx=22,ny=22,nz=22 -->  617584 atoms ->  617K system
# nx=44,ny=44,nz=22 --> 2470336 atoms -> 2.4M system
SIZE=${SIZE:-617K}
if [[ ${SIZE} == "617K" ]]; then
    nx=22; ny=22; nz=22;
elif [[ ${SIZE} == "2.4M" ]]; then
    nx=44; ny=44; nz=22;
else
   echo not supported SIZE: $${SIZE}
fi

TIMESTEPS=100
# Must use 'newton off' with KOKKOS package option 'neigh full'
# and, pair style reaxff requires newton pair on
KOKKOS_ARGS="neigh half neigh/qeq full newton on comm device pair/only off"
NREP=2                  # bechmark repeats
BENCH="reaxff"
MYDATA=${LMP_PFX}/share/lammps/bench/POTENTIALS
WORK=${HOME}/scratch/parallel_benchmarks/lammps-${MODE}-${BENCH}-${SLURM_JOBID}
LOGDIR=${SLURM_SUBMIT_DIR}/logs-${SLURM_JOB_NAME}

[ -x ${EXE} ] || { echo "ERROR: ${EXE} not found or has wrong permissions" ; exit 1 ; }

# ---------------------------------------------------------------- configure the input
# We modify the original benchmark files from LAMMPS installation directory
#
# LAMMPS still ships with a PETN (pentaerythritol tetranitrate) crystal 
# simulation that uses a legacy version of reactive ReaxFF force field (reax/c)
# and a fixed supercell size. We use this file as template but make some changes:
# - use modern reaxff reactive force field instead of reax/c
# - parameterized scaling via command line arguments.
# - parameterized check if package omp is active so that S and T matrix are processed in parallel (only for qeq/reaxff/omp).
# - parameterized modification of run lenght with "nsteps" variable.

mkdir -p ${LOGDIR}
mkdir -p ${WORK}
cd ${WORK}

cp -r ${MYDATA}/ stage
INPUT=in.${BENCH}.scaled

sed -e '/^units/i variable        nx index 1\nvariable        ny index 1\nvariable        nz index 1\nvariable        nsteps index 100' \
    -e 's/^replicate.*/replicate       ${nx} ${ny} ${nz}/' \
    -e 's/reax\/c/reaxff/' \
    -e '/^fix.*2 all/i \\nif \"$(is_active(package,omp))\" then &\n\"print '\''Using OMP package'\''\" &\n\"fix             2 all qeq\/reax 1 0.0 10.0 1.0e-6 reaxff dual\" &\nelse &' \
    -e 's/^run.*/run      ${nsteps}/' \
    stage/in.reaxc | \
    sed -e 's/\(^fix.*2.*\)/\"\1\" \&/' > stage/${INPUT}

sed -e "s/^run .*/run ${TIMESTEPS}/" \
    -i stage/${INPUT}

# print changes made and full input file for reference:
echo changes made to input file:
grep -iE "^run" stage/${INPUT} || true
echo final input file used:
cat stage/${INPUT}

# ---------------------------------------------------------------- GPU slicing and power settings
# This needs to be adapted to the host cluster
sudo /home/tools/gpu-manager.sh set -c ${MODE}
sudo /home/tools/gpu-manager.sh set -o ${POWER}
trap 'sudo /home/tools/gpu-manager.sh reverse-all' EXIT  # (restore default)
sleep 5

# print some GPU details 
amd-smi
# probably also good idea to check the 'logical' GPUs we got are in the same physical GPU
# command should show communication 50000-200000 between devices
amd-smi topology -w -b


# ---------------------------------------------------------------- cores assigned to this job
# not used on LAMMPS but could be useful to pin cores in other apps
#ALLOWED_CPUS=$(python3 -c '
#import os
#cpus = os.sched_getaffinity(0)
#cpus = [d for d in cpus if d < 256]
#print(",".join(map(str, cpus)))
#')
#echo ALLOWED_CPUS=${ALLOWED_CPUS}

# ---------------------------------------------------------------- Run LAMMPS
# host threads suggested by LAMMPS
export OMP_PLACES=threads
export OMP_PROC_BIND=spread

for i in $(seq 0 $(( NREP - 1 ))) ; do
    echo Running benchmark ${BENCH}: ${i}
    mkdir -p r${i}
    for f in stage/${INPUT} stage/data.reax stage/ffield.reax; do
        [ -e "${f}" ] && ln -sf ${WORK}/${f} r${i}/
    done
    ( cd r${i} && mpirun -n ${SLURM_NTASKS} --bind-to core --map-by core \
     ${EXE} -k on t ${SLURM_CPUS_PER_TASK} g ${NGPUS} -sf kk -pk kokkos gpu/aware on ${KOKKOS_ARGS} \
     -v nx ${nx} -v ny ${ny} -v nz ${nz} \
     -in ${INPUT} -nocite -log rep.log 2>&1 )


    # ---------------------------------------------------------------- figure of merit
    printf "GPU NAME, GPU MODEL,    APP,         BENCH, SIZE (M), tasks, cores, NGPUS, Matom-step/s\n"  | tee -a r${i}/rep.log
    grep "^Performance:" r${i}/rep.log
    awk -v gpuname=${GPU_NAME} -v gpu=${GPU_TARGET} -v ngpus=${NGPUS} -v tasks=${SLURM_NTASKS} -v cores=${SLURM_CPUS_PER_TASK} -v size=${SIZE} -v bench=${BENCH} \
    '/^Performance:/ { for (i = 2 ; i <= NF ; i++) if ($i ~ /^Matom-step/) fom = $(i-1) }
    END { printf "%s, %s, lammps, %s, %s, %s, %s, %s, %s\n", gpuname, gpu, bench, size, tasks, cores, ngpus, fom }' r${i}/rep.log | tee -a r${i}/rep.log

    cp r${i}/rep.log ${LOGDIR}/lammps-kokkos-hip-${cluster}-${arch}-${gpu_model}-${BENCH}-${SIZE}-n${SLURM_NTASKS}-c${SLURM_CPUS_PER_TASK}-g${NGPUS}-id${SLURM_JOBID}-log-rep${i}
done
