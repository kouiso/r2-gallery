#!/bin/sh
set -eu
cd "$(dirname "$0")"
rm -rf build/interop build/interop-generator.jar
mkdir -p build
KOTLINC=${KOTLINC:-kotlinc}
"$KOTLINC" generate_kotlin_interop.kt -include-runtime -d build/interop-generator.jar
java -jar build/interop-generator.jar build/interop
dart pub get
dart run generate_interop.dart build/interop flutter-cryptography-2.9.0.bin
