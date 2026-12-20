#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p out
javac IonicFeasibilityEvidence.java
java -Xmx24m -cp . IonicFeasibilityEvidence out
cp out/results.json results.json
rm -rf out *.class
