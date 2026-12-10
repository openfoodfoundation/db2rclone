# Changelog

## [Unreleased]

## [0.2.0]

- An empty `database:` key is treated as no overrides instead of crashing.
- `dump_options` must be a list; a single string gets a clear error.
- `dump_command` and `restore_command` may include arguments
  (e.g. `nice -n 19 pg_dump`); PostgreSQL now honours `restore_command`.
- PostgreSQL no longer forces `-p 5432` without a configured port, so
  `PGPORT` and libpq service files work.
- MySQL restore errors are printed before the task finishes.
- `list` and `prune` work even for adapters without a dump handler.

## [0.1.0]

- Initial release: backup, list, prune, and restore tasks for
  MySQL/MariaDB and PostgreSQL, targeting any rclone-supported storage.
- `restore[latest]` restores the newest backup.
- `keep_last` retention setting keeps the N newest backups.
- Restores db2fog backups (`dump-…`) the way db2fog did, so they also
  work on an empty database.
- MySQL dumps use the app's `encoding` (default `utf8mb4`) instead of the
  client's built-in default, which could replace emoji with `?`.
- rclone never reads an `rclone.conf` or inherited
  `RCLONE_CONFIG_BACKUP_*` variables.
- `pg_dump`/`psql` never prompt for a password; `psql` restores quietly.
- MySQL restores prefer the `mariadb` client; `restore_command` overrides.
- Clear errors for an empty config file, section or `retention:` key, and
  for an empty `port`.
