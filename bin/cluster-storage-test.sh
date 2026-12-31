#!/usr/bin/env bash
#
# Test which disks the cluster-storage cookbook partitions and formats. It runs
# the cookbook's own recipe against image files standing in for a disk and its
# first partition, with every /dev/disk path moved into a scratch directory, and
# refuses to run a command that names a path outside it. No real disk, root or
# network is needed. Needs Linux with gdisk and e2fsprogs, and a ruby: the one on
# PATH, or the one Cinc brings.
set -euo pipefail
export PATH="$PATH:/usr/sbin:/sbin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$SCRIPT_DIR/.."

RUBY=""
for candidate in ruby /opt/cinc-workstation/embedded/bin/ruby /opt/cinc/embedded/bin/ruby; do
  if command -v "$candidate" >/dev/null 2>&1; then
    RUBY="$candidate"
    break
  fi
done
[ -n "$RUBY" ] || { echo "FAIL: no ruby on PATH or in /opt/cinc*" >&2; exit 1; }
for tool in sgdisk sfdisk mkfs.ext4 wipefs partx blkid; do
  command -v "$tool" >/dev/null || { echo "FAIL: no $tool" >&2; exit 1; }
done

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
STUBS="$WORK_DIR/stubs"
BY_ID="$WORK_DIR/dev/disk/by-id"
BY_UUID="$WORK_DIR/dev/disk/by-uuid"
DISK="$BY_ID/test-disk"
PART1="$DISK-part1"
UUID=11111111-2222-3333-4444-555555555555
OTHER_UUID=99999999-2222-3333-4444-555555555555
mkdir "$STUBS"

# Stub `partprobe`: give the disk image's first partition its own file, holding
# what is in that part of the disk, as the kernel and udev would.
cat > "$STUBS/partprobe" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[ ! -e "$1-part1" ] || exit 0
read -r start sectors < <(partx --noheadings --raw --output START,SECTORS --nr 1 "$1")
dd if="$1" of="$1-part1" bs=512 skip="$start" count="$sectors" conv=sparse status=none
truncate -s "$((sectors * 512))" "$1-part1"
STUB
printf '#!/bin/sh\n' > "$STUBS/udevadm"
chmod +x "$STUBS"/*

# Just enough of Chef to load the cookbook, then run its execute resources in
# order. Prints each one that runs. Set STOP_AFTER to stop after one, as an
# interrupted converge would.
cat > "$WORK_DIR/converge.rb" <<'RUBY'
require 'json'
require 'open3'

COOKBOOK, WORK_DIR = ARGV
VOLUMES = JSON.parse(ENV.fetch('VOLUMES'))
$converging = false

Open3.singleton_class.prepend(Module.new do
  def capture3(*)
    $converging ? super : abort('the recipe looked at a disk at compile time')
  end
end)

class Resource
  attr_reader :name

  def initialize(name)
    @name = name
    @guards = []
  end

  def command(command = nil)
    @command = command || @command
  end

  def only_if(command = nil, &block)
    @guards << [true, command || block]
  end

  def not_if(command = nil, &block)
    @guards << [false, command || block]
  end

  def run?
    @guards.all? { |want, guard| want == !!(guard.is_a?(String) ? system(guard, out: File::NULL) : guard.call) }
  end

  def method_missing(*); end

  def respond_to_missing?(*)
    true
  end
end

def node
  { 'cluster_storage' => { 'volumes' => VOLUMES, 'defaults' => {
    'fstype' => 'ext4', 'mount_options' => 'defaults', 'reserved_blocks_percentage' => 0 } } }
end

RESOURCES = []
%i(package directory mount file).each { |type| define_method(type) { |*| } }
define_method(:execute) do |name, &block|
  RESOURCES << Resource.new(name).tap { |resource| resource.instance_eval(&block) }
end

[*Dir.glob("#{COOKBOOK}/libraries/*.rb"), "#{COOKBOOK}/recipes/default.rb"].each do |file|
  eval(File.read(file).gsub('/dev/disk', "#{WORK_DIR}/dev/disk"), TOPLEVEL_BINDING, file)
end

$converging = true
RESOURCES.reject { |resource| resource.name.include?('keep-awake') }.each do |resource|
  begin
    next unless resource.run?
  rescue StandardError => e
    abort "REFUSED: #{e.message}"
  end
  puts "ran: #{resource.name}"
  outside = resource.command.scan(%r{(?<=[\s=])/\S+}).reject { |path| path.start_with?("#{WORK_DIR}/") }
  abort "NOT RUNNING a command on #{outside.join(', ')}" unless outside.empty?
  system(resource.command, in: File::NULL, out: File::NULL, err: File::NULL) || abort("FAILED: #{resource.command}")
  exit if resource.name.start_with?(ENV['STOP_AFTER'] || "\0")
end
RUBY

# Prints the volumes a policyfile gives cluster-storage, one JSON line each.
cat > "$WORK_DIR/volumes.rb" <<'RUBY'
require 'json'

ATTRIBUTES = Hash.new { |hash, key| hash[key] = Hash.new(&hash.default_proc) }

def default
  ATTRIBUTES
end

def method_missing(*); end

def respond_to_missing?(*)
  true
end

load ARGV[0]
volumes = ATTRIBUTES['cluster_storage']['volumes']
volumes.each { |volume| puts JSON.generate(volume) } if volumes.is_a?(Array)
RUBY

FAILED=0

# setup: no disks, and a volume that belongs on $DISK.
setup() {
  rm -rf "$WORK_DIR/dev"
  mkdir -p "$BY_ID" "$BY_UUID"
  export VOLUMES="[{\"by_id\": \"test-disk\", \"uuid\": \"$UUID\", \"label\": \"cluster-test\", \"mount_point\": \"/srv/test\"}]"
}

blank_disk() { truncate -s 64M "$DISK"; }

# partition <name>: one GPT partition, as the recipe makes it.
partition() { sgdisk -n 1:0:0 -t 1:8300 -c "1:$1" "$DISK" >/dev/null; }

format() { mkfs.ext4 -q -L "$1" -U "$2" "$3"; }

images() { find "$WORK_DIR/dev" -type f -exec sha256sum {} + | sort -k2; }

converge() {
  STATUS=0
  images > "$WORK_DIR/before"
  PATH="$STUBS:$PATH" "$RUBY" "$WORK_DIR/converge.rb" "$REPO_DIR/cookbooks/cluster-storage" "$WORK_DIR" \
    > "$WORK_DIR/out" 2>&1 || STATUS=$?
}

fail() {
  echo "FAIL: $1" >&2
  sed 's/^/  /' "$WORK_DIR/out" >&2
  FAILED=1
}

unchanged() { images | cmp -s - "$WORK_DIR/before"; }

# made <case>: the volume is now on the disk, and the next converge does nothing.
made() {
  if [ "$STATUS" != 0 ] || [ "$(blkid -p -s UUID -o value "$PART1" 2>&1)" != "$UUID" ] ||
    [ "$(blkid -p -s LABEL -o value "$PART1")" != cluster-test ]; then
    fail "$1: the volume was not made"
    return
  fi
  converge
  left_alone "$1, and the next converge changes nothing"
}

left_alone() {
  if [ "$STATUS" = 0 ] && [ ! -s "$WORK_DIR/out" ] && unchanged; then
    echo "ok: $1"
  else
    fail "$1"
  fi
}

# refused <case> <text the message has>
refused() {
  if ! unchanged; then
    fail "$1: the disk was changed"
  elif [ "$STATUS" = 0 ] || ! grep '^REFUSED: ' "$WORK_DIR/out" | grep -F "$DISK" | grep -qF -- "$2"; then
    fail "$1: not refused with '$2'"
  else
    echo "ok: $1 is refused"
  fi
}

setup
blank_disk
converge
made 'a blank disk is partitioned and formatted'

setup
blank_disk
STOP_AFTER=partition converge
[ -e "$PART1" ] || fail 'the converge did not stop after partitioning'
converge
made 'a converge stopped before formatting carries on'

setup
blank_disk
partition cluster-test
converge
made 'a converge stopped before the kernel saw the partition carries on'

# Volumes made by hand.
setup
blank_disk
echo 'type=83' | sfdisk -q "$DISK"
"$STUBS/partprobe" "$DISK"
format older-label "$UUID" "$PART1"
converge
left_alone 'a volume with an older label, in an MBR partition, is left alone'

setup
blank_disk
partition other-name
"$STUBS/partprobe" "$DISK"
format cluster-test "$UUID" "$PART1"
ln -s "$PART1" "$BY_UUID/$UUID"
converge
left_alone 'a volume in a partition with another name is left alone'

# Every volume in the repository.
for policyfile in "$REPO_DIR"/policyfiles/*.rb; do
  "$RUBY" -W0 "$WORK_DIR/volumes.rb" "$policyfile" > "$WORK_DIR/volumes"
  while read -r volume; do
    setup
    VOLUMES="[$volume]"
    read -r by_id uuid label < <("$RUBY" -rjson -e 'puts JSON.parse(ARGV[0]).values_at("by_id", "uuid", "label").join(" ")' "$volume")
    DISK="$BY_ID/$by_id"
    blank_disk
    partition "$label"
    "$STUBS/partprobe" "$DISK"
    format "$label" "$uuid" "$DISK-part1"
    converge
    left_alone "$(basename "$policyfile" .rb)'s $label is left alone"
    DISK="$BY_ID/test-disk"
  done < "$WORK_DIR/volumes"
done

setup
blank_disk
partition old-data
"$STUBS/partprobe" "$DISK"
format old-data "$OTHER_UUID" "$PART1"
converge
refused "a disk with another filesystem in its first partition" "ext4 label=old-data uuid=$OTHER_UUID on $PART1"

setup
blank_disk
format old-data "$OTHER_UUID" "$DISK"
converge
refused 'a disk with a filesystem and no partitions' "ext4 label=old-data uuid=$OTHER_UUID on $DISK"

setup
blank_disk
partition cluster-test
"$STUBS/partprobe" "$DISK"
format cluster-test "$OTHER_UUID" "$PART1"
converge
refused "another host's volume with the same label" "ext4 label=cluster-test uuid=$OTHER_UUID"

setup
blank_disk
sgdisk -n 1:0:+16M -c 1:cluster-test -n 2:0:0 "$DISK" >/dev/null
truncate -s 16M "$PART1"
truncate -s 40M "$DISK-part2"
format old-data "$OTHER_UUID" "$DISK-part2"
converge
refused 'a disk with a filesystem in its second partition' "on $DISK-part2"

setup
blank_disk
partition other-name
"$STUBS/partprobe" "$DISK"
converge
refused "an empty partition the recipe didn't make" "gpt, PMBR on $DISK"

setup
blank_disk
partition old-data
"$STUBS/partprobe" "$DISK"
format old-data "$OTHER_UUID" "$PART1"
dd if="$PART1" of="$DISK" bs=1M seek=1 conv=notrunc status=none
rm "$PART1"
sgdisk --zap-all "$DISK" >/dev/null
converge
refused 'a filesystem left behind by a wiped partition table' 'where the first partition would start'

setup
blank_disk
truncate -s 62M "$PART1"
converge
refused 'a partition the kernel remembers' "the kernel still sees $PART1"

setup
converge
refused 'a missing disk' 'the disk does not exist'

setup
blank_disk
truncate -s 64M "$WORK_DIR/dev/elsewhere"
ln -s "$WORK_DIR/dev/elsewhere" "$BY_UUID/$UUID"
converge
refused 'a blank disk while the volume is on another one' "is on $WORK_DIR/dev/elsewhere instead"

# A tool that fails, with each exit status it uses for "nothing found".
for tool in wipefs blkid; do
  for status in 0 1 2; do
    printf '#!/bin/sh\necho "%s: error: cannot open" >&2\nexit %s\n' "$tool" "$status" > "$STUBS/$tool"
    chmod +x "$STUBS/$tool"
    setup
    blank_disk
    converge
    rm "$STUBS/$tool"
    refused "a blank disk when $tool fails with status $status" 'cannot open'
  done
done

setup
blank_disk
partition cluster-test
printf '#!/bin/sh\necho "partx: cannot read" >&2\nexit 1\n' > "$STUBS/partx"
chmod +x "$STUBS/partx"
converge
rm "$STUBS/partx"
refused 'a partitioned disk when partx fails' 'cannot read'

exit "$FAILED"
