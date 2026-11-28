FNR == 1 { phase++ }
/^CPU Power:/ { cpu = power($3, $4); haveCPU = 1; haveGPU = 0 }
/^GPU Power:/ && haveCPU && !haveGPU { gpu = power($3, $4); haveGPU = 1 }
# gpu frequency residency, from the rendering samples only
phase == 2 && /^GPU HW active residency:/ {
    rest = $0
    sub(/^GPU HW active residency: */, "", rest)
    if (match(rest, /^[0-9.]+%/)) {
        residencySamples++
        active += substr(rest, 1, RLENGTH - 1)
        rest = substr(rest, RLENGTH + 1)
        while (match(rest, /[0-9]+ MHz: *[0-9.]+%/)) {
            pair = substr(rest, RSTART, RLENGTH)
            rest = substr(rest, RSTART + RLENGTH)
            split(pair, parts, / MHz: */)
            mhz = parts[1] + 0
            share[mhz] += parts[2] + 0
            if (lowest == "" || mhz < lowest) lowest = mhz
        }
    }
}
phase == 2 && /^GPU HW active frequency:/ && match($0, /[0-9.]+ MHz/) {
    frequencySamples++
    frequency += substr($0, RSTART, RLENGTH - 4)
}
/^Combined Power/ {
    if (!haveCPU || !haveGPU || $NF != "mW") {
        print "invalid power sample in " FILENAME > "/dev/stderr"
        failed = 1
        exit 1
    }
    count[phase]++
    totalCPU[phase] += cpu
    totalGPU[phase] += gpu
    totalCombined[phase] += power($(NF - 1), $NF)
    haveCPU = haveGPU = 0
}
END {
    if (failed) exit 1
    if (count[1] != baselineSamples || count[2] != profileSamples) {
        print "incomplete power samples; inspect the raw logs" > "/dev/stderr"
        exit 1
    }
    printf "%-12s %12s %12s %12s\n", "power (W)", "baseline", "rendering", "increase"
    row("CPU", totalCPU[1], totalCPU[2])
    row("GPU", totalGPU[1], totalGPU[2])
    row("Combined", totalCombined[1], totalCombined[2])
    if (residencySamples) {
        printf "gpu active residency: %.1f%%\n", active / residencySamples
        if (lowest != "") printf "gpu residency at %d MHz: %.1f%%\n", lowest, share[lowest] / residencySamples
    }
    if (frequencySamples) printf "gpu active frequency: %.0f MHz\n", frequency / frequencySamples
}
function power(value, unit) {
    if (unit != "mW" || value !~ /^[0-9]+([.][0-9]+)?$/) {
        print "invalid power reading in " FILENAME > "/dev/stderr"
        failed = 1
        exit 1
    }
    return value + 0
}
function row(label, idle, active, baseline, rendering) {
    baseline = idle / count[1] / 1000
    rendering = active / count[2] / 1000
    printf "%-12s %12.3f %12.3f %12.3f\n", label, baseline, rendering, rendering - baseline
}
