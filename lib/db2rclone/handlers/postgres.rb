# frozen_string_literal: true

require "shellwords"

module Db2Rclone
  module Handlers
    # Dumps and restores PostgreSQL databases. The password is passed via
    # PGPASSWORD, keeping it out of the process list. The default options
    # produce a plain SQL dump that restores cleanly into an existing
    # database — even one on a freshly provisioned server:
    #
    # --no-owner and --no-privileges keep ALTER OWNER and GRANT/REVOKE
    # statements out of the dump, because they reference roles that may
    # not exist on the restore target and would abort the whole
    # single-transaction restore. pg_dump never includes roles (that is
    # pg_dumpall --globals-only), so a dump must not depend on them.
    class Postgres
      DEFAULT_OPTIONS = ["--clean", "--if-exists", "--no-owner",
                         "--no-privileges"].freeze

      def initialize(database, dump_options = nil, shell: Shell)
        @db = database
        @options = dump_options || DEFAULT_OPTIONS
        @shell = shell
      end

      def dump(target)
        @shell.pipe(pg_env,
                    [*(Handlers.command_words(@db["dump_command"]) ||
                       ["pg_dump"]), *connection_args,
                     *@options, @db.fetch("database")].shelljoin,
                    "gzip > #{target.shellescape}")
      end

      # Restores a local, already verified backup file: all or nothing,
      # in a single transaction that stops at the first error.
      #
      # strict: false restores like db2fog did — no transaction, carrying
      # on past errors. Only for db2fog's legacy dumps, which can't be
      # restored strictly into an empty database.
      #
      # --quiet and --output /dev/null keep psql from printing a line per
      # statement; errors and notices still go to stderr.
      def restore(path, strict: true)
        strict_args = ["--set", "ON_ERROR_STOP=1", "--single-transaction"]
        @shell.pipe(pg_env,
                    "gunzip -c #{path.shellescape}",
                    [*(Handlers.command_words(@db["restore_command"]) ||
                       ["psql"]), *connection_args, "--quiet",
                     "--output", "/dev/null",
                     *(strict ? strict_args : []),
                     "-d", @db.fetch("database")].shelljoin)
      end

      private

      def pg_env
        { "PGPASSWORD" => @db["password"].to_s }
      end

      # Without a host, libpq connects through the default Unix socket
      # (honouring peer authentication). A host that is a directory path
      # selects a specific socket directory — psql handles that natively.
      #
      # Without a port, -p is left out so libpq picks one itself (5432,
      # or PGPORT / a service file if set) instead of being overridden.
      #
      # --no-password: never prompt. A missing or wrong password must fail
      # the (usually unattended) job, not wait for keyboard input.
      # ~/.pgpass and peer authentication still work.
      def connection_args
        args = []
        host = @db["host"]
        port = @db["port"].to_s
        args += ["-h", host.to_s] unless host.to_s.empty?
        args += ["-p", port] unless port.empty?
        args += ["-U", @db["username"].to_s] unless @db["username"].to_s.empty?
        args + ["--no-password"]
      end
    end
  end
end
