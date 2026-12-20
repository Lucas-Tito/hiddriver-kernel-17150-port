# Compila o hiddriver.xex no Linux, dentro do container do XDK (wine).
# Rode pelo tools/build.sh, não direto: ele sobe o container e monta as libs do XDK.
# Flags espelham a config "Release Retail" do hiddriver/hiddriver.vcxproj.

PROJECT_NAME ?= hiddriver

WINDOWS_SHIM := wine

# DIAG=1: diagnostic build (log, heartbeat, notification, stage file). STAGE: stage of the use
# build (2 = no global USB reset, the default since v0.7; 3 = the global reset like upstream, which
# leaves the internal Wi-Fi without its driver). INPUTD: 1 = input through the kernel's
# XInputdReadState, like upstream v0.6+ (original Xbox games); 0 = the v0.5 way, through xam's
# XamInputGetState. Each variant has its own folder.
# WGC20: 1 = third-party XInput pads on 17150: authentication patch (replaces the UsbdSecPatch
# plugin), reports longer than 20 bytes, the WgcAddDevice endpoint check and distinct identities
# for clones that share a serial.
# BOOTSCAN: 2 = after load, reset only the USB ports whose device no driver took (controllers
# plugged at boot), instead of the global reset; 1 = only read and log them; 0 = off.
DIAG ?= 0
STAGE ?= 2
INPUTD ?= 1
WGC20 ?= 1
BOOTSCAN ?= 2
VARIANT := $(if $(filter 1,$(DIAG)),diag,uso)$(if $(filter 0,$(INPUTD)),-xam)
BUILD_DIR ?= build/$(VARIANT)
OUT_DIR := $(BUILD_DIR)/bin
INT_DIR := $(BUILD_DIR)/obj

SRC_DIR ?= hiddriver
XKELIB_DIR := hiddriver/xkelib
SRCS := $(wildcard $(SRC_DIR)/*.cpp)
OBJS := $(SRCS:$(SRC_DIR)/%.cpp=$(INT_DIR)/%.obj)

XDK_BIN_DIR := $(XEDK)/bin/win32
CXX := "$(XDK_BIN_DIR)/cl.exe"
LD := "$(XDK_BIN_DIR)/link.exe"
IMAGEXEX := "$(XDK_BIN_DIR)/imagexex.exe"
XDK_INC_DIR := $(XEDK)/include/xbox
XDK_CRT_DIR := $(XEDK)/include/crt
XDK_LIB_DIR := $(XEDK)/lib/xbox

INCLUDES := -I"$(XKELIB_DIR)" -I"$(SRC_DIR)"

CXX_FLAGS := -c -Zi -nologo -W0 -D NDEBUG -D _XBOX -D LTCG -D _MBCS \
             -Ox -Ob2 -Oi -Ot -GL -GF -Gy -GS- -MT -Gm- -GR- -TP \
             -fp:fast -fp:except- -Zc:wchar_t -Zc:forScope -openmp- \
             -Fd"$(INT_DIR)/vc100.pdb" $(INCLUDES) \
             -D HIDDRIVER_DIAG=$(DIAG) -D HIDDRIVER_STAGE=$(STAGE) \
             -D HIDDRIVER_INPUTD=$(INPUTD) -D HIDDRIVER_WGC20=$(WGC20) \
             -D HIDDRIVER_BOOTSCAN=$(BOOTSCAN)

LD_FLAGS := -NOLOGO -DLL -LTCG -DEBUG -RELEASE -OPT:REF -OPT:ICF \
            -PDB:"$(OUT_DIR)/$(PROJECT_NAME).pdb" -XEX:NO

LIBS := xkelib.lib xapilib.lib xboxkrnl.lib

all: $(OUT_DIR)/$(PROJECT_NAME).xex

$(OUT_DIR)/$(PROJECT_NAME).xex: $(OUT_DIR)/$(PROJECT_NAME).dll $(SRC_DIR)/xex.xml
	@echo "Creating XEX..."
	@$(WINDOWS_SHIM) $(IMAGEXEX) -nologo -config:"$(SRC_DIR)/xex.xml" -out:"$@" "$<"

$(OUT_DIR)/$(PROJECT_NAME).dll: $(OBJS)
	@echo "Linking..."
	@mkdir -p $(@D)
	@LIB="$(XDK_LIB_DIR);$(XKELIB_DIR)" $(WINDOWS_SHIM) $(LD) $(LD_FLAGS) -OUT:"$@" $^ $(LIBS)

# Every object also depends on the headers, the Makefile and a stamp named after the switches,
# so a changed header (Detours.h) or a different STAGE in the same folder rebuilds everything.
FLAGS_STAMP := $(INT_DIR)/flags-diag$(DIAG)-stage$(STAGE)-inputd$(INPUTD)-wgc$(WGC20)-scan$(BOOTSCAN).stamp

$(FLAGS_STAMP):
	@mkdir -p $(@D)
	@rm -f $(INT_DIR)/flags-*.stamp
	@touch $@

$(INT_DIR)/%.obj: $(SRC_DIR)/%.cpp $(wildcard $(SRC_DIR)/*.h) Makefile $(FLAGS_STAMP)
	@mkdir -p $(@D)
	@INCLUDE="$(XDK_INC_DIR);$(XDK_CRT_DIR)" $(WINDOWS_SHIM) $(CXX) $(CXX_FLAGS) -Fo"$@" $<

clean:
	rm -rf $(BUILD_DIR)

.PHONY: all clean
