# combines each run's summary.txt and rendering.txt into per-run rows, per-build means and the delta
{
    dir = FILENAME
    sub(/\/[^\/]*$/, "", dir)
    if (!(dir in label)) {
        runs[++count] = dir
        name = dir
        sub(/^.*\//, "", name)
        ordinal = name
        sub(/-.*$/, "", ordinal)
        sub(/^[0-9]+-/, "", name)
        label[dir] = name
        number[dir] = ordinal
        atFloor[dir] = active[dir] = mhz[dir] = "n/a"
    }
}
/^CPU / { cpu[dir] = $4 }
/^GPU / { gpu[dir] = $4 }
/^Combined / { combined[dir] = $4 }
/^gpu active residency:/ { active[dir] = $4 }
/^gpu residency at / { atFloor[dir] = $6; floorMhz = $4 }
/^gpu active frequency:/ { mhz[dir] = $4 }
/^achieved frame rate:/ { fps[dir] = $4 }
END {
    floorTitle = floorMhz == "" ? "at floor" : "at " floorMhz " MHz"
    print "increase over idle baseline (W)"
    printf "%-4s %-7s %9s %9s %9s %7s %11s %10s %11s\n", "run", "build", "GPU", "CPU", "combined", "fps", "gpu active", "gpu MHz", floorTitle
    for (i = 1; i <= count; i++) {
        d = runs[i]
        printf "%-4s %-7s %9.3f %9.3f %9.3f %7.2f %11s %10s %11s\n", number[d], label[d], gpu[d], cpu[d], combined[d], fps[d], active[d], mhz[d], atFloor[d]
        b = label[d]
        n[b]++
        sum[b, "gpu"] += gpu[d]; sum[b, "cpu"] += cpu[d]; sum[b, "combined"] += combined[d]
        if (n[b] == 1 || gpu[d] < lo[b]) lo[b] = gpu[d]
        if (n[b] == 1 || gpu[d] > hi[b]) hi[b] = gpu[d]
    }
    print ""
    printf "%-12s %4s %9s %9s %9s %11s\n", "mean", "runs", "GPU", "CPU", "combined", "GPU spread"
    for (j = 1; j <= 2; j++) {
        b = j == 1 ? "base" : "change"
        if (!(b in n)) continue
        printf "%-12s %4d %9.3f %9.3f %9.3f %11.3f\n", b, n[b], sum[b, "gpu"] / n[b], sum[b, "cpu"] / n[b], sum[b, "combined"] / n[b], hi[b] - lo[b]
    }
    if (("base" in n) && ("change" in n)) {
        base = sum["base", "gpu"] / n["base"]
        change = sum["change", "gpu"] / n["change"]
        delta = change - base
        noise = hi["base"] - lo["base"]
        if (hi["change"] - lo["change"] > noise) noise = hi["change"] - lo["change"]
        print ""
        printf "GPU delta: %+.3f W (%+.1f%%)", delta, 100 * delta / base
        if (n["base"] < 2 || n["change"] < 2) print ", single runs: no spread to judge noise by"
        else if ((delta < 0 ? -delta : delta) <= noise) printf ", within run-to-run spread (%.3f W)\n", noise
        else printf ", larger than run-to-run spread (%.3f W)\n", noise
        print "CPU and combined increases are system-wide and sensitive to background activity; judge by GPU."
    }
}
