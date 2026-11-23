require 'date'
require 'pathname'
require 'fileutils'
require 'zip'
require 'ruian/archive_provenance'
require 'ruian/zip_extraction'

class Ruian
  class RuianUpdater
    include ArchiveProvenance
    include ZipExtraction

    attr_reader :directory

    def initialize(directory = fixtures_directory, snapshot_date: nil)
      @directory = directory
      @snapshot_date = snapshot_date
    end

    # A caller can hold the same lock across both updaters and the ensuing CSV read.
    def self.with_directory_lock(directory)
      File.open(directory, File::RDONLY) do |lock|
        stat = lock.stat
        key = [Process.pid, stat.dev, stat.ino]
        held = Thread.current[:ruian_directory_locks] ||= {}
        return yield if held[key]

        lock.flock(File::LOCK_EX)
        begin
          held[key] = true
          yield
        ensure
          held.delete(key)
        end
      end
    end

    def update!(remove: true, download_new: false)
      with_directory_lock do
        @update_url = url
        download if !filepath.exist? || download_new || cached_snapshot_outdated?
        unpack
        remove_temp if remove
      rescue StandardError
        discard_archive
        raise
      ensure
        @update_url = nil
      end
    end

    def download
      with_directory_lock do
        uri = trusted_uri!(@update_url || url)
        puts "Downloading #{uri} to #{filepath}"
        discard_archive
        File.open(partial_path, 'wb') { |file| fetch(uri, file) }
        # A manifest without its archive only causes a fresh download next time.
        write_manifest(partial_path, source_url: uri.to_s)
        File.rename(partial_path, filepath)
      rescue StandardError
        discard_archive
        raise
      ensure
        FileUtils.rm_f(partial_path)
      end
    end

    def unpack
      with_directory_lock do
        verify_archive!
        print 'Extracting...'
        recover_staging
        staging = Pathname.new(Dir.mktmpdir(staging_prefix, directory))
        extract_into(staging)
        publish_csv(staging)
        puts 'done'
      ensure
        # Preserve the backup if restoring it also failed.
        FileUtils.rm_rf(staging) if staging && (csv_directory.exist? || !staging.join('previous').exist?)
      end
    end

    def most_recent_file(at = Time.respond_to?(:current) ? Time.current : Time.now)
      (Date.new(at.year, at.month, 1) - 1).strftime('%Y%m%d')
    end

    def url
      raise 'Not implemented'
    end

    def file_name
      raise 'Not implemented'
    end

    def remove_temp
      with_directory_lock do
        puts "Removing downloaded file #{filepath}"
        discard_archive
      end
    end

    def remove_old
      with_directory_lock do
        puts "Removing: #{csv_directory}"
        FileUtils.rm_rf(csv_directory)
      end
    end

    def fixtures_directory
      Ruian.root.join('fixtures')
    end

    def csv_directory
      directory.join('CSV')
    end

    def filepath
      directory.join(file_name)
    end

    def extract?(entry, full_path)
      true
    end

    private

    def with_directory_lock(&block)
      self.class.with_directory_lock(directory, &block)
    end

    def snapshot_stamp
      @snapshot_date ? @snapshot_date.strftime('%Y%m%d') : most_recent_file
    end

    def cached_snapshot_outdated?
      manifest = read_manifest
      cached_url = manifest['url'] if manifest.is_a?(Hash)
      return false unless cached_url.is_a?(String)

      # Only a different release of the same archive can be replaced as stale.
      release = %r{(?<=/)\d{8}(?=_)}
      cached_url.sub(release, '') == @update_url.sub(release, '') && cached_url != @update_url
    end

    def discard_archive
      FileUtils.rm_f([filepath, manifest_path, partial_path])
    end

    def recover_staging
      directory.glob("#{staging_prefix}*").each do |staging|
        previous = staging.join('previous')
        File.rename(previous, csv_directory) if previous.exist? && !csv_directory.exist?
        FileUtils.rm_rf(staging)
      end
    end

    def publish_csv(staging)
      previous = staging.join('previous')
      File.rename(csv_directory, previous) if csv_directory.exist?
      File.rename(staging.join(csv_subdirectory), csv_directory)
    rescue StandardError
      File.rename(previous, csv_directory) if previous.exist? && !csv_directory.exist?
      raise
    end
  end
end
