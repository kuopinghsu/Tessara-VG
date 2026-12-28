#!/usr/bin/env python3
"""sizes.py - benchmark: the full size of the core against the small one (VG_SMALL in rtl/vg_pkg.sv).

  sizes.py BUILD

BUILD holds the programs of both sizes: rtl/cosim/perf and tiger/tiger_rtl of the full size, rtl/cosim_small/perf
and tiger_small/tiger_rtl of the small one.  Jobs: those of perf.c, one rectangle of 256x192 pixels each, and the
Khronos tiger in three sizes, one operation at a time and as command lists that overlap.  Memory: a latency of 40
clocks, and DDR5-4800 with 32 bits (ddr5.h).  Clocks are at the same frequency for both; the small core may reach
another one.

Results: a table, and all numbers in BUILD/rtl/sizes.csv.  Exit code 0: every operation gave the same result as the
C core.  JOBS: programs at a time, default two thirds of the processors.
"""
import csv
import os
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

SIZES = (("full", "rtl/cosim", "tiger"), ("small", "rtl/cosim_small", "tiger_small"))
MEMORY = (("latency 40", {}), ("DDR5-4800, 32 bits", {"VG_SIM_DDR5": "4800", "VG_SIM_DDR5_BITS": "32"}))
PIXELS = 256 * 192                      # of a job of perf.c
NPERF = 20                              # jobs of perf.c
TIGERS = [(w, b) for w in (64, 128, 512) for b in (0, 16)]    # width, operations per command list


def run(args):
    build, size, mem, job = args
    _, sim, tiger = SIZES[size]
    env = {**os.environ, **MEMORY[mem][1]}
    env.pop("VG_SIM_NOCACHE", None)
    ppm = None
    if isinstance(job, int):
        cwd, cmd = os.path.join(build, sim), ["./perf", str(job), "1"]
    else:
        env["VG_SIM_BATCH"] = str(job[1])
        cwd, ppm = os.path.join(build, tiger), f"sizes_{mem}_{job[0]}_{job[1]}.ppm"
        cmd = ["./tiger_rtl", ppm, str(job[0])]
    r = subprocess.run(["nice"] + cmd, cwd=cwd, env=env, capture_output=True, text=True)
    text = r.stdout + r.stderr
    if ppm and os.path.exists(os.path.join(cwd, ppm)):
        os.remove(os.path.join(cwd, ppm))           # the picture is the same every time
    same = re.search(r"operations compared with the C core, 0 different", text)
    if isinstance(job, int):
        m = re.search(r"^(.+?)\s+(\d+) clocks", text, re.M)
        name, clocks = (m[1].strip(), int(m[2])) if m else (f"job {job}", None)
    else:
        m = re.search(r"operations on the RTL, (\d+) clocks", text)
        name, clocks = f"tiger, {job[0]} wide" + (", command lists" if job[1] else ""), int(m[1]) if m else None
    return (None if r.returncode or not same else clocks), name, text


def main():
    build = os.path.abspath(sys.argv[1])
    jobs = list(range(NPERF)) + TIGERS
    # long jobs first, so that no long one runs alone at the end
    work = [(build, s, m, j) for j in sorted(jobs, key=lambda j: -(j[0] if isinstance(j, tuple) else 200)) for m in range(len(MEMORY)) for s in range(len(SIZES))]
    with ThreadPoolExecutor(int(os.environ.get("JOBS") or max(1, (os.cpu_count() or 2) * 2 // 3))) as pool:
        res = dict(zip([w[1:] for w in work], pool.map(run, work)))
    bad = [k for k, v in res.items() if v[0] is None]
    for s, m, j in bad:
        print(f"FAILED: {SIZES[s][0]}, {MEMORY[m][0]}, {res[s, m, j][1]}\n{res[s, m, j][2][-1000:]}")
    if bad:
        return 1
    with open(os.path.join(build, "rtl", "sizes.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["memory", "job", "pixels"] + [f"clocks, {n}" for n, _, _ in SIZES] + ["small / full"])
        for m, (mn, _) in enumerate(MEMORY):
            for j in jobs:
                a, b = res[0, m, j][0], res[1, m, j][0]
                w.writerow([mn, res[0, m, j][1], PIXELS if isinstance(j, int) and j < 16 else "", a, b, f"{b / a:.3f}"])
    print(f"{'':36s}" + "".join(f" | {n:^29s}" for n, _ in MEMORY))
    print(f"{'':36s}" + f" | {'full':>9s} {'small':>10s} {'ratio':>8s}" * len(MEMORY))
    for j in jobs:
        pixel = isinstance(j, int) and j < 16
        print(f"{res[0, 0, j][1]:36s}", end="")
        for m in range(len(MEMORY)):
            a, b = res[0, m, j][0], res[1, m, j][0]
            print(f" | {a / PIXELS:9.2f} {b / PIXELS:10.2f} {b / a:8.2f}" if pixel else f" | {a:9d} {b:10d} {b / a:8.2f}", end="")
        print()
    print("\nThe first 16 jobs in clocks per pixel, the others in clocks.  Table: " + os.path.join(build, "rtl", "sizes.csv"))
    return 0


sys.exit(main())
