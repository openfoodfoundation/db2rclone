# frozen_string_literal: true

require "yaml"
require "erb"

module Db2Rclone
  # Loads and exposes the db2rclone.yml configuration. The file is
  # rendered through ERB (for inlining secrets from ENV) and contains one
  # section per environment, like Rails' database.yml.
  class Config
    def self.load(path:, env:, database: {})
      raise Error, "Missing config file #{path}" unless File.exist?(path)

      yaml = YAML.safe_load(ERB.new(File.read(path)).result, aliases: true)
      # An empty file parses as nil, an empty section as nil too.
      section = yaml[env.to_s] if yaml.is_a?(Hash)
      raise Error, "No '#{env}' section in #{path}" unless section.is_a?(Hash)

      new(section, app_database: database)
    end

    # @param attributes [Hash] one environment section of db2rclone.yml
    # @param app_database [Hash] database settings from the host app
    #   (e.g. Rails' database.yml); overridable per key via `database:`.
    def initialize(attributes, app_database: {})
      @attributes = attributes
      @app_database = app_database
    end

    def bucket = required("bucket")
    def prefix = @attributes["prefix"].to_s
    def rclone = hash_setting("rclone", required("rclone"))
    def retention = hash_setting("retention", @attributes["retention"] || {})

    # A list of command-line flags for the dump tool, or nil for the
    # handler's defaults. A single string would be passed on as one
    # argument (or crash), so reject anything but a list of strings.
    def dump_options
      options = @attributes["dump_options"]
      return nil if options.nil?
      return options if options.is_a?(Array) && options.all?(String)

      raise Error, "'dump_options' in db2rclone.yml must be a list of " \
                   "flags (one per line, each starting with '- '), got " \
                   "#{options.inspect}"
    end

    # Backup files are named "#{name}-#{timestamp}.sql.gz". List and
    # prune only consider backups with this name, so several apps can
    # safely share a bucket/prefix.
    def name
      @attributes["name"] || database["name"] || database.fetch("database")
    end

    def database
      overrides = hash_setting("database", @attributes["database"] || {})
      stringify(@app_database).merge(overrides)
    end

    private

    # An empty value counts as missing. It typically comes from ERB
    # reading an unset ENV variable (`bucket: <%= ENV["BUCKET"] %>`), and
    # an empty bucket would point rclone at the root of the remote, where
    # it lists *all buckets* (S3: s3:ListAllMyBuckets) instead of backups.
    def required(key)
      value = @attributes[key]
      return value unless value.nil? || value.to_s.strip.empty?

      raise Error, "Missing '#{key}' in the db2rclone.yml section " \
                   "for this environment (is the ENV variable it reads set?)"
    end

    # A key left empty in YAML (`retention:`) arrives as nil and a
    # scalar would crash much later; fail early with a clear message.
    def hash_setting(key, value)
      return value if value.is_a?(Hash)

      raise Error, "'#{key}' in db2rclone.yml must be a mapping of " \
                   "settings, got #{value.inspect}"
    end

    def stringify(hash)
      hash.to_h { |key, value| [key.to_s, value] }
    end
  end
end
