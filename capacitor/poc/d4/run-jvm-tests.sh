#!/bin/sh
set -eu
cd "$(dirname "$0")"
rm -rf build
mkdir -p build
KOTLINC=${KOTLINC:-kotlinc}
echo "D4-JVM-ENV head=$(git rev-parse --short HEAD 2>/dev/null || echo unknown) kotlinc=$($KOTLINC -version 2>&1 | grep -v '^NOTE:' | head -1) java=$(java -version 2>&1 | grep -v '^NOTE:' | head -1)"
"$KOTLINC" src/main/kotlin/app/r2gallery/poc/d4/R2Transfer.kt src/test/kotlin/app/r2gallery/poc/d4/R2TransferTest.kt -include-runtime -d build/d4.jar
java -Xmx24m -jar build/d4.jar
