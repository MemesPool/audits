#!/usr/bin/env bash
# Installs the exact dependency revisions used by the reviewed contracts into poc/lib.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p lib

clone() {
  local url="$1" dir="$2" rev="$3"
  if [ ! -d "lib/$dir/.git" ] && [ ! -f "lib/$dir/.git" ]; then
    rm -rf "lib/$dir"
    git clone --quiet "$url" "lib/$dir"
  fi
  git -C "lib/$dir" checkout --quiet "$rev"
  git -C "lib/$dir" submodule update --quiet --init --recursive
}

clone https://github.com/foundry-rs/forge-std forge-std f3dae6e6ee381f25eb6a246f7da9b85c91a68219
clone https://github.com/OpenZeppelin/openzeppelin-contracts openzeppelin-contracts cab19933c33c2ad1d4c7a84864a3601dddfd16f3
clone https://github.com/Uniswap/v4-periphery v4-periphery dce236d4e2057422d0791d9a973a58765eb46f65
echo "dependencies installed"
