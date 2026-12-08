MK_FILE := $(lastword $(MAKEFILE_LIST))
MK_PROJECT := $(firstword $(MAKEFILE_LIST))

# The toolchain follows the Linux kernel convention: CROSS_COMPILE names the prefix of a cross
# toolchain, and LLVM=1 (or LLVM=-<version>, LLVM=<dir>/) switches to clang and lld. CC= still
# overrides both.
CROSS_COMPILE ?=
SYSROOT ?=
MK_CC_ORIGIN := $(origin CC)
ifneq ($(LLVM),)
ifneq ($(words $(filter 0 1 -% %/,$(LLVM))) $(words $(LLVM)),1 1)
$(error LLVM takes 0, 1, -<version>, or <dir>/, not '$(LLVM)')
endif
endif
ifneq ($(filter-out 0,$(LLVM)),)
MK_LLVM_PREFIX := $(if $(filter %/,$(LLVM)),$(LLVM))
MK_LLVM_SUFFIX := $(if $(filter -%,$(LLVM)),$(LLVM))
MK_CROSS_TRIPLE := $(patsubst %-,%,$(notdir $(CROSS_COMPILE)))
ifneq ($(filter default undefined,$(MK_CC_ORIGIN)),)
CC := $(MK_LLVM_PREFIX)clang$(MK_LLVM_SUFFIX)$(if \
	$(MK_CROSS_TRIPLE), --target=$(MK_CROSS_TRIPLE))
endif
else ifneq ($(and $(CROSS_COMPILE),$(filter default undefined,$(MK_CC_ORIGIN))),)
CC := $(CROSS_COMPILE)gcc
else
CC ?= cc
endif

PROFILE ?= debug
SANITIZE ?= address,undefined
STD ?= c99
BIN_DIR ?= bin
BUILD_DIR ?= build
SCRIPTS_DIR ?= scripts
COLUMN_LIMIT ?= 100
CTAGS ?= ctags
CSCOPE ?= cscope
CLANG_FORMAT ?= clang-format
CLANG ?= clang
CPPCHECK ?= cppcheck
CLANG_TIDY ?= clang-tidy
CLANGD ?= clangd
PYTHON3 ?= python3

ifneq ($(words $(filter debug release,$(PROFILE))) $(words $(PROFILE)),1 1)
$(error PROFILE takes debug or release, not '$(PROFILE)')
endif
MK_KNOWN_STDS := c89 c90 c99 c11 c17 c23 gnu89 gnu90 gnu99 gnu11 gnu17 gnu23
ifneq ($(words $(filter $(MK_KNOWN_STDS),$(STD))) $(words $(STD)),1 1)
$(error STD takes one of $(MK_KNOWN_STDS), not '$(STD)')
endif
ifneq ($(words $(SANITIZE)),1)
$(error SANITIZE must be a non-empty comma-separated list, not '$(SANITIZE)')
endif
ifeq ($(strip $(PROGRAMS)),)
$(error PROGRAMS must not be empty)
endif

MAKEFLAGS += --no-builtin-rules
ifeq ($(filter -j%,$(MAKEFLAGS)),)
MAKEFLAGS += -j$(shell nproc 2> /dev/null || echo 1)
endif

.SUFFIXES:
.DELETE_ON_ERROR:
%: %.c
%.o: %.c
%: %.o

MK_STANDARD_GOALS := \
	all debug sanitize release index compdb tags cscope clean-index clean distclean \
	unused format format-check check-column-limit check audit tidy clangd-check list help
MK_GOALS := $(or $(MAKECMDGOALS),all)
MK_ALL_debug := debug sanitize
MK_ALL_release := release

ifneq ($(word 2,$(MAKECMDGOALS)),)

MK_SEQUENTIAL := 1

.PHONY: $(MAKECMDGOALS) run-goals-in-order

$(MAKECMDGOALS): run-goals-in-order
	@:

run-goals-in-order:
	@set -e; \
	for goal in $(MAKECMDGOALS); do \
	    $(MAKE) --no-print-directory $$goal; \
	done

else

.DEFAULT_GOAL := all
.PHONY: $(MK_STANDARD_GOALS) $(PROGRAMS) FORCE completion-list

comma := ,
empty :=
space := $(empty) $(empty)
define newline


endef

mk_count = $(words $(1)) $(if $(filter 1,$(words $(1))),$(2),$(3))
MK_HELP_LIST := 10
MK_HELP_MORE = $(wordlist 11,$(words $(PROGRAMS)),$(PROGRAMS))

MK_GIT_SRCS := $(shell git ls-files -- '*.c' '*.h' 2> /dev/null)
MK_FIND_SRCS = $(patsubst ./%,%,$(shell \
	find . \( -path './.*' -o -path './$(BIN_DIR)' -o -path './$(BUILD_DIR)' \) -prune -o \
	\( -name '*.[ch]' ! -name '*.mod.c' \) -print 2> /dev/null | sort))
MK_INDEX_SRCS := $(or $(INDEX_SRCS),$(MK_GIT_SRCS),$(MK_FIND_SRCS))
MK_FORMAT_SRCS := $(or $(FORMAT_SRCS),$(MK_INDEX_SRCS))
MK_INDEX_FILES := \
	compile_commands.json compile_commands.json.tmp tags \
	cscope.files cscope.out cscope.in.out cscope.po.out
MK_TOOL_OUTPUTS := \
	gmon.out perf.data perf.data.old uftrace.data uftrace.data.old core core.[0-9]* \
	vgcore.[0-9]* callgrind.out.[0-9]* cachegrind.out.[0-9]* massif.out.[0-9]* \
	helgrind.out.[0-9]* drd.out.[0-9]*
MK_CACHES := .cache

MK_NO_CC_GOALS := \
	clean clean-index distclean format format-check check-column-limit audit list help completion-list \
	tags cscope

ifneq ($(filter-out $(MK_NO_CC_GOALS),$(MK_GOALS)),)

ifeq ($(shell printf '%s' '$(SANITIZE)' | grep -Eq '^[a-z0-9,_-]+$$' && echo ok),)
$(error SANITIZE contains invalid characters: '$(SANITIZE)')
endif
mk_arch_name = $(if $(filter amd64 x64,$(1)),x86_64,$(if $(filter arm64,$(1)),aarch64,$(1)))
MK_HOST_ARCH := $(call mk_arch_name,$(shell uname -m))
MK_HOST_OS := $(shell uname -s)
MK_PREFIX_ARCH := $(call mk_arch_name,$(firstword $(subst -, ,$(notdir $(CROSS_COMPILE)))))
MK_REQUESTED_ARCH := $(or $(TARGET_ARCH),$(MK_PREFIX_ARCH))
ifneq ($(and $(TARGET_ARCH),$(MK_PREFIX_ARCH)),)
ifneq ($(TARGET_ARCH),$(MK_PREFIX_ARCH))
$(error TARGET_ARCH=$(TARGET_ARCH) disagrees with CROSS_COMPILE=$(CROSS_COMPILE))
endif
endif
ifeq ($(MK_REQUESTED_ARCH)$(filter command,$(MK_CC_ORIGIN)),)
ifneq ($(MK_HOST_OS),Linux)
$(error no native build for $(MK_HOST_OS)/$(MK_HOST_ARCH); this project targets Linux. Set a Linux cross compiler with CROSS_COMPILE= or CC=)
endif
MK_REQUESTED_ARCH := $(MK_HOST_ARCH)
endif
ifneq ($(strip $(SUPPORTED_ARCHES)),)
ifneq ($(MK_REQUESTED_ARCH),)
ifeq ($(filter $(MK_REQUESTED_ARCH),$(SUPPORTED_ARCHES)),)
$(error no build for $(MK_REQUESTED_ARCH)-linux; supported architectures: $(SUPPORTED_ARCHES))
endif
endif
endif

mk_shell_quote = '$(subst ','"'"',$(1))'
MK_USER_SYSROOT := $(SYSROOT)
ifneq ($(strip $(MK_USER_SYSROOT)),)
ifneq ($(shell test -d $(call mk_shell_quote,$(MK_USER_SYSROOT)) && printf yes),yes)
$(error SYSROOT=$(MK_USER_SYSROOT) is not a directory)
endif
else ifneq ($(and $(MK_CROSS_TRIPLE),$(filter default undefined,$(MK_CC_ORIGIN))),)
MK_USER_SYSROOT := $(shell \
    compiler=$(call mk_shell_quote,$(CROSS_COMPILE)gcc); \
    sysroot=$$("$$compiler" -print-sysroot 2>/dev/null); \
    if [ -d "$$sysroot" ] && [ "$$sysroot" != / ]; then \
        printf '%s' "$$sysroot"; \
    else \
        libc=$$("$$compiler" -print-file-name=libc.so 2>/dev/null); \
        if [ "$${libc#/}" != "$$libc" ] && [ -f "$$libc" ]; then \
            libc=$$(realpath -ms -- "$$libc"); \
            printf '%s\n' "$$libc" | sed -En \
                's#^(.*)/usr/lib(32|64)?(/[^/]+)?/libc\.so$$#\1#p; t; \
                 s#^(.*)/lib(32|64)?(/[^/]+)?/libc\.so$$#\1#p'; \
        fi; \
    fi)
endif
MK_USER_CC := $(CC)$(if $(MK_USER_SYSROOT), --sysroot=$(call mk_shell_quote,$(MK_USER_SYSROOT)))

MK_COMPILER_TARGET := $(strip $(shell printf '%s\n' \
    '#if defined(__x86_64__)' x86_64 '#elif defined(__aarch64__)' aarch64 \
    '#elif defined(__riscv) && __riscv_xlen == 64' riscv64 \
    '#elif defined(__riscv) && __riscv_xlen == 32' riscv32 '#else' unknown '#endif' \
    '#ifdef __linux__' os_linux '#else' os_other '#endif' \
    '#if defined(__clang__)' clang '#elif defined(__GNUC__)' gcc '#else' unknown '#endif' | \
    $(MK_USER_CC) $(CFLAGS) -E -P -x c -))
ifneq ($(.SHELLSTATUS),0)
$(error cannot query the target of CC=$(CC). Check that the compiler and requested flags are available)
endif
MK_ARCH := $(word 1,$(MK_COMPILER_TARGET))
MK_TARGET_OS := $(word 2,$(MK_COMPILER_TARGET))
MK_FAMILY := $(word 3,$(MK_COMPILER_TARGET))
ifneq ($(MK_TARGET_OS),os_linux)
$(error CC=$(CC) does not target Linux; choose a Linux compiler and sysroot)
endif
ifeq ($(filter gcc clang,$(MK_FAMILY)),)
$(error CC=$(CC) must be GCC or Clang)
endif
ifeq ($(filter $(MK_ARCH),$(or $(SUPPORTED_ARCHES),x86_64 aarch64 riscv64 riscv32)),)
$(error unsupported compiler target architecture '$(MK_ARCH)'; supported: $(or $(SUPPORTED_ARCHES),x86_64 aarch64 riscv64 riscv32))
endif
ifneq ($(MK_REQUESTED_ARCH),)
ifneq ($(MK_ARCH),$(MK_REQUESTED_ARCH))
$(error requested $(MK_REQUESTED_ARCH)-linux, but CC=$(CC) produces $(MK_ARCH)-linux. Select the matching compiler and target flags)
endif
endif

MK_TARGET := $(MK_ARCH)-linux-$(MK_FAMILY)
MK_LINK_DRIVER := $(if $(filter clang,$(MK_FAMILY)),lld$(MK_LLVM_SUFFIX),bfd)
MK_LDFLAGS := $(if $(filter -fuse-ld=%,$(LDFLAGS)),,-fuse-ld=$(MK_LINK_DRIVER)) $(LDFLAGS)
MK_GPROF := $(if $(filter gcc,$(MK_FAMILY)),-pg)
MK_CC_PATH := $(shell command -v $(firstword $(CC)) 2> /dev/null)
MK_CC_HASH := $(shell printf '%s\n' $(call mk_shell_quote,$(MK_USER_CC)) \
    $(call mk_shell_quote,$(CFLAGS)) $(call mk_shell_quote,$(MK_LDFLAGS)) | md5sum | cut -c1-8)
MK_PROBE := $(BUILD_DIR)/$(MK_TARGET)/probe.mk

MK_DEBUG_CFLAGS := \
	-O0 -ggdb3 -fdebug-macro -fno-builtin -fno-inline -fno-omit-frame-pointer \
	-mno-omit-leaf-frame-pointer -fno-optimize-sibling-calls -fasynchronous-unwind-tables \
	-fno-stack-protector -fno-stack-clash-protection -fcf-protection=none \
	-mbranch-protection=none -fno-ret-protector -U_FORTIFY_SOURCE -ffp-contract=off \
	-mno-relax -fno-eliminate-unused-debug-types -fkeep-inline-functions \
	-fkeep-static-functions -fkeep-persistent-storage-variables -grecord-gcc-switches \
	$(MK_GPROF) -fno-pie
MK_DEBUG_LDFLAGS := $(MK_GPROF) -no-pie -rdynamic -Wl,--build-id
MK_RELEASE_CFLAGS := \
	-O2 -g -fexceptions -fasynchronous-unwind-tables -fstack-protector-strong \
	-fstack-clash-protection -fno-omit-frame-pointer -mno-omit-leaf-frame-pointer \
	-fcf-protection=full -mbranch-protection=standard -U_FORTIFY_SOURCE \
	-D_FORTIFY_SOURCE=3 -DNDEBUG -fPIE
MK_RELEASE_LDFLAGS := \
	-pie -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,pack-relative-relocs \
	-Wl,--as-needed -Wl,--build-id
MK_LTO_gcc := -flto=auto -fno-fat-lto-objects
MK_LTO_clang := -flto=thin
ifeq ($(origin MK_LTO_$(MK_FAMILY)),undefined)
$(error no LTO configuration for compiler family '$(MK_FAMILY)')
endif
MK_STATIC_DROP_debug := -no-pie -rdynamic
MK_STATIC_DROP_release := -pie

mk_probe_compile = \
	acc=; drop=; \
	for flag in $(3); do \
	    if $(MK_USER_CC) -Werror $$acc $$flag -x c -c /dev/null \
	        -o $(@D)/probe.o > /dev/null 2>&1; then \
	        acc="$$acc $$flag"; \
	        printf '$(1) += %s\n' "$$flag" >> $@.tmp; \
	    else \
	        drop="$$drop $$flag"; \
	    fi; \
	done; \
	echo "=> $(2):$$acc"; \
	[ -z "$$drop" ] || echo "=> $(2) dropped:$$drop"

mk_probe_link = \
	acc=; drop=; \
	for flag in $(3); do \
	    if printf 'int main(void) { return 0; }\n' | \
	        $(MK_USER_CC) -Werror $(4) $$acc $$flag -x c - -o $(@D)/probe.out \
	            $(MK_LDFLAGS) -Wl,--fatal-warnings > /dev/null 2>&1; then \
	        acc="$$acc $$flag"; \
	        printf '$(1) += %s\n' "$$flag" >> $@.tmp; \
	    else \
	        drop="$$drop $$flag"; \
	    fi; \
	done; \
	echo "=> $(2):$$acc"; \
	[ -z "$$drop" ] || echo "=> $(2) dropped:$$drop"

include $(MK_PROBE)
ifneq ($(MK_PROBED_TOOLCHAIN),$(MK_CC_HASH))
.PHONY: mk-refresh-probe
$(MK_PROBE): mk-refresh-probe
endif
$(MK_PROBE): $(MK_FILE) $(MK_CC_PATH)
	@mkdir -p $(@D)
	@if ! $(MK_USER_CC) -Werror -x c -c /dev/null -o $(@D)/probe.o > /dev/null 2>&1; then \
	    echo "CC=$(MK_USER_CC) cannot compile an empty file with -Werror;"; \
	    echo "pass link-only flags such as -fuse-ld in LDFLAGS"; \
	    exit 1; \
	fi
	@printf 'MK_PROBED_TOOLCHAIN := %s\n' '$(MK_CC_HASH)' > $@.tmp
	@ver=$$($(MK_USER_CC) -dumpfullversion 2> /dev/null || $(MK_USER_CC) -dumpversion); \
	echo "=> target: $(MK_TARGET), $(MK_USER_CC) $$ver"; \
	echo "=> common flags: $(strip $(MK_COMMON_CFLAGS))"; \
	$(call mk_probe_compile,MK_DEBUG_CFLAGS_OK,debug,$(MK_DEBUG_CFLAGS)); \
	$(call mk_probe_link,MK_DEBUG_LDFLAGS_OK,debug link,$(MK_DEBUG_LDFLAGS),-fno-pie); \
	$(call mk_probe_compile,MK_RELEASE_CFLAGS_OK,release,$(MK_RELEASE_CFLAGS)); \
	$(call mk_probe_link,MK_RELEASE_LDFLAGS_OK,release link,$(MK_RELEASE_LDFLAGS),-fPIE); \
	if printf 'int main(void) { return 0; }\n' | \
	    $(MK_USER_CC) -O2 $(MK_LTO_$(MK_FAMILY)) -x c - -o $(@D)/probe.out $(MK_LDFLAGS) \
	        > /dev/null 2>&1; then \
	    printf 'MK_LTO_OK := %s\n' '$(MK_LTO_$(MK_FAMILY))' >> $@.tmp; \
	    echo "=> release link-time optimization (LTO): $(MK_LTO_$(MK_FAMILY))"; \
	else \
	    echo "=> release link-time optimization (LTO) dropped: $(MK_LTO_$(MK_FAMILY))"; \
	fi; \
	rm -f $(@D)/probe.o $(@D)/probe.out
	@mv $@.tmp $@

ifneq ($(filter sanitize check,$(patsubst all,$(MK_ALL_$(PROFILE)),$(MK_GOALS))),)
MK_SANITIZE_OK := $(shell \
	probe=$$(mktemp) || exit 0; \
	printf 'int main(void) { return 0; }\n' | \
	    $(MK_USER_CC) -fsanitize=$(SANITIZE) -x c - -o "$$probe" > /dev/null 2>&1 && echo yes; \
	rm -f "$$probe")
endif

MK_CLANG_WARNINGS := $(if $(filter clang,$(MK_FAMILY)),-Wno-language-extension-token)
MK_COMMON_CFLAGS = \
	-std=$(STD) -Wall -Wextra -pedantic -Wshadow -Wno-unused-parameter -Wformat \
	-Werror=format-security $(MK_CLANG_WARNINGS) $(WARNINGS_EXTRA) $(CFLAGS_EXTRA) \
	$(CPPFLAGS_EXTRA)
MK_CFLAGS_debug = $(MK_DEBUG_CFLAGS_OK) $(CFLAGS_EXTRA_debug)
MK_LDFLAGS_debug = $(MK_DEBUG_LDFLAGS_OK)
MK_CFLAGS_sanitize = \
	$(MK_DEBUG_CFLAGS_OK) -fsanitize=$(SANITIZE) -fno-sanitize-recover=all \
	$(CFLAGS_EXTRA_sanitize)
MK_LDFLAGS_sanitize = $(MK_DEBUG_LDFLAGS_OK) -fsanitize=$(SANITIZE)
MK_CFLAGS_release = $(MK_RELEASE_CFLAGS_OK) $(MK_LTO_OK) $(CFLAGS_EXTRA_release)
MK_LDFLAGS_release = $(MK_RELEASE_LDFLAGS_OK) $(MK_LTO_OK)

mk_srcs = $(or $($(1)_SRCS),$(1).c)
mk_objs = $(addprefix $(BUILD_DIR)/$(MK_TARGET)/$(1)/,$(patsubst %.c,%.o,$(2)))
mk_bin = $(BIN_DIR)/$(MK_TARGET)/$(1)/$(2)
mk_ldflags = $(if $($(2)_STATIC),$(filter-out $(MK_STATIC_DROP_$(1)),$(MK_LDFLAGS_$(1))) \
	-static,$(MK_LDFLAGS_$(1)))

MK_PROGRAMS_debug := $(PROGRAMS)
MK_PROGRAMS_sanitize := $(foreach p,$(PROGRAMS),$(if $($(p)_STATIC),,$(p)))
MK_PROGRAMS_release := $(PROGRAMS)
MK_PROGRAMS_static := $(strip $(foreach p,$(PROGRAMS),$(if $($(p)_STATIC),$(p))))
MK_MODES := debug sanitize release

define mk_mode_rules
$(BUILD_DIR)/$(MK_TARGET)/$(1)/%.o: %.c $(MK_PROJECT) $(MK_FILE) $(MK_PROBE)
	@mkdir -p $$(@D)
	$$(MK_USER_CC) $$(MK_COMMON_CFLAGS) $$(MK_CFLAGS_$(1)) -MMD -MP $$(CFLAGS) -c $$< -o $$@
endef

define mk_prog_rules
$(call mk_bin,$(1),$(2)): $(call mk_objs,$(1),$(call mk_srcs,$(2)) $(LIB_SRCS))
	@mkdir -p $$(@D)
	$$(MK_USER_CC) $$(MK_CFLAGS_$(1)) $$(CFLAGS) $$^ -o $$@ \
		$$(call mk_ldflags,$(1),$(2)) $$(LDFLAGS_EXTRA) $$(MK_LDFLAGS) $$(LDLIBS)
endef

$(foreach m,$(MK_MODES),$(eval $(call mk_mode_rules,$(m))))
$(foreach m,$(MK_MODES),$(foreach p,$(MK_PROGRAMS_$(m)),$(eval $(call mk_prog_rules,$(m),$(p)))))
$(foreach p,$(PROGRAMS),$(eval $(p): $(call mk_bin,$(PROFILE),$(p))))

# Facts that scripts/audit-binaries.py checks each program against, one programs.json per mode.
mk_bool = $(if $(1),true,false)
mk_fact = {"path": "$(1)", "c": true, "gprof": $(call mk_bool,$(filter -pg,$(MK_DEBUG_CFLAGS_OK))), \
	"static": $(call mk_bool,$($(1)_STATIC)), "hosted": true}
mk_manifest_entries = $(subst }$(space){,}$(comma)$(newline)    {,$(foreach \
	p,$(MK_PROGRAMS_$(1)),$(call mk_fact,$(p))))
define mk_manifest
$(file >$(BIN_DIR)/$(MK_TARGET)/$(1)/programs.json,{
  "sanitize": "$(SANITIZE)",
  "programs": [
    $(call mk_manifest_entries,$(1))
  ]
})
endef

MK_ALL_OBJS := $(sort $(foreach m,$(MK_MODES),$(call mk_objs,$(m),$(LIB_SRCS)) \
	$(foreach p,$(MK_PROGRAMS_$(m)),$(call mk_objs,$(m),$(call mk_srcs,$(p))))))
-include $(MK_ALL_OBJS:.o=.d)

all: $(MK_ALL_$(PROFILE)) $(EXTRA_ALL)
	@$(mk_refresh_compdb)

debug: $(foreach p,$(MK_PROGRAMS_debug),$(call mk_bin,debug,$(p))) $(EXTRA_DEBUG)
	@$(call mk_manifest,debug)
	@echo "=> debug: $(call mk_count,$(MK_PROGRAMS_debug),program,programs)" \
	    "in $(BIN_DIR)/$(MK_TARGET)/debug/"
	@$(if $(filter debug,$(MK_GOALS)),$(mk_refresh_compdb))

ifeq ($(MK_SANITIZE_OK),yes)
MK_SANITIZE_STATIC_NOTE := $(if $(MK_PROGRAMS_static),; static$(comma) so not sanitized: \
	$(MK_PROGRAMS_static))
sanitize: $(foreach p,$(MK_PROGRAMS_sanitize),$(call mk_bin,sanitize,$(p)))
	@$(call mk_manifest,sanitize)
	@echo "=> sanitize ($(SANITIZE)):" \
	    "$(call mk_count,$(MK_PROGRAMS_sanitize),program,programs)" \
	    "in $(BIN_DIR)/$(MK_TARGET)/sanitize/$(MK_SANITIZE_STATIC_NOTE)"
	@$(if $(filter sanitize,$(MK_GOALS)),$(mk_refresh_compdb))
else
sanitize:
ifeq ($(MK_GOALS),sanitize)
	@echo "error: $(MK_USER_CC) cannot link -fsanitize=$(SANITIZE) for $(MK_TARGET)" >&2
	@exit 1
else
	@echo "=> sanitize ($(SANITIZE)): skipped, $(MK_USER_CC) cannot link -fsanitize=$(SANITIZE)"
endif
endif

release: $(foreach p,$(MK_PROGRAMS_release),$(call mk_bin,release,$(p))) $(EXTRA_RELEASE)
	@$(call mk_manifest,release)
	@echo "=> release: $(call mk_count,$(MK_PROGRAMS_release),program,programs)" \
	    "in $(BIN_DIR)/$(MK_TARGET)/release/"
	@$(if $(filter release,$(MK_GOALS)),$(mk_refresh_compdb))

MK_COMPDB_SRCS := $(sort $(LIB_SRCS) $(foreach p,$(PROGRAMS),$(call mk_srcs,$(p))))
MK_MISSING_SRCS := $(foreach s,$(MK_COMPDB_SRCS),$(if $(wildcard $(s)),,$(s)))
ifneq ($(strip $(MK_MISSING_SRCS)),)
$(error missing declared source files: $(MK_MISSING_SRCS))
endif
# GCC-only flags that clang tools reject; every compile database leaves them out.
MK_CLANG_DROP := -fkeep-inline-functions -fkeep-static-functions
mk_json_list = $(subst $(space),$(comma)$(space),$(strip $(foreach a,$(1),"$(a)")))
mk_compdb_args = $(filter-out $(2),$(MK_COMMON_CFLAGS) $(MK_CFLAGS_$(PROFILE)) $(CFLAGS)) \
	-c $(1) -o $(call mk_objs,$(PROFILE),$(1))
mk_json_arg = "$(subst ",\",$(subst \,\\,$(1)))"
mk_compdb_sysroot = $(if $(MK_USER_SYSROOT),$(call mk_json_arg,--sysroot=$(MK_USER_SYSROOT))$(comma) )
mk_compdb_entry = {"directory": "$(CURDIR)", "file": "$(CURDIR)/$(1)", \
	"arguments": [$(call mk_json_list,$(CC))$(comma) $(mk_compdb_sysroot)$(call \
	    mk_json_list,$(call mk_compdb_args,$(1),$(2)))]}

compdb: compile_commands.json $(EXTRA_COMPDB)

mk_compdb_body = $(subst }$(space){,}$(comma)$(newline){,$(foreach \
	s,$(MK_COMPDB_SRCS),$(call mk_compdb_entry,$(s),$(1))))
mk_write_compdb_to = $(file >$(1),[$(newline)$(call mk_compdb_body,$(2))$(newline)])
mk_write_compdb = $(call mk_write_compdb_to,compile_commands.json.tmp,$(MK_CLANG_DROP))

mk_compdb_state = \
	if cmp -s compile_commands.json.tmp compile_commands.json; then \
	    rm -f compile_commands.json.tmp; \
	    state=unchanged; \
	else \
	    mv compile_commands.json.tmp compile_commands.json; \
	    state=written; \
	fi
mk_compdb_report = \
	echo "=> compile_commands.json:" \
	    "$(call mk_count,$(MK_COMPDB_SRCS),entry,entries) with the $(PROFILE) flags, $$state"
mk_refresh_compdb = $(if $(wildcard compile_commands.json), \
	$(mk_write_compdb)$(mk_compdb_state); \
	[ $$state = unchanged ] || $(mk_compdb_report),:)

compile_commands.json: $(MK_PROBE) FORCE
	@$(mk_write_compdb)
	@$(mk_compdb_state); $(mk_compdb_report)

FORCE:

MK_UNUSED_DEFS = $(filter -D% -U%,$(MK_CFLAGS_$(PROFILE)))

unused:
	@if command -v $(CLANG) > /dev/null 2>&1; then \
	    echo "=> unused (clang): -Wunused -Wunused-parameter -Wunused-macros over" \
	        "$(call mk_count,$(MK_COMPDB_SRCS),source,sources) with $(PROFILE) defs"; \
	    for s in $(MK_COMPDB_SRCS); do \
	        $(CLANG) -fsyntax-only $(MK_COMMON_CFLAGS) $(MK_UNUSED_DEFS) -Wno-everything \
	            -Wunused -Wunused-parameter -Wunused-macros $$s; \
	    done; \
	else \
	    echo "=> unused (clang): skipped, $(CLANG) not found"; \
	fi
	@if command -v $(CPPCHECK) > /dev/null 2>&1; then \
	    echo "=> unused (cppcheck): unusedFunction over" \
	        "$(call mk_count,$(MK_COMPDB_SRCS),source,sources)"; \
	    $(CPPCHECK) --std=$(patsubst gnu%,c%,$(STD)) --enable=unusedFunction --quiet \
	        $(CPPFLAGS_EXTRA) $(MK_UNUSED_DEFS) \
	        --template='{file}:{line}:{column}: {severity}: {message} [{id}]' \
	        $(MK_COMPDB_SRCS) 2>&1 | grep '\[unusedFunction\]' || true; \
	else \
	    echo "=> unused (cppcheck): skipped, $(CPPCHECK) not found"; \
	fi

MK_CROSS := $(if $(and $(filter Linux,$(MK_HOST_OS)),$(filter $(MK_HOST_ARCH),$(MK_ARCH))),,yes)
MK_FLAG_SYSROOT := $(patsubst --sysroot=%,%,$(filter --sysroot=%,$(CC) $(CFLAGS) $(LDFLAGS)))
MK_SYSROOT := $(if $(MK_CROSS),$(or $(MK_USER_SYSROOT),$(MK_FLAG_SYSROOT),$(shell \
	$(MK_USER_CC) -print-sysroot 2> /dev/null)))
MK_QEMU := $(if $(MK_CROSS),$(shell command -v qemu-$(MK_ARCH) 2> /dev/null))
EMULATOR ?= $(if $(MK_QEMU),qemu-$(MK_ARCH) -cpu max$(if $(MK_SYSROOT), -L $(call mk_shell_quote,$(MK_SYSROOT))))
MK_CAN_RUN := $(if $(MK_CROSS),$(if $(EMULATOR),yes),yes)
MK_CHECK_MODES := debug $(if $(filter yes,$(MK_SANITIZE_OK)),sanitize) release
MK_TEST_ENV := ASAN_OPTIONS=detect_leaks=1 UBSAN_OPTIONS=print_stacktrace=1

mk_run_tests = $(foreach t,$(TESTS), \
	echo "=> check ($(1)): $(t)"; \
	( $(call $(t)_TEST,$(BIN_DIR)/$(MK_TARGET)/$(1),$(if $(MK_CROSS),$(EMULATOR))) ) || \
	    { echo "=> check ($(1)): $(t) failed"; exit 1; };)
mk_check_skip = \
	echo "=> check ($(1)): tests skipped$(comma)" \
	    "no qemu-$(MK_ARCH) to run $(MK_ARCH) programs on $(MK_HOST_ARCH)";
mk_check_mode = \
	$(MAKE) --no-print-directory $(1); \
	$(if $(TESTS),$(if $(MK_CAN_RUN),$(call mk_run_tests,$(1)),$(call mk_check_skip,$(1))), \
	    echo "=> check ($(1)): no tests defined";)

MK_CHECK_MODES_TEXT := $(subst $(space),$(comma)$(space),$(strip $(MK_CHECK_MODES)))
MK_CHECK_SUMMARY := $(if $(and $(TESTS),$(MK_CAN_RUN)),the $(MK_CHECK_MODES_TEXT) tests passed, \
	built every mode$(comma) no tests run)

check:
	@set -e; export $(MK_TEST_ENV); \
	$(foreach m,$(MK_CHECK_MODES),$(call mk_check_mode,$(m))) \
	$(if $(filter yes,$(MK_SANITIZE_OK)),, \
	    echo "=> check (sanitize): skipped$(comma) $(CC) cannot link -fsanitize=$(SANITIZE)";) \
	echo "=> check: $(MK_CHECK_SUMMARY)"

MK_CLANG_DIR = $(BUILD_DIR)/$(MK_TARGET)/$(PROFILE)-compdb
MK_TIDY_DROP := -clang-analyzer-security.insecureAPI.DeprecatedOrUnsafeBufferHandling
MK_TIDY_DEFAULT := clang-analyzer-*$(comma)clang-diagnostic-*$(comma)$(MK_TIDY_DROP)
MK_TIDY_CHECKS := $(if $(wildcard .clang-tidy),,--checks=$(MK_TIDY_DEFAULT))
MK_TIDY_DEFAULT_LABEL := clang-analyzer-* and clang-diagnostic-*
MK_TIDY_LABEL := $(if $(MK_TIDY_CHECKS),$(MK_TIDY_DEFAULT_LABEL),the checks of .clang-tidy)
MK_HEADERS := $(or $(CLANGD_HEADERS),$(filter %.h,$(MK_INDEX_SRCS)))

mk_clang_compdb = $(shell mkdir -p $(MK_CLANG_DIR))$(call \
	mk_write_compdb_to,$(MK_CLANG_DIR)/compile_commands.json,$(MK_CLANG_DROP))

tidy:
	@command -v $(CLANG_TIDY) > /dev/null 2>&1 || \
	    { echo "=> tidy: $(CLANG_TIDY) not found"; exit 1; }
	@$(mk_clang_compdb)
	@echo "=> tidy: $(MK_TIDY_LABEL) over" \
	    "$(call mk_count,$(MK_COMPDB_SRCS),source,sources) with the $(PROFILE) flags"
	@$(CLANG_TIDY) -p $(MK_CLANG_DIR) --quiet --extra-arg=-Wno-language-extension-token \
	    $(if $(MK_TIDY_CHECKS),'$(MK_TIDY_CHECKS)') \
	    $(MK_COMPDB_SRCS) || { echo "=> tidy: clang-tidy reported errors"; exit 1; }
	@echo "=> tidy: no errors"

clangd-check:
	@command -v $(CLANGD) > /dev/null 2>&1 || \
	    { echo "=> clangd-check: $(CLANGD) not found"; exit 1; }
	@$(mk_clang_compdb)
	@echo "=> clangd-check: clangd over" \
	    "$(call mk_count,$(MK_COMPDB_SRCS) $(MK_HEADERS),file,files) with the $(PROFILE) flags"
	@errors=0; \
	for file in $(MK_COMPDB_SRCS) $(MK_HEADERS); do \
	    found=$$($(CLANGD) --compile-commands-dir=$(MK_CLANG_DIR) --check=$$file 2>&1 | \
	        grep 'E\[' | grep -v -e 'tweak:' -e 'Failed to resolve URI' || true); \
	    if [ -n "$$found" ]; then \
	        echo "$$file:"; \
	        printf '%s\n' "$$found" | sed 's/^/  /'; \
	        errors=$$((errors + $$(printf '%s\n' "$$found" | wc -l))); \
	    fi; \
	done; \
	if [ $$errors -gt 0 ]; then \
	    echo "=> clangd-check: clangd reported $$errors errors"; \
	    exit 1; \
	fi
	@echo "=> clangd-check: no errors"

endif

index: compdb tags cscope

tags:
	@if command -v $(CTAGS) > /dev/null 2>&1; then \
	    $(CTAGS) -f tags $(MK_INDEX_SRCS) $(EXTRA_INDEX_SRCS) && \
	    echo "=> tags: $(call mk_count,$(MK_INDEX_SRCS) $(EXTRA_INDEX_SRCS),file,files)"; \
	else \
	    echo "=> tags: skipped, $(CTAGS) not found"; \
	fi

cscope:
	@if command -v $(CSCOPE) > /dev/null 2>&1; then \
	    printf '%s\n' $(MK_INDEX_SRCS) $(EXTRA_INDEX_SRCS) > cscope.files && \
	    $(CSCOPE) -bkqu -i cscope.files && \
	    echo "=> cscope.out:" \
	        "$(call mk_count,$(MK_INDEX_SRCS) $(EXTRA_INDEX_SRCS),file,files)"; \
	else \
	    echo "=> cscope.out: skipped, $(CSCOPE) not found"; \
	fi

clean-index: $(EXTRA_CLEAN_INDEX)
	@rm -f $(MK_INDEX_FILES)
	@echo "=> clean-index: removed compile_commands.json, tags and cscope.*"

clean: $(EXTRA_CLEAN)
	@rm -rf $(BIN_DIR) $(BUILD_DIR)
	@echo "=> clean: removed $(BIN_DIR)/ and $(BUILD_DIR)/"

distclean: clean clean-index $(EXTRA_DISTCLEAN)
	@rm -rf $(MK_TOOL_OUTPUTS) $(MK_CACHES)
	@echo "=> distclean: removed tool outputs (gmon.out, perf.data, uftrace.data," \
	    "core, valgrind) and $(MK_CACHES)/"

format:
	@$(CLANG_FORMAT) -i $(MK_FORMAT_SRCS)
	@echo "=> format: $(call mk_count,$(MK_FORMAT_SRCS),file,files) formatted in place"

format-check:
	@$(CLANG_FORMAT) --dry-run --Werror $(MK_FORMAT_SRCS)
	@echo "=> format-check: $(call mk_count,$(MK_FORMAT_SRCS),file,files) already formatted"

check-column-limit:
	@if ! command -v $(PYTHON3) > /dev/null 2>&1; then \
	    echo "=> check-column-limit: skipped, $(PYTHON3) not found"; \
	elif ! command -v $(CLANG_FORMAT) > /dev/null 2>&1; then \
	    echo "=> check-column-limit: skipped, $(CLANG_FORMAT) not found"; \
	else \
	    $(PYTHON3) -I $(SCRIPTS_DIR)/check-column-limit.py '$(COLUMN_LIMIT)' $(CLANG_FORMAT) \
	        $(MK_FORMAT_SRCS); \
	fi

audit:
	@if command -v $(PYTHON3) > /dev/null 2>&1; then \
	    $(PYTHON3) -I $(SCRIPTS_DIR)/audit-binaries.py $(BIN_DIR); \
	else \
	    echo "=> audit: skipped, $(PYTHON3) not found"; \
	fi

MK_HELP_PROGS = $(if $(PROGRAMS),'' 'programs ($(words $(PROGRAMS))):' \
	$(foreach p,$(wordlist 1,$(MK_HELP_LIST),$(PROGRAMS)),'  $(p)') \
	$(if $(MK_HELP_MORE),'  ... $(words $(MK_HELP_MORE)) more; make list prints every program'))

help:
	@printf '%s\n' \
	    'usage: make [goal ...] [VARIABLE=value ...]' \
	    '' \
	    'goals:' \
	    '  all           debug and sanitize builds, or release with PROFILE=release' \
	    '  debug         -O0, full debug info, gprof with GCC, no default hardening, no PIE' \
	    '  sanitize      the debug flags plus -fsanitize=SANITIZE' \
	    '  release       -O2, hardened, PIE, link-time optimization (LTO)' \
	    '  index         compile_commands.json with the PROFILE flags, tags and cscope.out' \
	    '  compdb        compile_commands.json only (tags and cscope make the other two)' \
	    '  clean-index   remove compile_commands.json, tags and cscope.*' \
	    '  clean         remove bin/ and build/' \
	    '  distclean     clean, clean-index, tool outputs and .cache/' \
	    '  unused        unused diagnostics (clang) and unused functions (cppcheck)' \
	    '  format        clang-format sources in place (format-check only checks)' \
	    '  check-column-limit' \
	    '                lines over $(COLUMN_LIMIT) columns (tab stops from .clang-format)' \
	    '  check         build every mode and run tests (cross builds under EMULATOR)' \
	    '  audit         verify built binaries match target and mode (audit-binaries.py)' \
	    '  tidy          clang-tidy over every source with the PROFILE flags' \
	    '  clangd-check  clangd parses every source and header and prints its errors' \
	    '  list          print every program' \
	    $(EXTRA_HELP_GOALS) \
	    '  help          print this help' \
	    '' \
	    'variables:' \
	    '  PROFILE=debug|release  mode for all, index, unused, tidy, clangd-check (debug)' \
	    '  SANITIZE=<list>        sanitizers, comma-separated (default address,undefined)' \
	    '  CROSS_COMPILE=<prefix> cross toolchain prefix, e.g. aarch64-linux-gnu- (gcc)' \
	    '  LLVM=1                 clang and lld; with CROSS_COMPILE, its target and sysroot' \
	    '  SYSROOT=<dir>          headers and libraries for user programs and QEMU user mode' \
	    '  CC=<compiler>          default: host cc; name a compiler to override it' \
	    '  TARGET_ARCH=<arch>     verify the architecture named here against the compiler' \
	    '  EMULATOR=<command>     cross test runner (default qemu-<arch> -L <sysroot>)' \
	    $(EXTRA_HELP_VARIABLES) \
	    '' \
	    'Each mode builds into bin/<target>/<mode>/ from build/<target>/, where <target> is' \
	    '<arch>-linux-<cc>, for example bin/x86_64-linux-gcc/debug/. Goals run in order.' \
	    'Tab completion: source $(SCRIPTS_DIR)/shell-completion.sh in Bash or Zsh.' \
	    $(MK_HELP_PROGS)

list:
	@printf '%s\n' $(PROGRAMS)

completion-list:
	@printf '%s\n' $(MK_STANDARD_GOALS) $(PROGRAMS) $(EXTRA_COMPLETION_GOALS) \
	    PROFILE=debug PROFILE=release SANITIZE=address,undefined \
	    CROSS_COMPILE= LLVM=0 LLVM=1 CC= SYSROOT= TARGET_ARCH= EMULATOR= $(EXTRA_COMPLETION_OPTIONS)

endif
