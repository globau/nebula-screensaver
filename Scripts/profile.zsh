#!/bin/zsh
# a/b power profile: the working tree against a base revision, alternating base and change runs
set -euo pipefail
unsetopt BG_NICE

harness=$1
root=$2
base_root=$3
base=$4
pairs=$5
size=$6
scale=$7
seed=$8
flight_time=$9
warmup=${10}
samples=${11}
baseline_samples=${12}
interval=${13}

die() {
    print -u2 "$1"
    exit 1
}

for value in "$samples" "$baseline_samples" "$interval" "$pairs"; do
    [[ "$value" == <-> ]] && (( value >= 1 )) || die 'sample counts, interval and pairs must be positive integers'
done
duration=$(awk -v n="$samples" -v i="$interval" 'BEGIN { print n * i / 1000 }')
head=$(git rev-parse HEAD)
change_ref="working tree at $head"
[[ -n "$(git status --porcelain)" ]] && change_ref="$change_ref (modified)"

# builds the base revision from a git export, so the working tree is never touched
if [[ "$base" == none ]]; then
    order=(change)
else
    base_sha=$(git rev-parse --verify --quiet "$base^{commit}") || die "unknown base revision: $base"
    if git diff --quiet "$base_sha" -- Sources Resources Makefile &&
        [[ -z "$(git ls-files --others --exclude-standard -- Sources Resources)" ]]; then
        die "the working tree's sources match $base; pass BASE=<revision> to compare, or BASE=none for a single profile"
    fi
    base_dir="$base_root/$base_sha"
    base_harness="$base_dir/build/NebulaHarness.app/Contents/MacOS/NebulaHarness"
    if [[ ! -x "$base_harness" ]]; then
        print "Building base $base ($base_sha)..."
        rm -rf "$base_dir"
        mkdir -p "$base_dir"
        git archive "$base_sha" | tar -x -C "$base_dir"
        if ! make -C "$base_dir" harness > "$base_dir/build.log" 2>&1; then
            cat "$base_dir/build.log" >&2
            rm -rf "$base_dir"
            die "base build failed"
        fi
    fi
    order=()
    for (( p = 1; p <= pairs; p++ )); do
        (( p % 2 )) && order+=(base change) || order+=(change base)
    done
fi

print "Authenticating sudo for powermetrics..."
sudo -v
mkdir -p "$root"
session=$(mktemp -d "$root/$(date +%Y%m%d-%H%M%S)-XXXXXX")
keepalive_pid=''
harness_pid=''
sampler_pid=''
cleanup() {
    for pid in "$sampler_pid" "$harness_pid" "$keepalive_pid"; do
        if [[ -n "$pid" ]]; then
            kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
        fi
    done
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
( while true; do sudo -n -v 2>/dev/null; sleep 30; done ) &
keepalive_pid=$!
caffeinate -i -w $$ &

{
    print "base: ${base_sha:-none} ($base)"
    print "change: $change_ref"
    print "order: $order"
    print "size: $size, scale: $scale, seed: $seed, flight time: $flight_time s, warmup: $warmup s"
    print "samples: $samples, baseline samples: $baseline_samples, interval: $interval ms"
} > "$session/session.txt"

# one profile: idle baseline, warmup, then sampled rendering
measure() {
    local label=$1 binary=$2 sources=$3 ref=$4 output=$5
    mkdir -p "$output"
    {
        date -u
        sw_vers
        sysctl -n hw.model hw.memsize
        print "build: $label, $ref"
        (cd "$sources" && shasum -a 256 Sources/Saver/* Sources/Harness/*)
        shasum -a 256 "$binary"
    } > "$output/settings.txt"
    print "Measuring idle baseline ($baseline_samples samples)..."
    sudo -n powermetrics --samplers cpu_power,gpu_power -i "$interval" -n "$baseline_samples" \
        > "$output/baseline.txt" 2> "$output/baseline-errors.txt"

    print "Warming the renderer for $warmup seconds..."
    "$binary" --profile "$output" --duration "$duration" --warmup "$warmup" \
        --time "$flight_time" --size "$size" --scale "$scale" --seed "$seed" \
        > "$output/harness.txt" 2>&1 &
    harness_pid=$!
    local startup_deadline=$(( SECONDS + ${warmup%.*} + 120 ))
    while [[ ! -f "$output/ready" ]]; do
        if ! kill -0 "$harness_pid" 2>/dev/null; then
            cat "$output/harness.txt" >&2
            wait "$harness_pid" || true
            harness_pid=''
            die "renderer exited before it was ready"
        fi
        (( SECONDS > startup_deadline )) && die "renderer startup timed out; see $output/harness.txt"
        sleep 0.1
    done

    print "Measuring rendering power ($samples samples, $duration seconds)..."
    sudo -n powermetrics --samplers cpu_power,gpu_power -i "$interval" -n "$samples" \
        > "$output/power.txt" 2> "$output/power-errors.txt" &
    sampler_pid=$!
    touch "$output/start"
    if ! wait "$sampler_pid"; then
        sampler_pid=''
        cat "$output/power-errors.txt" >&2
        die "powermetrics failed"
    fi
    sampler_pid=''
    if ! wait "$harness_pid"; then
        harness_pid=''
        cat "$output/harness.txt" >&2
        die "renderer failed; see $output/harness.txt"
    fi
    harness_pid=''
    awk -v baselineSamples="$baseline_samples" -v profileSamples="$samples" \
        -f Scripts/profile-summary.awk "$output/baseline.txt" "$output/power.txt" > "$output/summary.txt"
}

print "Results: $session"
runs=()
for (( i = 1; i <= ${#order}; i++ )); do
    label=${order[i]}
    print "\nRun $i of ${#order}: $label"
    if [[ "$label" == base ]]; then
        measure base "$base_harness" "$base_dir" "$base_sha ($base)" "$session/$i-base"
    else
        measure change "$harness" . "$change_ref" "$session/$i-change"
    fi
    runs+=("$session/$i-$label")
done

print
awk -f Scripts/profile-report.awk ${^runs}/summary.txt ${^runs}/rendering.txt | tee "$session/report.txt"
print "Complete. Results: $session"
