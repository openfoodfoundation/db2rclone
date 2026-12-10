# frozen_string_literal: true

require "stringio"

RSpec.describe Db2Rclone::Runner do
  let(:config) do
    Db2Rclone::Config.new(
      { "bucket" => "backups", "rclone" => { "type" => "s3" } },
      app_database: { "adapter" => "postgresql", "database" => "shop" },
    )
  end
  let(:rclone) do
    instance_double(Db2Rclone::Rclone,
                    remote_path: "backup:backups",
                    env: { "RCLONE_CONFIG_BACKUP_TYPE" => "s3" })
  end
  let(:handler) { instance_double(Db2Rclone::Handlers::Postgres) }
  let(:retention) { instance_double(Db2Rclone::Retention) }
  let(:out) { StringIO.new }

  let(:shell) { FakeShell.new }

  subject(:runner) do
    described_class.new(config, rclone: rclone, handler: handler,
                                retention: retention, shell: shell, out: out)
  end

  def entry(key)
    Db2Rclone::Rclone::Entry.new(key, Time.now, 1024)
  end

  describe "#backup" do
    it "dumps to a temporary file and uploads it with a timestamped name" do
      dumped_path = nil
      allow(handler).to receive(:dump) do |path|
        dumped_path = path
        File.write(path, "dump")
      end
      allow(rclone).to receive(:upload)

      filename = runner.backup(time: Time.utc(2026, 7, 15, 4, 30, 0))

      expect(filename).to eq "shop-20260715T043000.sql.gz"
      expect(dumped_path).to end_with filename
      expect(rclone).to have_received(:upload)
        .with(dumped_path, filename)
      expect(File.exist?(dumped_path)).to be false # tmpdir cleaned up
    end

    it "uses the configured name when given" do
      config = Db2Rclone::Config.new(
        { "bucket" => "b", "rclone" => {}, "name" => "myapp-production" },
        app_database: { "adapter" => "postgresql", "database" => "shop" },
      )
      runner = described_class.new(config, rclone: rclone, handler: handler,
                                           retention: retention, out: out)
      allow(handler).to receive(:dump) { |path| File.write(path, "dump") }
      allow(rclone).to receive(:upload)

      filename = runner.backup(time: Time.utc(2026, 7, 15, 4, 30, 0))

      expect(filename).to eq "myapp-production-20260715T043000.sql.gz"
    end
  end

  describe "#prune" do
    it "deletes exactly the prunable entries" do
      keep = entry("shop-20260715T043000.sql.gz")
      doomed = entry("shop-20260101T043000.sql.gz")
      allow(rclone).to receive(:entries).and_return([keep, doomed])
      allow(retention).to receive(:prunable).with([keep, doomed])
                                            .and_return([doomed])
      allow(rclone).to receive(:delete)

      expect(runner.prune).to eq [doomed]
      expect(rclone).to have_received(:delete).with(doomed.key)
      expect(rclone).not_to have_received(:delete).with(keep.key)
    end

    it "deletes nothing on a dry run, but reports what it would delete" do
      doomed = entry("shop-20260101T043000.sql.gz")
      allow(rclone).to receive(:entries).and_return([doomed])
      allow(retention).to receive(:prunable).and_return([doomed])
      allow(rclone).to receive(:delete)

      expect(runner.prune(dry_run: true)).to eq [doomed]
      expect(rclone).not_to have_received(:delete)
      expect(out.string).to include "Would delete #{doomed.key} (dry run)"
    end

    it "deletes nothing when the policy keeps everything" do
      allow(rclone).to receive(:entries).and_return([])
      allow(retention).to receive(:prunable).and_return([])
      allow(rclone).to receive(:delete)

      expect(runner.prune).to eq []
      expect(rclone).not_to have_received(:delete)
      expect(out.string).to include "Nothing to prune."
    end
  end

  describe "#restore" do
    it "downloads the backup, verifies it, and restores the local file" do
      downloaded = nil
      allow(rclone).to receive(:download) do |key, path|
        downloaded = path
        File.write(path, "backup data")
      end
      restored = nil
      allow(handler).to receive(:restore) { |path| restored = path }

      runner.restore("shop-20260715T043000.sql.gz")

      expect(downloaded).to end_with "/shop-20260715T043000.sql.gz"
      expect(restored).to eq downloaded
      # gzip -t ran against the downloaded file before the import
      verify = shell.executes.last
      expect(verify.stages).to eq ["gzip", "-t", downloaded]
      expect(File.exist?(downloaded)).to be false # tmpdir cleaned up
    end

    it "refuses to touch the database when the download is corrupt" do
      allow(rclone).to receive(:download) { |_, path| File.write(path, "x") }
      allow(handler).to receive(:restore)
      allow(shell).to receive(:execute)
        .and_raise(Db2Rclone::CommandFailed.new("gzip failed"))

      expect { runner.restore("shop-20260715T043000.sql.gz") }
        .to raise_error(Db2Rclone::Error, /corrupt.*not touched/m)
      expect(handler).not_to have_received(:restore)
    end
  end

  describe "#restore latest" do
    before do
      allow(rclone).to receive(:download) do |_, path|
        File.write(path, "backup data")
      end
      allow(handler).to receive(:restore)
    end

    it "restores the newest backup of this app" do
      allow(rclone).to receive(:entries).and_return(
        [entry("shop-20260715T043000.sql.gz"),
         entry("shop-20260714T043000.sql.gz")],
      )

      runner.restore("latest")

      expect(rclone).to have_received(:download)
        .with("shop-20260715T043000.sql.gz", anything)
    end

    it "fails clearly when there are no backups" do
      allow(rclone).to receive(:entries).and_return([])

      expect { runner.restore("latest") }
        .to raise_error(Db2Rclone::Error, /No backups named shop-\*/)
      expect(handler).not_to have_received(:restore)
    end
  end

  describe "#restore of a db2fog backup" do
    before do
      allow(rclone).to receive(:download) do |_, path|
        File.write(path, "backup data")
      end
      allow(handler).to receive(:restore)
    end

    it "restores non-strictly, like db2fog did" do
      runner.restore("dump-shop-202611300400.sql.gz")

      expect(handler).to have_received(:restore)
        .with(end_with("dump-shop-202611300400.sql.gz"), strict: false)
      expect(out.string).to include "made by db2fog"
    end

    it "restores db2rclone backups strictly" do
      runner.restore("shop-20260715T043000.sql.gz")

      expect(handler).to have_received(:restore)
        .with(end_with("shop-20260715T043000.sql.gz"))
    end
  end

  describe "#restore key validation" do
    it "rejects keys with path separators or the wrong extension" do
      ["../../etc/passwd", "a/b.sql.gz", "backup.sql", "", "x.sql.gz.txt"]
        .each do |key|
          expect { runner.restore(key) }
            .to raise_error(Db2Rclone::Error, /Invalid backup key/)
        end
    end
  end

  describe "#list" do
    it "prints key, size, and time for each backup" do
      allow(rclone).to receive(:entries).and_return(
        [Db2Rclone::Rclone::Entry.new("shop-20260715T043000.sql.gz",
                                      Time.utc(2026, 7, 15, 4, 30), 5_242_880)],
      )

      runner.list

      expect(out.string).to include "shop-20260715T043000.sql.gz"
      expect(out.string).to include "5.0 MB"
      expect(out.string).to include "2026-07-15 04:30 UTC"
    end
  end

  describe "an adapter without a dump handler" do
    let(:config) do
      Db2Rclone::Config.new(
        { "bucket" => "backups", "rclone" => { "type" => "s3" } },
        app_database: { "adapter" => "sqlite3", "database" => "app" },
      )
    end
    subject(:runner) do
      described_class.new(config, rclone: rclone, retention: retention,
                                  shell: shell, out: out)
    end

    it "can still list and prune, which never touch the database" do
      allow(rclone).to receive(:entries).and_return([])
      allow(retention).to receive(:prunable).and_return([])

      expect { runner.list }.not_to raise_error
      expect(runner.prune).to eq []
    end

    it "fails clearly on backup" do
      expect { runner.backup }
        .to raise_error(Db2Rclone::Error, /No handler for adapter "sqlite3"/)
    end
  end
end
