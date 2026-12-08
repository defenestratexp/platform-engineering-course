#!/usr/bin/env bash
# l04 verify: the notebin database, its notes table and the least-privilege 'web'
# account in the lab database. Logs in as 'web' from this machine, the way the app
# will. Changes nothing apart from one row it inserts and deletes, and a CREATE TABLE
# probe that must be refused (and is cleaned up if it is not).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_docker
nb_db_running || unrunnable "the lab database ($NB_DB_CONTAINER) is not running. Run ./setup.sh."
PORT=${M14_DB_PORT:-33061}
WEBPW=$("$NB_DB" password web)

# as_web "<sql>": a mysql client in a throwaway container on the host network,
# connecting to the published port, so it arrives the same way the app will.
as_web() {
    MYSQL_PWD="$WEBPW" docker run --rm -i --name "course-m14-client-$$-$RANDOM" --network host \
        -e MYSQL_PWD "$NB_DB_IMAGE" mysql -h127.0.0.1 -P"$PORT" -uweb -N -B notebin -e "$1"
}

n=$(nb_sql "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='notebin'" 2>/dev/null)
[ "$n" = 1 ] || fail "there is no database called notebin."
cs=$(nb_sql "SELECT DEFAULT_CHARACTER_SET_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='notebin'")
[ "$cs" = utf8mb4 ] || fail "database notebin uses character set '$cs', not utf8mb4."

cols=$(nb_sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY COLUMN_NAME) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='notebin' AND TABLE_NAME='notes'")
[ -n "$cols" ] && [ "$cols" != NULL ] || fail "there is no notes table in notebin."
for c in body created expires id title; do
    echo ",$cols," | grep -q ",$c," || fail "table notes has no '$c' column (it has: $cols)."
done
auto=$(nb_sql "SELECT EXTRA FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='notebin' AND TABLE_NAME='notes' AND COLUMN_NAME='id'")
echo "$auto" | grep -qi auto_increment || fail "notes.id is not AUTO_INCREMENT."
tlen=$(nb_sql "SELECT CHARACTER_MAXIMUM_LENGTH FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='notebin' AND TABLE_NAME='notes' AND COLUMN_NAME='title'")
[ "${tlen:-0}" -ge 100 ] 2>/dev/null || fail "notes.title holds ${tlen:-?} characters; the app allows titles of 100."
idx=$(nb_sql "SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA='notebin' AND TABLE_NAME='notes' AND COLUMN_NAME='created'")
[ "${idx:-0}" -ge 1 ] || fail "there is no index on notes.created."
live=$(nb_sql "SELECT COUNT(*) FROM notes WHERE expires > UTC_TIMESTAMP()")
[ "${live:-0}" -ge 3 ] || fail "need at least 3 notes that have not expired; found ${live:-0}."

[ "$(nb_sql "SELECT COUNT(*) FROM mysql.user WHERE user='web'")" -ge 1 ] || fail "there is no 'web' account."
as_web "SELECT 1" >/dev/null 2>"$NB_TMP/err" \
    || fail "'web' can't log in from this machine through 127.0.0.1:$PORT with the password from 'db password web': $(tail -1 "$NB_TMP/err")"

grants=$(nb_sql "SELECT CONCAT(user,'@',host) FROM mysql.user WHERE user='web'" | while read -r a; do
    u=${a%@*} h=${a#*@}; "$NB_DB" root -N -B -e "SHOW GRANTS FOR '$u'@'$h'"; done)
echo "$grants" | grep -qiE 'ALL PRIVILEGES|WITH GRANT OPTION' \
    && fail "'web' has ALL PRIVILEGES or GRANT OPTION: $grants"
echo "$grants" | grep -iE ' ON \*\.\* ' | grep -viE '^GRANT USAGE ON' | grep -q . \
    && fail "'web' has global (*.*) privileges: $(echo "$grants" | grep -i ' ON \*\.\* ')"
echo "$grants" | grep -qiE '\b(DROP|CREATE|ALTER|INDEX|REFERENCES|TRIGGER|EVENT|LOCK TABLES)\b' \
    && fail "'web' can change the schema (DDL) or lock tables: $grants"

as_web "INSERT INTO notes (title, body, created, expires) VALUES ('$NB_MARK', 'x', UTC_TIMESTAMP(), UTC_TIMESTAMP())" >/dev/null 2>&1 \
    || fail "'web' can't INSERT into notes."
as_web "UPDATE notes SET body='y' WHERE title='$NB_MARK'" >/dev/null 2>&1 || fail "'web' can't UPDATE notes."
as_web "DELETE FROM notes WHERE title='$NB_MARK'" >/dev/null 2>&1 || fail "'web' can't DELETE from notes."
if as_web "CREATE TABLE verify_probe_$$ (id INT)" >/dev/null 2>&1; then
    nb_sql "DROP TABLE IF EXISTS verify_probe_$$" >/dev/null 2>&1
    fail "'web' was able to CREATE a table."
fi
if as_web "SELECT COUNT(*) FROM mysql.user" >/dev/null 2>&1; then
    fail "'web' can read the mysql system database."
fi
pass "notebin is set up and 'web' can read and write rows, and nothing else."
