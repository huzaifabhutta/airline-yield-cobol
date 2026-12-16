#!/usr/bin/env bash
# Build everything and run two days of the airline yield import.
#   day 1 (2026-12-15): first feed, every fare is NEW
#   day 2 (2026-12-16): airline raised/lowered fares, dropped a flight,
#                       added one, and sent a few broken lines
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p build out
cc -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -O2 -o build/feed2rec c/feed2rec.c
cobc -x -Wall -o build/FARECALC cobol/FARECALC.cbl

: > out/vk_empty.dat               # "yesterday" for the very first run
prev=out/vk_empty.dat

for day in 2026-12-15 2026-12-16; do
    echo
    echo "=================== $day ==================="
    ./build/feed2rec "data/feed_$day.csv" "out/ek_$day.dat"

    # DD names, the same idea as DD statements in a JCL job step
    export DD_EKIN="out/ek_$day.dat"
    export DD_RULES="data/markup_rules.csv"
    export DD_VKOLD="$prev"
    export DD_VKNEW="out/vk_$day.dat"
    export DD_REPORT="out/report_$day.txt"
    export RUN_DATE="$day"

    rc=0; ./build/FARECALC || rc=$?
    echo "FARECALC return code: $rc"
    cat "out/report_$day.txt"

    (cd verify && go run . "../out/ek_$day.dat" ../data/markup_rules.csv "../out/vk_$day.dat")
    prev="out/vk_$day.dat"
done

echo
echo "=================== SQL: biggest VK moves ==================="
rm -f out/fares.db
sqlite3 out/fares.db < sql/report.sql
