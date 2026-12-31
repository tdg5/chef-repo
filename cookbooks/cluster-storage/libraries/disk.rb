require 'json'
require 'open3'

module ClusterStorage
  # What is on a volume's disk now. The recipe asks before each step that writes
  # to the disk, at converge time.
  class Disk
    # Where sgdisk starts the first partition of an empty disk.
    FIRST_PARTITION_OFFSET = 1024 * 1024
    # How much to read at each end of a disk to show that reading it works.
    READ_CHECK_BYTES = 4 * 1024 * 1024

    def initialize(device, uuid:, label:)
      @device = device
      @uuid = uuid
      @label = label
    end

    # - :provisioned  the volume, known by its UUID, is on the disk
    # - :partitioned  the disk has only the partition the recipe makes, still
    #                 empty: a converge stopped before formatting it
    # - :blank        nothing is on the disk
    #
    # Raises for anything else, a disk that is missing or can't be read included.
    def state
      refuse 'the disk does not exist. Is it connected, and is its by_id right?' unless ::File.exist?(@device)

      partitions = ::Dir.glob("#{@device}-part*").sort
      signatures = [@device, *partitions].to_h { |device| [device, signatures_on(device)] }
      return :provisioned if signatures.values.flatten.any? { |signature| volume?(signature) }

      refuse_volume_elsewhere(signatures.keys)
      partitioned = own_partition_table?(signatures[@device])
      foreign = signatures.reject { |device, found| found.empty? || (partitioned && device == @device) }
      refuse_contents "it is not blank, it has #{describe(foreign)}" unless foreign.empty?

      signatures.each_key { |device| check_readable(device) }
      return :partitioned if partitioned

      # The kernel can remember partitions whose table has been wiped.
      refuse "it has no partition table, but the kernel still sees #{partitions.join(', ')}" unless partitions.empty?
      refuse_leftover_filesystem
      :blank
    end

    private

    def volume?(signature)
      signature['uuid'].to_s.casecmp?(@uuid)
    end

    # Every filesystem, partition table, RAID, LVM or LUKS signature on a device.
    # Unlike blkid's, wipefs's exit status tells "none" from "can't read it".
    def signatures_on(device)
      out, err, status = run('wipefs', '--no-act', '--json', '--output', 'TYPE,UUID,LABEL', device)
      found = status.success? && !out.strip.empty? ? ::JSON.parse(out).fetch('signatures') : []
      refuse "wipefs could not read #{device}: #{err.strip}" unless status.success? && (err.empty? || found.any?)
      found
    rescue ::JSON::ParserError, ::KeyError => e
      refuse "could not understand wipefs's output for #{device}: #{e.message}"
    end

    # Whether the whole disk holds only the table the recipe makes: GPT, with one
    # partition named after the volume.
    def own_partition_table?(signatures)
      types = signatures.map { |signature| signature['type'] }
      return false unless types.include?('gpt') && (types - %w(gpt PMBR)).empty?

      out, err, status = run('partx', '--pairs', '--output', 'NR,NAME', @device)
      refuse "partx could not read its partition table: #{err.strip}" unless status.success?
      out.strip == %(NR="1" NAME="#{@label}")
    end

    # Wiping a disk's partition table leaves the filesystems that were in it, and
    # the new partition would start where the first of them usually does.
    def refuse_leftover_filesystem
      out, err, status = run('blkid', '--probe', '--offset', FIRST_PARTITION_OFFSET.to_s, @device)
      # blkid exits 2 when it finds nothing, but also when it can't read the disk,
      # and then it says so.
      return if status.exitstatus == 2 && out.empty? && err.empty?

      found = [out, err].map(&:strip).reject(&:empty?).join('; ')
      refuse_contents "it has no partition table, but something is left where the first partition would start (#{found})"
    end

    # wipefs and blkid can take a read error for "nothing here".
    def check_readable(device)
      ::File.open(device, 'rb') do |file|
        file.read(READ_CHECK_BYTES)
        size = file.seek(0, ::IO::SEEK_END) && file.pos
        refuse "#{device} has no size" if size == 0
        file.seek([size - READ_CHECK_BYTES, 0].max)
        file.read(READ_CHECK_BYTES)
      end
    rescue ::SystemCallError => e
      refuse "could not read #{device}: #{e.message}"
    end

    # A second filesystem with the same UUID would leave it to chance which one
    # gets mounted.
    def refuse_volume_elsewhere(own_devices)
      link = "/dev/disk/by-uuid/#{@uuid}"
      return unless ::File.exist?(link)

      device = ::File.realpath(link)
      return if own_devices.any? { |own| ::File.realpath(own) == device }
      refuse "the volume with UUID #{@uuid} is on #{device} instead. Is the volume's by_id right?"
    end

    def describe(signatures)
      signatures.map { |device, found| "#{found.map { |s| name_of(s) }.uniq.join(', ')} on #{device}" }.join('; ')
    end

    def name_of(signature)
      details = %w(label uuid).select { |key| signature[key] }.map { |key| "#{key}=#{signature[key]}" }
      [signature['type'], *details].join(' ')
    end

    def run(*command)
      ::Open3.capture3({ 'LC_ALL' => 'C' }, *command)
    rescue ::SystemCallError => e
      refuse "could not run #{command.first}: #{e.message}"
    end

    def refuse(reason)
      raise "cluster-storage: not touching #{@device} for volume #{@label} (UUID #{@uuid}): #{reason}"
    end

    def refuse_contents(found)
      refuse "#{found}. Only a blank disk is partitioned and formatted. If nothing on this one is needed, wipe " \
             'its partitions and then the disk by hand with wipefs --all, or, if its partition table is already ' \
             'gone, zero its first few MiB. Then converge again.'
    end
  end
end
