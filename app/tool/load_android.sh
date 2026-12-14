#!/usr/bin/env bash
set -euo pipefail

# Use only the debuggable lab's private storage. Never stage on shared storage.
serial=${1:?Specify an adb serial}
source_dir=${2:?Specify the private fixture directory}
profile=${3:-1}
[[ $profile == 1 || $profile == 2 ]] || exit 2
package=za.co.kura.reader_lab
target=cache/lab/$profile
adb -s "$serial" shell run-as "$package" mkdir -p "$target"
adb -s "$serial" shell run-as "$package" chmod 700 cache/lab "$target"
for name in boek.epub bundel.epub gids.pdf album.pdf kort.mp3 klank.mp3; do
  for file in "$name" "$name.sha256" "$name.json"; do
    if [[ $file == *.json && ! -f $source_dir/$file ]]; then continue; fi
    adb -s "$serial" shell -T "run-as $package sh -c 'umask 077; cat > $target/$file && chmod 600 $target/$file'" < "$source_dir/$file"
  done
done
