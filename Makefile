# =============================================================================
# Makefile — OCT Modem Frame Builder
# Simulator: Icarus Verilog (iverilog) + VVP
# =============================================================================

IVERILOG  = iverilog
VVP       = vvp
GTKWAVE   = gtkwave

# Source files
RTL_SRC   = rtl/oct_frame_builder.v
TB_SRC    = tb/oct_frame_builder_tb.v

# Output files
SIM_OUT   = sim_build/oct_frame_builder_tb.vvp
VCD_OUT   = oct_frame_builder_tb.vcd

.PHONY: all sim wave clean

all: sim

# Compile and run simulation
sim: $(RTL_SRC) $(TB_SRC)
	@mkdir -p sim_build
	$(IVERILOG) -o $(SIM_OUT) -g2012 $(RTL_SRC) $(TB_SRC)
	$(VVP) $(SIM_OUT)

# Open waveform viewer (requires GTKWave)
wave: sim
	$(GTKWAVE) $(VCD_OUT) &

# Clean generated files
clean:
	rm -rf sim_build $(VCD_OUT)
