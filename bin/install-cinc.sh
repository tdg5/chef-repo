#!/bin/bash

# Install Cinc Workstation and Cinc Client, or upgrade them if they're older than
# the versions below. To upgrade a machine, raise a version here and rerun this.
# A newer version than the one here is left alone.

set -e -o pipefail

# The Workstation that CI uses, in .github/workflows/policies.yml, and whose
# Cookstyle .github/workflows/cookstyle.yml installs. Change them together.
WORKSTATION_VERSION=26.1.0
CLIENT_VERSION=18.12.1

if [ $EUID -ne 0 ]; then
  echo "This script must be run as root" 1>&2
  exit 1
fi

# is_current <project> <version>: whether the package is installed, at that
# version or a newer one. Its manifest starts with a line like "cinc 18.12.1".
is_current() {
  local installed
  [ -f "/opt/$1/version-manifest.txt" ] || return 1
  read -r _ installed _ < "/opt/$1/version-manifest.txt" || return 1
  [ -n "$installed" ] && printf '%s\n' "$2" "$installed" | sort -V -C
}

# install <project> <version>
install() {
  curl -fsSL https://omnitruck.cinc.sh/install.sh | bash -s -- -P "$1" -v "$2"
}

# From: https://cinc.sh/start/workstation/
if ! is_current cinc-workstation "$WORKSTATION_VERSION"; then
  install cinc-workstation "$WORKSTATION_VERSION"
fi

# Install the client after Workstation. Workstation has a cinc-client of its own,
# often an older one, and whichever package is installed last is the one that
# `cinc-client` on PATH runs. So install the client again if PATH has Workstation's.
# From: https://cinc.sh/start/client/
if ! is_current cinc "$CLIENT_VERSION" ||
  ! [ "$(command -v cinc-client)" -ef /opt/cinc/bin/cinc-client ]; then
  install cinc "$CLIENT_VERSION"
fi
