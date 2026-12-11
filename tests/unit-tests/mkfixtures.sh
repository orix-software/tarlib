#!/bin/bash
# Create the test archives and their reference trees
# Usage : mkfixtures.sh <outdir>
#   <outdir>/src1, <outdir>/src2 : reference trees
#   <outdir>/TEST1.TAR           : src1, GNU format
#   <outdir>/TEST2.TAR           : src2, POSIX ustar format, names with "./"
set -e
OUT=$1
[ -n "$OUT" ] || { echo "usage: $0 <outdir>"; exit 1; }
rm -rf "$OUT/src1" "$OUT/src2"
mkdir -p "$OUT/src1/tstdir/sub" "$OUT/src2/tstdir"

# src1 : small file, file > 512 bytes (not a multiple of 512), empty file,
#        sub directory, file of exactly 2 blocks
echo "hello orix" > "$OUT/src1/tstdir/a.txt"
python3 -c "import random,sys; random.seed(1); sys.stdout.buffer.write(bytes(random.randrange(256) for _ in range(1300)))" > "$OUT/src1/tstdir/big.bin"
: > "$OUT/src1/tstdir/e.txt"
echo "in sub" > "$OUT/src1/tstdir/sub/c.txt"
head -c 1024 /dev/zero | tr '\0' 'Z' > "$OUT/src1/tstdir/sub/k1.txt"

# src2 : a.txt with another content (overwrite test), a new file
echo "version 2" > "$OUT/src2/tstdir/a.txt"
echo "new file" > "$OUT/src2/tstdir/new.txt"

tar --format=gnu -C "$OUT/src1" -cf "$OUT/TEST1.TAR" tstdir
tar --format=ustar -C "$OUT/src2" -cf "$OUT/TEST2.TAR" ./tstdir
