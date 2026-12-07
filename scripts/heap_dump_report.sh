#!/usr/bin/env bash
# Pre-processes JVM heap evidence so agents never load a binary .hprof into context.
#
#   heap_dump_report.sh <heap.hprof>                 Eclipse MAT headless: Leak Suspects, System Overview,
#                                                    Top Components -> text under <heap>_mat/
#   heap_dump_report.sh <histo1.txt> [histo2.txt...] Class histograms (jcmd GC.class_histogram / jmap -histo):
#                                                    top classes of the last one and growth first -> last.
# Env: MAT_HOME (folder with ParseHeapDump.sh), TOP (default 25).
export LC_ALL=C
set -euo pipefail

top="${TOP:-25}"
[ $# -ge 1 ] || { sed -n '2,9p' "$0"; exit 2; }

find_mat() {
    local c
    for c in "${MAT_HOME:+$MAT_HOME/ParseHeapDump.sh}" "$(command -v ParseHeapDump.sh 2>/dev/null || true)" \
             /opt/mat/ParseHeapDump.sh "$HOME/mat/ParseHeapDump.sh" /Applications/MemoryAnalyzer.app/Contents/Eclipse/ParseHeapDump.sh; do
        # -f, not -x: some distributions and container images ship ParseHeapDump.sh without the execute bit
        [ -n "$c" ] && [ -f "$c" ] && { echo "$c"; return 0; }
    done
    return 1
}

html_to_text() {
    sed -e 's/<br[^>]*>/\n/gI' -e 's/<\/\(tr\|p\|div\|h[1-6]\|li\)>/\n/gI' -e 's/<\/t[dh]>/ | /gI' -e 's/<[^>]*>//g' \
        -e 's/&nbsp;/ /g' -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&quot;/"/g' -e 's/&raquo;/»/g' -e 's/&#[0-9]*;//g' \
        -e 's/&amp;/\&/g' -e 's/Skip to main content//g' "$@" \
        | tr -s ' \t' ' ' | sed -e 's/^ //' | mask_secrets | grep -v '^[ |]*$' || true
}

# The reports quote the JVM command line and system properties: values of password/secret/token keys become ****
mask_secrets() {
    sed -E 's/([A-Za-z0-9_.-]*(password|passwd|pwd|senha|secret|token|credential|apikey|api_key)[A-Za-z0-9_.-]*[ ]?[=:|][ ]?)[^ |,;]+/\1****/gI'
}

if [[ "$1" == *.hprof || "$1" == *.hprof.gz || "$1" == *.bin ]]; then
    heap="$1"
    [ -f "$heap" ] || { echo "ERROR: $heap not found" >&2; exit 1; }
    if ! mat=$(find_mat); then
        cat >&2 <<'EOF'
Eclipse MAT not found (set MAT_HOME to the folder containing ParseHeapDump.sh).
- Download: https://eclipse.dev/mat/download/ (standalone; MAT 1.17+ requires Java 21+).
- Set the memory in MemoryAnalyzer.ini (-Xmx larger than the analyzed heap, e.g. -Xmx8g).
- Alternative without MAT: while the application is running, collect 2-3 histograms spaced in time
    jcmd <pid> GC.class_histogram > histo-$(date +%H%M%S).txt
  and run this script on them to see growth per class.
EOF
        exit 3
    fi
    out="${heap%.*}_mat"
    echo "Running MAT headless ($mat) — this may take several minutes and needs memory ~ heap size..." >&2
    reports=(org.eclipse.mat.api:suspects org.eclipse.mat.api:overview org.eclipse.mat.api:top_components)
    matdir=$(dirname "$mat")
    launcher=$(ls "$matdir"/plugins/org.eclipse.equinox.launcher_*.jar 2>/dev/null | head -n 1 || true)
    if [ -x "$matdir/MemoryAnalyzer" ] || [ -z "$launcher" ]; then
        sh "$mat" "$heap" "${reports[@]}" >&2
    else
        # Launcher without the execute bit (some container images): start Equinox directly. MAT_XMX replaces the
        # -Xmx of MemoryAnalyzer.ini; the configuration is copied because the install folder may be read-only.
        cfg=$(mktemp -d); cp -r "$matdir/configuration/." "$cfg/"
        java "-Xmx${MAT_XMX:-8g}" -jar "$launcher" -consoleLog -nosplash -configuration "$cfg" -data "$cfg/ws" \
            -application org.eclipse.mat.api.parse "$heap" "${reports[@]}" >&2
    fi
    mkdir -p "$out"
    base="${heap%.*}"
    shopt -s nullglob
    zips=("${base}"_Leak_Suspects.zip "${base}"_System_Overview.zip "${base}"_Top_Components.zip)
    [ ${#zips[@]} -gt 0 ] || { echo "ERROR: MAT did not produce the .zip reports next to the heap" >&2; exit 1; }
    for z in "${zips[@]}"; do
        name=$(basename "$z" .zip); name="${name#$(basename "$base")_}"
        mkdir -p "$out/$name"
        if command -v unzip >/dev/null; then unzip -oq "$z" -d "$out/$name"
        elif command -v jar >/dev/null; then (cd "$out/$name" && jar xf "$z")
        else python3 -m zipfile -e "$z" "$out/$name"; fi
        html_to_text "$out/$name"/index.html "$out/$name"/pages/*.html > "$out/$name.txt" 2>/dev/null || true
    done
    echo "# MAT reports (text) in $out"
    for f in "$out"/*.txt; do echo "- $f ($(wc -l < "$f") lines)"; done
    echo
    echo "## Leak Suspects (beginning)"
    head -n 80 "$out/Leak_Suspects.txt" 2>/dev/null || echo "(no Leak Suspects)"
    exit 0
fi

# Class histograms
parse_histo() { awk '/^ *[0-9]+: +[0-9]+ +[0-9]+ +/ { print $4 "\t" $2 "\t" $3 }' "$1"; }
for f in "$@"; do
    [ -f "$f" ] || { echo "ERROR: $f not found" >&2; exit 1; }
    [ -n "$(parse_histo "$f" | head -n 1)" ] || { echo "ERROR: $f does not look like a histogram (jcmd GC.class_histogram / jmap -histo)" >&2; exit 1; }
done

last="${!#}"
echo "# Class histogram"
echo
echo "## Top $top by bytes — $last"
echo "| Class | Instances | Bytes |"
echo "|---|---:|---:|"
parse_histo "$last" | sort -t$'\t' -k3,3nr | head -n "$top" | awk -F'\t' '{ printf "| `%s` | %d | %d |\n", $1, $2, $3 }'

if [ $# -ge 2 ]; then
    first="$1"
    echo
    echo "## Growth: $first → $last (top $top by Δ bytes)"
    echo "| Class | Δ instances | Δ bytes | Bytes at end |"
    echo "|---|---:|---:|---:|"
    awk -F'\t' 'NR==FNR { i[$1]=$2; b[$1]=$3; next }
                { di=$2-i[$1]; db=$3-b[$1]; if (db>0) printf "%s\t%d\t%d\t%d\n", $1, di, db, $3 }' \
        <(parse_histo "$first") <(parse_histo "$last") \
        | sort -t$'\t' -k3,3nr | head -n "$top" | awk -F'\t' '{ printf "| `%s` | %+d | %+d | %d |\n", $1, $2, $3, $4 }'
    if [ $# -ge 3 ]; then
        echo
        echo "Classes that grew (bytes) in **every** consecutive interval:"
        args=("$@")
        tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
        for idx in "${!args[@]}"; do parse_histo "${args[$idx]}" | sort > "$tmp/$idx"; done
        cut -f1 "$tmp/0" > "$tmp/mono"
        for ((k = 1; k < $#; k++)); do
            awk -F'\t' 'NR==FNR { b[$1]=$3; next } ($1 in b) && $3 > b[$1] { print $1 }' "$tmp/$((k-1))" "$tmp/$k" | sort > "$tmp/grew"
            comm -12 "$tmp/mono" "$tmp/grew" > "$tmp/m2"; mv "$tmp/m2" "$tmp/mono"
        done
        n=$(wc -l < "$tmp/mono" | tr -d ' ')
        echo "- $n classes; first: $(head -n 15 "$tmp/mono" | sed 's/.*/`&`/' | paste -sd, -)"
    fi
fi
