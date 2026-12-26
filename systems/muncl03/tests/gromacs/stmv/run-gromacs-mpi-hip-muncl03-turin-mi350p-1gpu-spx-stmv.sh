#!/bin/bash
#SBATCH -J gromacs-mpi-hip-muncl03-turin-mi350p-1gpu-stmv
#SBATCH -o o.%x.%j 
#SBATCH -e e.%x.%j 
#SBATCH --partition=MI350P_450W
#SBATCH --ntasks=1
#SBATCH --ntasks-per-node=1
#SBATCH --cpus-per-task=8
#SBATCH --threads-per-core=1
#SBATCH --time=2:00:00
#SBATCH -d singleton
##SBATCH -w turin005

set -euo pipefail

arch=turin
gpu_model=mi350p
cluster=muncl03
# gfx950 -- MI350p
# gfx942 -- MI300X
# gfx90a -- MI210, MI250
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

GMX_PFX=/home/application/cardiff_arcca/bin/gromacs-mpi-hip-${cluster}-${arch}-${gpu_model}/
EXE=${LMP_PFX}/bin/gmx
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
# Satellite Tobacco Mosaic Virus solvated in TIP3P using cubic box and the
# CHARMM27 force field. 1066628 atoms, 2 fs time-step, 1.2 nm cut-offs,
# h-bond constraints, 0.15 nm PME grid spacing, NVT ensemble.

INPUT="topol.tpr"
NSTEPS=100000
RESETSTEP=90000        # after PME tuning
BENCH="stmv"
MYDATA=${HOME}/benchmarking/input/gromacs/GROMACS_heterogeneous_parallelization_benchmark_info_and_systems_JCP/stmv
WORK=${HOME}/scratch/parallel_benchmarks/gromacs-${MODE}-${BENCH}-${SLURM_JOBID}
LOGDIR=${SLURM_SUBMIT_DIR}/logs-${SLURM_JOB_NAME}

[ -x ${EXE} ] || { echo "ERROR: ${EXE} not found or has wrong permissions" ; exit 1 ; }

mkdir -p ${LOGDIR}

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
# not used on GROMACS but could be useful to pin cores in other apps
#ALLOWED_CPUS=$(python3 -c '
#import os
#cpus = os.sched_getaffinity(0)
#cpus = [d for d in cpus if d < 256]
#print(",".join(map(str, cpus)))
#')
#echo ALLOWED_CPUS=${ALLOWED_CPUS}

# ---------------------------------------------------------------- Run GROMACS
for irep in 0 1; do
  # Make a directory for this run and change into this directory
  mkdir -p ${WORK}/${irep}
  cd ${WORK}/${irep}
  cp ${MYDATA}/* ${WORK}/${irep}
  pwd

  # Run the MD simulation
  start="$(date +%s)"
  ${EXE} mdrun -v -nsteps ${NSTEPS} -resetstep ${RESETSTEP} -noconfout \
    -ntmpi ${SLURM_NTASKS} -ntomp ${SLURM_CPUS_PER_TASK} \
    -nb gpu -bonded gpu -pme gpu \
    -nstlist 400 -s ${TPR} \
    -g ${LOGDIR}/${SLURM_JOB_NAME}.n${SLURM_NTASKS}.c${SLURM_CPUS_PER_TASK}.id${SLURM_JOBID}.log.$irep
  stop="$(date +%s)"

  finish=$(( $stop-$start ))
  echo GROMACS GPU = ${gpu_model}, case = ${BENCH}, job ID = ${SLURM_JOBID}
  echo ntasks = ${SLURM_NTASKS}, cpus per task = ${SLURM_CPUS_PER_TASK}, Job-Time ${finish} seconds
  echo End Time is `date`

    # ---------------------------------------------------------------- figure of merit
    #printf "GPU NAME, GPU MODEL,    APP,         BENCH, SIZE (M), tasks, cores, NGPUS, Matom-step/s\n"  | tee -a r${i}/rep.log
    #grep "^Performance:" r${i}/rep.log
    #awk -v gpuname=${gpu_model} -v gpu=${GPU_TARGET} -v ngpus=${NGPUS} -v tasks=${SLURM_NTASKS} -v cores=${SLURM_CPUS_PER_TASK} -v size=${SIZE} -v bench=${BENCH} \
    #'/^Performance:/ { for (i = 2 ; i <= NF ; i++) if ($i ~ /^Matom-step/) fom = $(i-1) }
    #END { printf "%s, %s, lammps, %s, %s, %s, %s, %s, %s\n", gpuname, gpu, bench, size, tasks, cores, ngpus, fom }' r${i}/rep.log | tee -a r${i}/rep.log

    #cp r${i}/rep.log ${LOGDIR}/lammps-kokkos-hip-${cluster}-${arch}-${gpu_model}-${BENCH}-${SIZE}-n${SLURM_NTASKS}-c${SLURM_CPUS_PER_TASK}-g${NGPUS}-id${SLURM_JOBID}-log-rep${i}

  awk -v b=${BENCH} '/^Performance:/ { printf "%s: %s ns/day\n", b, $2 }' md.log
done
