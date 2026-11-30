#!/bin/bash

set -e -o pipefail

if [ $EUID -ne 0 ]; then
  echo "This script must be run as root" 1>&2
  exit 1
fi

if [[ ! "$(uname -a)" =~ "Ubuntu" ]]; then
  echo "This script is intended for ubuntu, but this doesn't seem to be ubuntu; aborting" 1>&2
  exit 2
fi

ACTUAL_USER="$SUDO_USER"

if [ -z "$ACTUAL_USER" ]; then
  echo "Couldn't determine sudo user; aborting" 1>&2
  exit 3
fi

ACTUAL_USER_SAFE="$(echo -n "$ACTUAL_USER" | sed 's/\./_dot_/g')"

SUDOERS_D_DIR="/etc/sudoers.d"
ACTUAL_USER_SUDOERS_FILE_PATH="$SUDOERS_D_DIR/$ACTUAL_USER_SAFE"

if [ ! -f "$ACTUAL_USER_SUDOERS_FILE_PATH" ]; then
  echo "$ACTUAL_USER ALL=NOPASSWD:ALL" | tee "$ACTUAL_USER_SUDOERS_FILE_PATH"
  chmod 0440 "$ACTUAL_USER_SUDOERS_FILE_PATH"
fi

for PKG in build-essential curl git; do
  $(dpkg -s $PKG > /dev/null 2>&1) || apt-get install -y $PKG
done

# Clone into the sudo user's home, not $HOME: sudo-rs (Ubuntu's default sudo
# since 25.10) sets HOME to root's, which used to leave a stray clone in
# /root/src. Cloning as the user keeps the checkout owned by them.
ACTUAL_USER_HOME="$(getent passwd "$ACTUAL_USER" | cut -d: -f6)"

if [ -z "$ACTUAL_USER_HOME" ]; then
  echo "Couldn't determine home directory of $ACTUAL_USER; aborting" 1>&2
  exit 4
fi

CHEF_REPO_PATH="$ACTUAL_USER_HOME/src/tdg5/chef-repo"

if [ ! -d "$CHEF_REPO_PATH" ]; then
  sudo -u "$ACTUAL_USER" mkdir -p "$(dirname "$CHEF_REPO_PATH")"
  sudo -u "$ACTUAL_USER" git clone --recursive https://github.com/tdg5/chef-repo.git "$CHEF_REPO_PATH"
fi

cd "$CHEF_REPO_PATH"

bin/install-cinc.sh
