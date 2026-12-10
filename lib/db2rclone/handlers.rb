# frozen_string_literal: true

require "shellwords"

require "db2rclone/handlers/mysql"
require "db2rclone/handlers/postgres"

module Db2Rclone
  module Handlers
    # Splits a configured dump_command/restore_command into words, so
    # it may carry arguments. nil (or blank) means "use the default".
    def self.command_words(command)
      words = command.to_s.shellsplit
      words.empty? ? nil : words
    end

    # Picks a handler based on the (ActiveRecord) adapter name.
    def self.for(database, dump_options = nil, shell: Shell)
      case database["adapter"].to_s
      when /mysql|trilogy|mariadb/
        MySQL.new(database, dump_options, shell: shell)
      when /postgres|postgis/
        Postgres.new(database, dump_options, shell: shell)
      else
        raise Error,
              "No handler for adapter #{database["adapter"].inspect} " \
              "(supported: mysql2, trilogy, postgresql, postgis)"
      end
    end
  end
end
