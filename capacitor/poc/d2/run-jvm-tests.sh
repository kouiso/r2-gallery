#!/bin/sh
set -eu
cd "$(dirname "$0")"
rm -rf build
mkdir -p build
KOTLINC=${KOTLINC:-kotlinc}
"$KOTLINC" src/main/kotlin/app/r2gallery/poc/d2/SecureMigration.kt src/test/kotlin/app/r2gallery/poc/d2/SecureMigrationTest.kt -include-runtime -d build/d2.jar
java -Xmx24m -jar build/d2.jar
