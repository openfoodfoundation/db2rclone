# frozen_string_literal: true

require "tempfile"

RSpec.describe Db2Rclone::Config do
  def write_config(content)
    file = Tempfile.new(["db2rclone", ".yml"])
    file.write(content)
    file.flush
    file
  end

  describe ".load" do
    it "loads the section for the given environment" do
      file = write_config(<<~YAML)
        production:
          bucket: prod-backups
          rclone:
            type: s3
        staging:
          bucket: staging-backups
          rclone:
            type: s3
      YAML

      config = described_class.load(path: file.path, env: "staging")

      expect(config.bucket).to eq "staging-backups"
    end

    it "renders ERB, so secrets can come from ENV" do
      file = write_config(<<~YAML)
        production:
          bucket: backups
          rclone:
            access_key_id: <%= "from-" + "erb" %>
      YAML

      config = described_class.load(path: file.path, env: "production")

      expect(config.rclone).to eq("access_key_id" => "from-erb")
    end

    it "supports YAML aliases for shared defaults" do
      file = write_config(<<~YAML)
        default: &default
          retention:
            keep_daily: 3
        production:
          <<: *default
          bucket: backups
      YAML

      config = described_class.load(path: file.path, env: "production")

      expect(config.retention).to eq("keep_daily" => 3)
    end

    it "raises a helpful error when the file is missing" do
      expect {
        described_class.load(path: "/nonexistent.yml", env: "production")
      }.to raise_error(Db2Rclone::Error, /Missing config file/)
    end

    it "raises a helpful error when the environment section is missing" do
      file = write_config("production:\n  bucket: backups\n")

      expect {
        described_class.load(path: file.path, env: "development")
      }.to raise_error(Db2Rclone::Error, /No 'development' section/)
    end

    it "raises a helpful error for an empty file or an empty section" do
      ["", "production:\n"].each do |content|
        file = write_config(content)

        expect {
          described_class.load(path: file.path, env: "production")
        }.to raise_error(Db2Rclone::Error, /No 'production' section/)
      end
    end
  end

  describe "#database" do
    it "merges config file overrides into the app's database settings" do
      config = described_class.new(
        { "database" => { "host" => "replica.internal" } },
        app_database: { adapter: "mysql2", host: "primary", database: "app" },
      )

      expect(config.database).to eq(
        "adapter" => "mysql2",
        "host" => "replica.internal",
        "database" => "app",
      )
    end
  end

  describe "#database with an empty `database:` key" do
    it "treats it as no overrides" do
      config = described_class.new({ "database" => nil },
                                   app_database: { database: "app" })

      expect(config.database).to eq("database" => "app")
    end

    it "rejects a value that isn't a mapping" do
      config = described_class.new({ "database" => "replica" })

      expect { config.database }
        .to raise_error(Db2Rclone::Error, /'database'.*mapping/)
    end
  end

  describe "#dump_options" do
    it "accepts a list of flags" do
      config = described_class.new({ "dump_options" => ["--quick"] })

      expect(config.dump_options).to eq ["--quick"]
    end

    it "rejects a single string, with a hint to write a list" do
      config = described_class.new(
        { "dump_options" => "--single-transaction --quick" },
      )

      expect { config.dump_options }
        .to raise_error(Db2Rclone::Error, /'dump_options'.*list/)
    end

    it "rejects a list with non-string entries" do
      config = described_class.new({ "dump_options" => ["--quick", 1] })

      expect { config.dump_options }
        .to raise_error(Db2Rclone::Error, /'dump_options'/)
    end
  end

  describe "#name" do
    it "defaults to the database name" do
      config = described_class.new({}, app_database: { database: "shop" })

      expect(config.name).to eq "shop"
    end

    it "prefers a name from the database settings (set by Runner.for_rails)" do
      config = described_class.new(
        {},
        app_database: { database: "shop", name: "myapp-production" },
      )

      expect(config.name).to eq "myapp-production"
    end

    it "can be set explicitly, overriding everything else" do
      config = described_class.new({ "name" => "custom" },
                                   app_database: { database: "shop",
                                                   name: "myapp-production" })

      expect(config.name).to eq "custom"
    end
  end

  describe "required keys" do
    it "treats an empty bucket (e.g. from an unset ENV variable) as " \
       "missing, instead of listing the whole remote" do
      ["", "  ", nil].each do |bucket|
        config = described_class.new({ "bucket" => bucket })

        expect { config.bucket }
          .to raise_error(Db2Rclone::Error, /Missing 'bucket'.*ENV/)
      end
    end

    it "raises a helpful error when bucket or rclone is missing" do
      config = described_class.new({})

      expect { config.bucket }
        .to raise_error(Db2Rclone::Error, /Missing 'bucket'/)
      expect { config.rclone }
        .to raise_error(Db2Rclone::Error, /Missing 'rclone'/)
    end
  end

  describe "defaults" do
    it "returns sensible defaults for optional keys" do
      config = described_class.new({ "bucket" => "backups" })

      expect(config.prefix).to eq ""
      expect(config.retention).to eq({})
      expect(config.dump_options).to be_nil
    end

    it "treats an empty `retention:` key as no retention settings" do
      config = described_class.new({ "retention" => nil })

      expect(config.retention).to eq({})
    end

    it "rejects retention or rclone settings that aren't a mapping" do
      config = described_class.new({ "retention" => "7", "rclone" => "s3" })

      expect { config.retention }
        .to raise_error(Db2Rclone::Error, /'retention'.*mapping/)
      expect { config.rclone }
        .to raise_error(Db2Rclone::Error, /'rclone'.*mapping/)
    end
  end
end
