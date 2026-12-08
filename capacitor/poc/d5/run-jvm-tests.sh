#!/bin/sh
set -eu
cd "$(dirname "$0")"
rm -rf build
mkdir -p build
KOTLINC=${KOTLINC:-kotlinc}
"$KOTLINC" src/main/kotlin/app/r2gallery/poc/d5/VaultRange.kt src/test/kotlin/app/r2gallery/poc/d5/VaultRangeTest.kt -include-runtime -d build/d5.jar
java -Xmx24m -jar build/d5.jar
