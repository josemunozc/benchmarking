#!/bin/bash
#SBATCH -J amber26-hip-muncl03-turin-mi300p-1gpu-STMV_production_NPT_4fs
#SBATCH -o o.%x.%j 
#SBATCH -e e.%x.%j 
#SBATCH --partition=MI350P_450W
#SBATCH --ntasks=1
#SBATCH --ntasks-per-node=1
#SBATCH --cpus-per-task=16
##SBATCH --gres=gpu:1
#SBATCH --time=2:00:00
#SBATCH -d singleton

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
export LD_LIBRARY_PATH=/home/application/cardiff_arcca/bin/amber-hip-muncl03-turin-mi350p/lib/:${LD_LIBRARY_PATH}

AMBER_PFX=/home/application/cardiff_arcca/bin/amber-hip-${cluster}-${arch}-${gpu_model}
PMEMD=${AMBER_PFX}/bin/pmemd.hip_SPFP
BENCH="STMV_production_NPT_4fs"
GPU=0
NGPUS=1
MODE=SPX
POWER=600       # W 
MYPATH=$SLURM_SUBMIT_DIR
REPEAT="0 1"
MYDATA=${SLURM_SUBMIT_DIR}/Amber24_Benchmark_Suite/PME/${BENCH}
NNODES=${SLURM_NNODES}
NCPUS=${SLURM_NTASKS}
PPN=${SLURM_NTASKS_PER_NODE}

echo Running on $SLURM_NODELIST
echo Number of Nodes: $NNODES
echo Number of CPUs: $NCPUS
echo Number of tasks per node: $PPN
echo Number of GPUs: $NGPUS

# ---------------------------------------------------------------- GPU slicing and power settings
# This needs to be adapted to the host cluster
#>> MI350P nodes - GPU power limit
#   GPU power is reduced to 450W on MI350P nodes because the chassis cannot
#   cool the GPUs correctly. You can raise it on your node with:
sudo /home/tools/gpu_setppl.sh ${POWER}
trap 'sudo /home/tools/gpu_setppl.sh reset' EXIT  # (restore default)
sleep 5

###################################
#           WORKDIR               #
###################################
# run the simulation on /scratch
export WDPATH=${HOME}/scratch/parallel_benchmarks/amber-hip-${cluster}-${arch}-${gpu_model}-${BENCH}-${SLURM_JOBID}
export LOGDIR=$MYPATH
mkdir -p $LOGDIR
export logname=${SLURM_JOB_NAME}.gpus${NGPUS}.n${NNODES}.cpus${NCPUS}.ppn${PPN}.out.${SLURM_JOBID}

env
for rep in ${REPEAT}; do
    rm -rf ${WDPATH}/${rep}
    mkdir -p ${WDPATH}/${rep}
    cd ${WDPATH}/${rep}
    #source amber.sh
    cp ${MYDATA}/mdin.GPU mdin
    cp ${MYDATA}/inpcrd inpcrd
    cp ${MYDATA}/prmtop prmtop
    start="$(date +%s)"
    time mpirun ${PMEMD} -O -o ${LOGDIR}/${logname}.${rep}
    stop="$(date +%s)"
    finish=$(( ${stop}-${start} ))
    echo Amber GPU = ${gpu_model} GPU case = ${BENCH} ${SLURM_JOBID}  nproc = ${NCPUS} ppn = ${PPN} Job-Time ${finish} seconds
    cp -r -p ${WDPATH}/${rep}/mdinfo ${LOGDIR}/${logname}.mdinfo.${rep}
    /bin/rm -f mdin logfile mdinfo restrt mdcrd
done
