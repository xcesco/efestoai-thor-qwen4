# ============================================================================
# experiments/20sm/Makefile — banco CUDA "20-SM Lab" (Epic #30)
#
# Compila i TU kernel originali di pico-thor v0.14.0 (pin 5a127b9) con le
# STEDESSE flag dell'upstream Makefile (sm_110a, -O3, --use_fast_math) e i
# binary lab che li includ/includeano per misurarli con tensori sintetici.
#
# Targets:
#   make lab-df2   # DFlash2 split-KV attention (T01 smoke + T04)
#   make lab-gdn   # GDN inter-chunk (T02)
#   make lab-moe   # MoE NVFP4 persist/prefill (T03)
#   make lab-qsa   # QSA split-KV (T04)
#   make lab-lm    # LM Head dense (T04)
#   make all       # tutti
#   make ptxas-logs# log -Xptxas -v di tutte le famiglie in build/ptxas/
#   make clean
#
# I log ptxas (registri/smem/spill per kernel) finiscono in build/*.ptxas.log
# (e build/ptxas/*.ptxas.log con ptxas-logs) e alimentano l'inventario
# (docs/kernel-inventory.md §4).
# ============================================================================

ROOT    := ../..
SRC     := $(ROOT)/upstream/pico-thor-qwen4/src
LAB     := lab
BUILD   := build

NVCC    ?= nvcc
GENCODE := -gencode arch=compute_110a,code=sm_110a
NVFLAGS := -O3 -std=c++20 $(GENCODE) --use_fast_math \
           -I$(SRC) -I$(SRC)/kernels -I$(LAB) \
           -Xcompiler "-O3 -pthread -fopenmp"
LIBS    := -lcublas -lcublasLt -lcuda -lcudart -lpthread -lgomp

HDRS := $(wildcard $(SRC)/*.cuh $(SRC)/*.hpp $(SRC)/kernels/*.cuh)

.PHONY: all clean lab-df2 lab-gdn lab-moe lab-qsa lab-lm help ptxas-logs
all: lab-df2 lab-gdn lab-moe lab-qsa lab-lm

help:
	@grep -E '^[a-z-]+:' $(MAKEFILE_LIST) | sed 's/://' | sort -u

$(BUILD):
	@mkdir -p $(BUILD)

# ---- TU kernel originali (object cache + log ptxas per l'inventario) -------
$(BUILD)/dense.o: $(SRC)/kernels/dense.cu $(HDRS) | $(BUILD)
	$(NVCC) $(NVFLAGS) -Xptxas -v -c $< -o $@ 2> $(BUILD)/dense.ptxas.log

$(BUILD)/hc4.o: $(SRC)/kernels/hc4.cu $(HDRS) | $(BUILD)
	$(NVCC) $(NVFLAGS) -Xptxas -v -c $< -o $@ 2> $(BUILD)/hc4.ptxas.log

# ---- Binary lab ------------------------------------------------------------
# Ogni lab INCLUDE il TU della propria famiglia (accesso ai template/kernel
# interni) e linka gli object delle dipendenze cross-TU (dense_linear ecc.).

$(BUILD)/lab-df2: $(LAB)/lab_df2.cu $(LAB)/lab_util.cuh $(SRC)/kernels/dflash2.cu $(BUILD)/dense.o | $(BUILD)
	$(NVCC) $(NVFLAGS) $(LAB)/lab_df2.cu -o $@ $(BUILD)/dense.o $(LIBS)

$(BUILD)/lab-gdn: $(LAB)/lab_gdn.cu $(LAB)/lab_util.cuh $(SRC)/kernels/gdn.cu $(BUILD)/dense.o | $(BUILD)
	$(NVCC) $(NVFLAGS) $(LAB)/lab_gdn.cu -o $@ $(BUILD)/dense.o $(LIBS)

$(BUILD)/lab-moe: $(LAB)/lab_moe.cu $(LAB)/lab_util.cuh $(SRC)/kernels/moe_nvfp4.cu $(BUILD)/dense.o $(BUILD)/hc4.o | $(BUILD)
	$(NVCC) $(NVFLAGS) $(LAB)/lab_moe.cu -o $@ $(BUILD)/dense.o $(BUILD)/hc4.o $(LIBS)

$(BUILD)/lab-qsa: $(LAB)/lab_qsa.cu $(LAB)/lab_util.cuh $(SRC)/kernels/qsa.cu $(BUILD)/dense.o | $(BUILD)
	$(NVCC) $(NVFLAGS) $(LAB)/lab_qsa.cu -o $@ $(BUILD)/dense.o $(LIBS)

$(BUILD)/lab-lm: $(LAB)/lab_lm.cu $(LAB)/lab_util.cuh $(SRC)/kernels/dense.cu | $(BUILD)
	$(NVCC) $(NVFLAGS) $(LAB)/lab_lm.cu -o $@ $(LIBS)

lab-df2: $(BUILD)/lab-df2 ; @echo "OK $(BUILD)/lab-df2"
lab-gdn: $(BUILD)/lab-gdn ; @echo "OK $(BUILD)/lab-gdn"
lab-moe: $(BUILD)/lab-moe ; @echo "OK $(BUILD)/lab-moe"
lab-qsa: $(BUILD)/lab-qsa ; @echo "OK $(BUILD)/lab-qsa"
lab-lm: $(BUILD)/lab-lm ; @echo "OK $(BUILD)/lab-lm"

# Log -Xptxas -v per tutte le famiglie (inventario §4), rigenerabili.
ptxas-logs: | $(BUILD)
	@mkdir -p $(BUILD)/ptxas
	for f in dflash2 gdn moe_nvfp4 qsa dense hc4; do \
	  $(NVCC) $(NVFLAGS) -Xptxas -v -c $(SRC)/kernels/$$f.cu \
	    -o $(BUILD)/ptxas/$$f.o 2> $(BUILD)/ptxas/$$f.ptxas.log; \
	done

clean:
	rm -rf $(BUILD)