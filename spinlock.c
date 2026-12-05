#define _POSIX_C_SOURCE 200809L

#include "spinlock.h"

#define SPINLOCK_TICK_CALIBRATION_NS 200000

int g_conf_backoff_min_ns = SPINLOCK_DEFAULT_BACKOFF_MIN_NS;
int g_conf_backoff_max_ns = SPINLOCK_DEFAULT_BACKOFF_MAX_NS;

__thread struct mcs_node g_spin_mcs_thread_local_node;
__thread int g_is_spin_mcs_thread_local_node_in_use = 0;

static unsigned long long gs_ticks_per_ns_q16 = 0;

static inline unsigned long long spin_read_ticks(void)
{
#if defined(__x86_64__)
    unsigned int low_word;
    unsigned int high_word;

    asm volatile("rdtsc" : "=a"(low_word), "=d"(high_word));
    return ((unsigned long long)high_word << 32) | low_word;
#elif defined(__aarch64__)
    unsigned long long virtual_count;

    asm volatile("mrs %0, cntvct_el0" : "=r"(virtual_count));
    return virtual_count;
#else
#error "spinlock.c supports x86-64 (__x86_64__) and aarch64 (__aarch64__) only"
#endif
}

static unsigned long long spin_measure_ticks_per_ns_q16(void)
{
    unsigned long long ticks_per_ns_q16;
#if defined(__x86_64__)
    struct timespec begin_time;

    clock_gettime(CLOCK_MONOTONIC, &begin_time);

    const unsigned long long begin_ticks = spin_read_ticks();
    unsigned long long elapsed_ns;

    do {
        struct timespec now_time;

        clock_gettime(CLOCK_MONOTONIC, &now_time);
        elapsed_ns = ((unsigned long long)(now_time.tv_sec - begin_time.tv_sec) * 1000000000ULL) +
                     (unsigned long long)now_time.tv_nsec - (unsigned long long)begin_time.tv_nsec;
    } while (elapsed_ns < SPINLOCK_TICK_CALIBRATION_NS);
    ticks_per_ns_q16 = ((spin_read_ticks() - begin_ticks) << 16) / elapsed_ns;
#elif defined(__aarch64__)
    unsigned long long counter_frequency_hz;

    asm volatile("mrs %0, cntfrq_el0" : "=r"(counter_frequency_hz));
    ticks_per_ns_q16 = (counter_frequency_hz << 16) / 1000000000ULL;
#else
#error "spinlock.c supports x86-64 (__x86_64__) and aarch64 (__aarch64__) only"
#endif /* defined(__x86_64__) */
    return (ticks_per_ns_q16 > 0) ? ticks_per_ns_q16 : 1;
}

static unsigned long long spin_get_ticks_per_ns_q16(void)
{
    unsigned long long ticks_per_ns_q16 = __atomic_load_n(&gs_ticks_per_ns_q16, __ATOMIC_RELAXED);

    if (__builtin_expect(ticks_per_ns_q16 == 0, 0)) {
        ticks_per_ns_q16 = spin_measure_ticks_per_ns_q16();
        __atomic_store_n(&gs_ticks_per_ns_q16, ticks_per_ns_q16, __ATOMIC_RELAXED);
    }
    return ticks_per_ns_q16;
}

static unsigned int spin_draw_backoff_jitter(void)
{
    static __thread unsigned int s_jitter_state = 0;
    unsigned int jitter_state = s_jitter_state;

    if (jitter_state == 0) {
        jitter_state = (unsigned int)spin_read_ticks() ^
                       (unsigned int)((unsigned long)&s_jitter_state) ^ 0x9E3779B9U;
        if (jitter_state == 0) {
            jitter_state = 0x9E3779B9U;
        }
    }
    jitter_state ^= (jitter_state << 13);
    jitter_state ^= (jitter_state >> 17);
    jitter_state ^= (jitter_state << 5);
    s_jitter_state = jitter_state;
    return jitter_state;
}

void spin_calibrate_backoff_clock(void)
{
    __atomic_store_n(&gs_ticks_per_ns_q16, spin_measure_ticks_per_ns_q16(), __ATOMIC_RELAXED);
}

void spin_wait_backoff(int backoff_ns)
{
    const unsigned long long ticks_per_ns_q16 = spin_get_ticks_per_ns_q16();
    const unsigned long long window_ticks = ((unsigned long long)backoff_ns * ticks_per_ns_q16) >> 16;
    const unsigned int jitter_fraction = spin_draw_backoff_jitter() & 0xFFFFU;
    const unsigned long long jitter_ticks = ((window_ticks / 2) * jitter_fraction) >> 16;
    const unsigned long long wait_ticks = window_ticks - (window_ticks / 2) + jitter_ticks;
    const unsigned long long begin_ticks = spin_read_ticks();

    while (spin_read_ticks() - begin_ticks < wait_ticks) {
        cpu_relax();
    }
}
