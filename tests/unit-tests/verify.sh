#!/bin/bash
# Check the files extracted by tests/run.sub
# Usage : verify.sh <sdcard> <fixtures dir (see mkfixtures.sh)>
SD=$1
FX=$2
ERR=0

check() {
    # check <reference file> <extracted file>
    if cmp -s "$1" "$2"; then
        echo "OK  $2"
    else
        echo "KO  $2 (expected: $1)"
        ERR=1
    fi
}

check_tree() {
    # check_tree <reference tstdir> <extracted TSTDIR>
    for f in a.txt big.bin e.txt sub/c.txt sub/k1.txt; do
        check "$1/$f" "$2/$(echo $f | tr a-z A-Z)"
    done
}

for f in STARTED STOPPED; do
    if [ ! -e "$SD/$f" ]; then
        echo "KO  $SD/$f missing : run.sub did not run to the end (timeout ?)"
        ERR=1
    fi
done

S1=$FX/src1/tstdir
S2=$FX/src2/tstdir

if [ -e "$SD/BADRET" ]; then
    echo "KO  wrong return code of untar() : see the screen of Oricutron"
    ERR=1
fi

echo "== Extraction (GNU format, absolute destination)"
check_tree "$S1" "$SD/OUT/TSTDIR"

echo "== Second archive without overwrite (POSIX format, ./ names) : a.txt kept"
check "$S1/a.txt" "$SD/OUT/TSTDIR/A.TXT"
check "$S2/new.txt" "$SD/OUT/TSTDIR/NEW.TXT"

echo "== Second archive with TAR_OVERWRITE : a.txt replaced"
check "$S2/a.txt" "$SD/OVW/TSTDIR/A.TXT"
check "$S2/new.txt" "$SD/OVW/TSTDIR/NEW.TXT"
check "$S1/big.bin" "$SD/OVW/TSTDIR/BIG.BIN"

echo "== Relative destination"
check_tree "$S1" "$SD/BIN/REL/TSTDIR"

echo "== 20 files and a file > 64 KB"
for f in "$FX"/src3/many/*; do
    check "$f" "$SD/OUT/MANY/$(basename "$f" | tr a-z A-Z)"
done

if [ $ERR -ne 0 ]; then
    echo "Unit tests FAILED"
    exit 1
fi
echo "Unit tests OK"
