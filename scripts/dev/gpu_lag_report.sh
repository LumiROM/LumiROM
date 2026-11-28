#!/bin/bash
#
# GPU stall report: tells "the whole phone is slow" apart from "one app is
# hammering the GPU". logcat says nothing about this because the stall lives
# below the framework: the pointers are the ftrace gpu/mali events and the
# Mali kbase driver messages in dmesg.
#
# Usage:
#   scripts/dev/gpu_lag_report.sh [seconds] [package]
#   scripts/dev/gpu_lag_report.sh 20 org.telegram.messenger.web
#
# Requires adb plus root on the phone (Magisk). Writes a folder under LOGS/.

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1

TRACE_SECONDS="${1:-20}"
PKG="${2:-}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="LOGS/gpu-lag-$STAMP"

REMOTE_SCRIPT=/data/local/tmp/lumi_gpu_trace.sh
REMOTE_TRACE=/data/local/tmp/lumi_gpu.trace
REMOTE_SAMPLES=/data/local/tmp/lumi_gpu.samples

if ! adb get-state >/dev/null 2>&1; then
    echo "gpu_lag_report: no adb device" >&2
    exit 1
fi

if ! adb shell su -c true >/dev/null 2>&1; then
    echo "gpu_lag_report: root needed (ftrace is not readable as shell)" >&2
    exit 1
fi

rsh() {
    adb shell su -c "$1"
}

mkdir -p "$OUT"

echo "gpu_lag_report: capturing $TRACE_SECONDS s into $OUT"

# --- context: build, CPU load, memory, who is on top ------------------------
{
    adb shell 'getprop ro.build.display.id'
    adb shell 'getprop ro.build.PDA'
    adb shell 'getprop ro.build.version.release'
    adb shell 'getprop ro.build.version.oneui'
    echo
    adb shell 'cat /proc/loadavg'
    echo
    adb shell 'grep -E "MemTotal|MemAvailable|SwapTotal|SwapFree" /proc/meminfo'
    echo
    adb shell 'top -n 1 -b' 2>/dev/null | sed -n '4,16p'
} > "$OUT/context.txt" 2>&1

if [ -n "$PKG" ]; then
    {
        echo "== $PKG =="
        adb shell "pidof $PKG"
        adb shell "dumpsys meminfo $PKG 2>/dev/null | grep -E 'TOTAL PSS|TOTAL RSS'"
        P="$(adb shell "pidof $PKG" | tr -d '\r' | awk '{print $1}')"
        if [ -n "$P" ]; then
            adb shell "top -H -p $P -n 1 -b" 2>/dev/null | sed -n '4,14p'
        fi
        adb shell "dumpsys gfxinfo $PKG 2>/dev/null | grep -E 'Total frames rendered|Janky frames|50th percentile'"
    } > "$OUT/app.txt" 2>&1
fi

# --- driver side: kbase warnings, resets and JIT noise ----------------------
rsh 'dmesg' 2>/dev/null | grep -iE 'kbase|mali|ged|job slot|timed out|soft reset|hard reset' > "$OUT/dmesg-mali.txt" 2>&1

# --- ftrace: who enqueues GPU jobs and which ones never finish --------------
cat > "$OUT/remote_trace.sh" <<EOF
#!/system/bin/sh
cd /sys/kernel/tracing || exit 1
echo 0 > tracing_on
echo > trace
echo 1 > events/gpu/enable
echo 1 > events/mali/enable
echo 1 > tracing_on
: > $REMOTE_SAMPLES
i=0
while [ "\$i" -lt $TRACE_SECONDS ]; do
    sleep 1
    echo "\$(cat /sys/kernel/gpu/gpu_busy) \$(cat /sys/kernel/gpu/gpu_clock)" >> $REMOTE_SAMPLES
    i=\$((i + 1))
done
echo 0 > tracing_on
echo 0 > events/gpu/enable
echo 0 > events/mali/enable
cat trace > $REMOTE_TRACE
chmod 644 $REMOTE_TRACE $REMOTE_SAMPLES
EOF

adb push "$OUT/remote_trace.sh" "$REMOTE_SCRIPT" >/dev/null 2>&1
rsh "sh $REMOTE_SCRIPT" >/dev/null 2>&1

rsh "cat $REMOTE_SAMPLES" > "$OUT/gpu-samples.txt" 2>/dev/null
rsh "cat $REMOTE_TRACE" > "$OUT/gpu.trace" 2>/dev/null

# --- summary ---------------------------------------------------------------
avg="$(awk '{gsub(/%/,""); s+=$1; n++} END{if (n) printf "%d", s/n; else print "0"}' "$OUT/gpu-samples.txt" 2>/dev/null)"
peak="$(awk '{gsub(/%/,""); if ($1 > m) m=$1} END{printf "%d", m+0}' "$OUT/gpu-samples.txt" 2>/dev/null)"
sat="$(awk '{gsub(/%/,""); if ($1 >= 90) c++} END{printf "%d", c+0}' "$OUT/gpu-samples.txt" 2>/dev/null)"
switches="$(grep -c 'gpu_sched_switch' "$OUT/gpu.trace" 2>/dev/null || true)"
enqueues="$(grep -c 'gpu_job_enqueue' "$OUT/gpu.trace" 2>/dev/null || true)"
jit_alloc="$(grep -c 'mali_jit_alloc' "$OUT/gpu.trace" 2>/dev/null || true)"
jit_free="$(grep -c 'mali_jit_free' "$OUT/gpu.trace" 2>/dev/null || true)"
faults="$(grep -c 'mali_mmu_page_fault_grow' "$OUT/gpu.trace" 2>/dev/null || true)"

{
    echo "GPU samples:        $(wc -l < "$OUT/gpu-samples.txt" | tr -d ' ')"
    echo "GPU busy avg/peak:  ${avg}% / ${peak}%  (muestras >=90%: ${sat})"
    echo "job switches:       ${switches:-0} en ${TRACE_SECONDS}s"
    echo "job enqueues:       ${enqueues:-0} en ${TRACE_SECONDS}s"
    echo "jit alloc/free:     ${jit_alloc:-0} / ${jit_free:-0}"
    echo "mmu page faults:    ${faults:-0}"
    echo
    echo "Top ctx/job re-despachados (una entrada con cuenta >3 significa que el"
    echo "GPU scheduler vuelve a lanzar el MISMO job: shader que no termina):"
    grep 'gpu_sched_switch' "$OUT/gpu.trace" 2>/dev/null \
        | sed -E 's/.*next_ctx_id=([0-9]+).*next_job_id=([0-9]+).*/\1 \2/' \
        | grep -v '^0 0$' \
        | sort | uniq -c | sort -rn | head -5
    echo
    echo "Quien enqueuea (hilo de la app + contexto kbase):"
    grep 'gpu_job_enqueue' "$OUT/gpu.trace" 2>/dev/null \
        | sed -E 's/^ *([A-Za-z0-9_.<>-]+-[0-9]+).*ctx_id=([0-9]+).*/\1 ctx=\2/' \
        | sort | uniq -c | sort -rn | head -5
} > "$OUT/summary.txt" 2>&1

cat "$OUT/summary.txt"

echo
echo "Artefactos: $OUT (context.txt app.txt dmesg-mali.txt gpu.trace summary.txt)"
echo "Sin GPU al 100% en las muestras el problema no esta en el driver grafico."
