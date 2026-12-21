#!/bin/sh
# Repliance · database roles on the first start of an empty database volume. Runs once inside the
# official postgres image (docker-entrypoint-initdb.d) as superuser.
#   owner role: owns the database, schema and tables; used only by the migrate and backup services
#               (CREATEDB for the backup verification and restore, pg_signal_backend to end the
#               app's sessions during a migration or restore).
#   app role:   the running app; gets data-only privileges after every migration.
# Passwords are read from the secret files by psql (\getenv), never passed on a command line.
set -eu

export REPLIANCE_OWNER_PASSWORD="$(cat "$DB_OWNER_PASSWORD_FILE")"
export REPLIANCE_APP_PASSWORD="$(cat "$DB_PASSWORD_FILE")"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
    -v owner="$DB_OWNER_USERNAME" -v app="$DB_USERNAME" -v db="$POSTGRES_DB" <<'SQL'
\getenv owner_password REPLIANCE_OWNER_PASSWORD
\getenv app_password REPLIANCE_APP_PASSWORD
CREATE ROLE :"owner" LOGIN NOSUPERUSER CREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'owner_password';
CREATE ROLE :"app" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT PASSWORD :'app_password';
GRANT pg_signal_backend TO :"owner";
ALTER DATABASE :"db" OWNER TO :"owner";
REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"db" TO :"app";
-- The maintenance databases: only the owner role connects (backup verification, restore).
REVOKE CONNECT, TEMPORARY ON DATABASE postgres FROM PUBLIC;
REVOKE CONNECT, TEMPORARY ON DATABASE template1 FROM PUBLIC;
GRANT CONNECT ON DATABASE postgres TO :"owner";
\connect :"db"
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
SQL
unset REPLIANCE_OWNER_PASSWORD REPLIANCE_APP_PASSWORD
echo "repliance: roles $DB_OWNER_USERNAME (owner) and $DB_USERNAME (app) created"
