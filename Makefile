STD := gnu11
SUPPORTED_ARCHES := x86_64 aarch64
WARNINGS_EXTRA := \
	-Wformat=2 -Wstrict-prototypes -Wmissing-prototypes -Wpointer-arith -Wcast-qual \
	-Wwrite-strings -Wvla -Wundef -Wnull-dereference -Wimplicit-fallthrough \
	-Wdouble-promotion -Wconversion -Wsign-conversion
ARCH_LSE ?= 0
ifneq ($(words $(filter 0 1,$(ARCH_LSE))) $(words $(ARCH_LSE)),1 1)
$(error ARCH_LSE takes 0 or 1, not '$(ARCH_LSE)')
endif
ATOMICS_MARCH = $(if $(filter aarch64,$(MK_ARCH)),\
	$(if $(filter 1,$(ARCH_LSE)),-march=armv8.1-a,-march=armv8-a))
CFLAGS_EXTRA = -pthread $(ATOMICS_MARCH)
CFLAGS_EXTRA_debug := -DSPINLOCK_DEBUG
CFLAGS_EXTRA_sanitize := -DSPINLOCK_DEBUG -ftls-model=local-exec
LDLIBS := -pthread

PROGRAMS := spinlock_test spinlock_check
spinlock_test_SRCS := spinlock.c spinlock_test.c main.c
spinlock_check_SRCS := spinlock.c spinlock_check.c

TESTS := spinlock_check benchmark_smoke
spinlock_check_TEST = $(2) $(1)/spinlock_check
benchmark_smoke_TEST = \
	out=$$($(2) $(1)/spinlock_test -t 4 -l 0 -i 50000) && \
	total=$$(printf '%s\n' "$$out" | grep -c 'Atomic Count') && \
	ok=$$(printf '%s\n' "$$out" | grep -c 'Atomic Count.*(OK)$$') && \
	[ "$$ok" -eq "$$total" ] && \
	echo "benchmark smoke run passed: $$ok of $$total atomic counts OK" || \
	{ printf '%s\n' "$$out"; false; }

EXTRA_HELP_VARIABLES := \
	'  ARCH_LSE=0|1           aarch64: 1 uses v8.1 LSE (-march=armv8.1-a), 0 uses LL/SC' \
	'                         (-march=armv8-a, default); run make clean after changing'

EXTRA_COMPLETION_OPTIONS := ARCH_LSE=0 ARCH_LSE=1

include build.mk

ifneq ($(MK_ARCH),)
ifeq ($(ARCH_LSE),1)
ifneq ($(MK_ARCH),aarch64)
$(error ARCH_LSE=1 is supported on aarch64 only, not '$(MK_ARCH)')
endif
endif
endif
