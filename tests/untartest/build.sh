#!/bin/bash
# Build the relocatable test binary tests/build/untart
# Needs tarlib.lib : run 'bpm build' at the root of the project first.
# RELOC can point to relocbin.py3 (default : orixsdk plugin of bpm).
set -e
cd "$(dirname "$0")"
TARLIB=../..
OUT=../build
RELOC=${RELOC:-~/.bpm/plugins/orixsdk/2023.3.0/orix-sdk-master/bin/relocbin.py3}
TMP=$(mktemp -d)
mkdir -p $OUT
cl65 -ttelestrat -I $TARLIB/src/include --start-addr 0x800 untartest.c $TARLIB/tarlib.lib -o $TMP/untartest_800
cl65 -ttelestrat -I $TARLIB/src/include --start-addr 0x900 untartest.c $TARLIB/tarlib.lib -o $TMP/untartest_900
python3 $RELOC -o $OUT/untart -2 $TMP/untartest_800 $TMP/untartest_900
rm -rf $TMP *.o
echo "Built $OUT/untart"
