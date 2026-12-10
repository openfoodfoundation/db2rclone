# frozen_string_literal: true

require "tempfile"
require "zlib"

RSpec.describe Db2Rclone::Handlers::MySQL do
  let(:shell) { FakeShell.new(available_binaries: []) }
  let(:database) do
    {
      "adapter" => "mysql2",
      "host" => "db.internal",
      "port" => 3307,
      "username" => "backup",
      "password" => "s3cret",
      "database" => "shop",
    }
  end
  subject(:handler) { described_class.new(database, nil, shell: shell) }

  describe "#dump" do
    it "pipes mysqldump through gzip with safe default options" do
      handler.dump("/tmp/backup.sql.gz")

      dump, gzip = shell.pipes.last.stages
      # Note: shelljoin escapes "=" as "\=" — harmless to the shell.
      expect(dump).to match(
        %r{\Amysqldump --defaults-extra-file\\=\S+\.cnf --single-transaction --quick shop\z},
      )
      expect(gzip).to eq "gzip > /tmp/backup.sql.gz"
    end

    it "prefers mariadb-dump when available" do
      shell.available_binaries = ["mariadb-dump"]

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first).to start_with "mariadb-dump "
    end

    it "uses custom dump options when given" do
      handler = described_class.new(
        database,
        ["--single-transaction", "--routines", "--events"],
        shell: shell,
      )

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first)
        .to include "--single-transaction --routines --events shop"
    end

    it "writes credentials to a defaults file, not the command line" do
      defaults_path = nil
      allow(shell).to receive(:pipe) do |_env, dump, _gzip|
        defaults_path = dump[/--defaults-extra-file\\?=(\S+\.cnf)/, 1]
        expect(File.read(defaults_path)).to include(
          'host="db.internal"', "port=3307", 'user="backup"',
          'password="s3cret"'
        )
        expect(File.stat(defaults_path).mode & 0o777).to eq 0o600
      end

      handler.dump("/tmp/backup.sql.gz")

      expect(defaults_path).not_to be_nil
      expect(File.exist?(defaults_path)).to be false # cleaned up afterwards
    end

    it "escapes backslashes and quotes so credentials survive the " \
       "option-file parser" do
      handler = described_class.new(
        database.merge("password" => 'pa"ss\t\\word'), nil, shell: shell
      )
      cnf = nil
      allow(shell).to receive(:pipe) do |_env, dump, _gzip|
        cnf = File.read(dump[/--defaults-extra-file\\?=(\S+\.cnf)/, 1])
      end

      handler.dump("/tmp/backup.sql.gz")

      # \t would otherwise become a TAB and " would end the value early.
      expect(cnf).to include 'password="pa\\"ss\\\\t\\\\word"'
    end

    it "dumps in utf8mb4 by default, so 4-byte characters survive " \
       "clients whose built-in default is utf8mb3" do
      cnf = nil
      allow(shell).to receive(:pipe) do |_env, dump, _gzip|
        cnf = File.read(dump[/--defaults-extra-file\\?=(\S+\.cnf)/, 1])
      end

      handler.dump("/tmp/backup.sql.gz")

      expect(cnf).to include 'default-character-set="utf8mb4"'
    end

    it "uses the app's configured encoding, like db2fog did" do
      handler = described_class.new(
        database.merge("encoding" => "latin1"), nil, shell: shell
      )
      cnf = nil
      allow(shell).to receive(:pipe) do |_env, dump, _gzip|
        cnf = File.read(dump[/--defaults-extra-file\\?=(\S+\.cnf)/, 1])
      end

      handler.dump("/tmp/backup.sql.gz")

      expect(cnf).to include 'default-character-set="latin1"'
    end

    it "treats an empty port as the default" do
      handler = described_class.new(
        database.merge("port" => ""), nil, shell: shell
      )
      cnf = nil
      allow(shell).to receive(:pipe) do |_env, dump, _gzip|
        cnf = File.read(dump[/--defaults-extra-file\\?=(\S+\.cnf)/, 1])
      end

      handler.dump("/tmp/backup.sql.gz")

      expect(cnf).to include "port=3306"
    end

    it "rejects credentials containing line breaks" do
      handler = described_class.new(
        database.merge("password" => "evil\nhost=attacker"), nil, shell: shell
      )

      expect { handler.dump("/tmp/backup.sql.gz") }
        .to raise_error(Db2Rclone::Error, /line breaks/)
    end
  end

  describe "#restore" do
    it "pipes the local backup file through gunzip into mysql, " \
       "truncating mysql's stderr so failing statements are not echoed " \
       "in full" do
      handler.restore("/tmp/a.sql.gz")

      call = shell.pipes.last
      expect(call.stages[0]).to eq "gunzip -c /tmp/a.sql.gz"
      expect(call.stages[1]).to match(
        %r{\A\{ mysql --defaults-extra-file\\=\S+\.cnf shop 2>&1 >&3 \| tail -c \d+ >&2; \} 3>&1\z},
      )
    end

    it "prefers the mariadb client when available" do
      shell.available_binaries = ["mariadb"]

      handler.restore("/tmp/a.sql.gz")

      expect(shell.pipes.last.stages[1]).to start_with "{ mariadb "
    end

    it "honours an explicit restore_command" do
      handler = described_class.new(
        database.merge("restore_command" => "/opt/mysql/bin/mysql"),
        nil, shell: shell
      )

      handler.restore("/tmp/a.sql.gz")

      expect(shell.pipes.last.stages[1])
        .to start_with "{ /opt/mysql/bin/mysql "
    end

    it "prints mysql's error tail before returning and keeps its exit " \
       "status (a real bash run)" do
      handler = described_class.new(
        database.merge("restore_command" =>
                         "bash -c 'cat >/dev/null; echo ERROR-tail >&2; " \
                         "exit 7' restore"),
        nil, shell: Db2Rclone::Shell
      )
      Tempfile.create(["backup", ".sql.gz"]) do |file|
        file.write(Zlib.gzip("SELECT 1;"))
        file.flush

        expect {
          expect { handler.restore(file.path) }
            .to raise_error(Db2Rclone::CommandFailed)
        }.to output(/ERROR-tail/).to_stderr_from_any_process
      end
    end
  end

  describe "configured commands with arguments" do
    it "splits dump_command into words instead of quoting it as one" do
      handler = described_class.new(
        database.merge("dump_command" => "nice -n 19 mysqldump"),
        nil, shell: shell
      )

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first)
        .to start_with "nice -n 19 mysqldump --defaults-extra-file"
      expect(shell.captures.last.stages)
        .to eq ["nice", "-n", "19", "mysqldump", "--no-defaults", "--help"]
    end

    it "splits restore_command into words" do
      handler = described_class.new(
        database.merge("restore_command" => "nice mariadb"),
        nil, shell: shell
      )

      handler.restore("/tmp/a.sql.gz")

      expect(shell.pipes.last.stages[1])
        .to start_with "{ nice mariadb --defaults-extra-file"
    end
  end

  describe "MySQL 8 client compatibility" do
    it "asks the dump client whether it knows --column-statistics" do
      handler.dump("/tmp/backup.sql.gz")

      expect(shell.captures.last.stages)
        .to eq ["mysqldump", "--no-defaults", "--help"]
    end

    it "disables column statistics when the client supports them, so " \
       "Oracle's mysqldump 8 can dump MariaDB servers" do
      shell.capture_output = "...  --column-statistics  Dump histograms..."

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first)
        .to include "--column-statistics\\=0 shop"
    end

    it "passes no such option to clients that don't know it" do
      shell.capture_output = "mariadb-dump help text"

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first).not_to include "column-statistics"
    end

    it "leaves an explicit user setting alone" do
      shell.capture_output = "...  --column-statistics ..."
      handler = described_class.new(
        database, ["--column-statistics=1"], shell: shell
      )

      handler.dump("/tmp/backup.sql.gz")

      expect(shell.pipes.last.stages.first.scan("column-statistics").size)
        .to eq 1
    end
  end

  describe "Unix sockets" do
    it "writes socket= instead of host/port when a socket is configured" do
      handler = described_class.new(
        database.merge("socket" => "/run/mysqld/mysqld.sock"),
        nil, shell: shell
      )
      cnf = nil
      allow(shell).to receive(:pipe) do |_env, dump, _gzip|
        cnf = File.read(dump[/--defaults-extra-file\\?=(\S+\.cnf)/, 1])
      end

      handler.dump("/tmp/backup.sql.gz")

      expect(cnf).to include 'socket="/run/mysqld/mysqld.sock"'
      expect(cnf).not_to include "host="
      expect(cnf).not_to include "port="
    end

    it "omits host and port entirely when neither host nor socket is " \
       "given, so the client uses its default socket" do
      handler = described_class.new(
        database.except("host", "port"), nil, shell: shell
      )
      cnf = nil
      allow(shell).to receive(:pipe) do |_env, dump, _gzip|
        cnf = File.read(dump[/--defaults-extra-file\\?=(\S+\.cnf)/, 1])
      end

      handler.dump("/tmp/backup.sql.gz")

      expect(cnf).not_to include "host="
      expect(cnf).not_to include "port="
      expect(cnf).to include 'user="backup"'
    end
  end
end
