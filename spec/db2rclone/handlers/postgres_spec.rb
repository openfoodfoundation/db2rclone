# frozen_string_literal: true

RSpec.describe Db2Rclone::Handlers::Postgres do
  let(:shell) { FakeShell.new }
  let(:database) do
    {
      "adapter" => "postgresql",
      "host" => "db.internal",
      "port" => 5433,
      "username" => "backup",
      "password" => "s3cret",
      "database" => "shop",
    }
  end
  subject(:handler) { described_class.new(database, nil, shell: shell) }

  describe "#dump" do
    it "pipes pg_dump through gzip with restore-friendly default options" do
      handler.dump("/tmp/backup.sql.gz")

      call = shell.pipes.last
      expect(call.stages[0]).to eq(
        "pg_dump -h db.internal -p 5433 -U backup --no-password " \
        "--clean --if-exists --no-owner --no-privileges shop",
      )
      expect(call.stages[1]).to eq "gzip > /tmp/backup.sql.gz"
    end

    it "passes the password via PGPASSWORD, not the command line" do
      handler.dump("/tmp/backup.sql.gz")

      call = shell.pipes.last
      expect(call.env).to eq("PGPASSWORD" => "s3cret")
      expect(call.stages.join).not_to include "s3cret"
    end

    it "uses custom dump options when given" do
      handler = described_class.new(database, ["--schema=public"], shell: shell)

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first).to include "--schema\\=public shop"
    end

    it "omits -p without a port, so libpq (or PGPORT) picks it" do
      handler = described_class.new(database.except("port"), nil, shell: shell)

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first).not_to match(/ -p /)
    end

    it "splits a configured dump_command into words" do
      handler = described_class.new(
        database.merge("dump_command" => "nice -n 19 /usr/lib/postgresql/18/bin/pg_dump"),
        nil, shell: shell
      )

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first)
        .to start_with "nice -n 19 /usr/lib/postgresql/18/bin/pg_dump -h "
    end

    it "omits -h without a host, so libpq uses its Unix socket" do
      handler = described_class.new(
        database.except("host", "port"), nil, shell: shell
      )

      handler.dump("/tmp/backup.sql.gz")

      dump = shell.pipes.last.stages.first
      expect(dump).not_to include "-h"
      expect(dump).not_to match(/ -p /)
    end

    it "accepts a socket directory as host" do
      handler = described_class.new(
        database.merge("host" => "/var/run/postgresql"), nil, shell: shell
      )

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first)
        .to include "-h /var/run/postgresql"
    end
  end

  describe "#restore" do
    it "pipes the local backup file through gunzip into psql, " \
       "stopping on error inside a single transaction" do
      handler.restore("/tmp/a.sql.gz")

      call = shell.pipes.last
      expect(call.env).to eq("PGPASSWORD" => "s3cret")
      expect(call.stages).to eq [
        "gunzip -c /tmp/a.sql.gz",
        "psql -h db.internal -p 5433 -U backup --no-password --quiet " \
        "--output /dev/null --set ON_ERROR_STOP\\=1 " \
        "--single-transaction -d shop",
      ]
    end

    it "restores without a transaction or ON_ERROR_STOP when not strict " \
       "(db2fog legacy dumps)" do
      handler.restore("/tmp/a.sql.gz", strict: false)

      psql = shell.pipes.last.stages.last
      expect(psql).not_to include "ON_ERROR_STOP"
      expect(psql).not_to include "--single-transaction"
      expect(psql).to end_with "-d shop"
    end
  end

  it "never prompts for a password" do
    handler.dump("/tmp/backup.sql.gz")
    handler.restore("/tmp/a.sql.gz")

    shell.pipes.each do |call|
      expect(call.stages.join(" ")).to include "--no-password"
    end
  end

  it "treats an empty port (e.g. from an unset ENV in database.yml) as " \
     "no port" do
    handler = described_class.new(database.merge("port" => ""), nil,
                                  shell: shell)

    handler.dump("/tmp/backup.sql.gz")

    expect(shell.pipes.last.stages.first).not_to match(/ -p /)
  end

  it "honours a restore_command, split into words" do
    handler = described_class.new(
      database.merge("restore_command" => "/usr/lib/postgresql/18/bin/psql"),
      nil, shell: shell
    )

    handler.restore("/tmp/a.sql.gz")

    expect(shell.pipes.last.stages.last)
      .to start_with "/usr/lib/postgresql/18/bin/psql -h "
  end
end
