#!/usr/bin/env bash
# RawEdit's own sample for the shell scanner (not one of the ThinkNodes samples).
set -euo pipefail

readonly VERSION=1.4.2
NAME="árvíztűrő" COUNT=3 ./configure --prefix=/usr   # assignments before a command
PATH=$HOME/bin:$PATH; export PATH
declare -a items=(one "two three" $'four\tfive')
items[3]=six; total+=1

usage() {
    cat <<EOF
Usage: ${0##*/} [-v] [-n COUNT] FILE...
  $NAME version $VERSION, $(not expanded here)
  a here-document: # not a comment, 'not a string'
EOF
    cat <<-'END' >&2
	Nothing is expanded here: $NAME ${VERSION}
	END
}

function log { printf '%s: %s\n' "$(date +%H:%M:%S)" "$*" >&2; }

while getopts ":vn:h" opt; do
    case $opt in
        v) verbose=1 ;;
        n) COUNT=$OPTARG ;;
        h|\?) usage; exit 0 ;;
        *) usage
           exit 2 ;;
    esac
done
shift $((OPTIND - 1))

if [ $# -eq 0 ] || [[ -z "${1:-}" && ! -t 0 ]]; then
    log "no files; $# arguments, status $?, pid $$"
    exit 1
elif ! command -v awk >/dev/null 2>&1; then
    echo "awk is missing" 1>&2
fi

for file in "$@"; do
    [ -f "$file" ] || { log "skipping $file"; continue; }
    size=$(wc -c < "$file" | tr -d ' ')
    lines=`wc -l < "$file"`
    if (( size > 1024 * 1024 )) && [[ $file != *.bak ]]; then
        echo "$file: big ($(( size >> 20 )) MB, $lines lines)"
    fi
    echo "name: ${file%.*} ext: ${file##*.} length: ${#file} upper: ${file^^}"
    sed -e 's/#.*$//' -e "s/[[:space:]]*\$//" "$file" |
        awk '
            # inside single quotes nothing is special: $1 "x" `y`
            NF { count[$1]++ }
            END { for (k in count) print k, count[k] }
        ' | sort -k2,2nr | head -n "$COUNT" \
          > "/tmp/$(basename "$file" .txt)-$(date +%s).out"
done

for ((i = 0; i < COUNT; i++)); do echo $i; done
select answer in yes no; do break; done
until false; do break; done
time sleep 0.1 &
wait

text="a string
over lines with $NAME, a \"quote\", `echo back "ticks"` and $(echo "nested $(echo "twice")")
ending here"
echo a#b c\#d "#e" # f
echo 1 << 2
cat <<< "here string" | tr a-z A-Z
diff <(sort a.txt) <(sort b.txt) && echo same || echo different
x=$(cat <<INNER
inner body $x
INNER
)
{ echo grouped; echo in braces; } > out.txt 2>&1
(cd /tmp && ls) | wc -l
echo done in fi for    # not reserved here
trap 'rm -f "$tmp"' EXIT
