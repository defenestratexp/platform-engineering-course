# l04 A database and a least-privilege account

By the end you can create a MySQL database and table for an application with sensible
character set, types and indexes, write that as a repeatable SQL file, and create the
application's own account with exactly the rights it needs, from the hosts it will really
connect from, and nothing more.

## Why it matters on a platform team

Application teams ask the platform for "a database and a user". What they get decides the
blast radius of every bug they ship: an app account with `ALL PRIVILEGES` turns one SQL
injection into a dropped table or a dumped user list. Getting the account's host part
wrong is the other classic: it works on a laptop and fails the moment the app runs in a
container or a pod, because MySQL sees a different source address. Both are decided in the
first hour, and both are painful to change later.

## Concepts

### Databases, character sets and collations

In MySQL a **database** (also called a schema) is a namespace for tables. Create it with an
explicit character set:

```sql
CREATE DATABASE ops CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
```

`utf8mb4` is real UTF-8, up to four bytes per character. MySQL's older `utf8` (now called
`utf8mb3`) stops at three bytes, so an emoji or some CJK characters fail to insert with
`Incorrect string value: '\xF0\x9F...'`. The **collation** decides how strings compare and
sort; `_ai_ci` means accent-insensitive and case-insensitive. MySQL 8.4's defaults are
already these, but saying so in the file means the schema doesn't depend on a server
setting.

### Tables and types that fit the app

```sql
USE ops;

CREATE TABLE incidents (
    id        INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    summary   VARCHAR(200) NOT NULL,
    detail    TEXT NOT NULL,
    opened_at DATETIME NOT NULL,
    closed_at DATETIME NULL,
    INDEX idx_incidents_opened (opened_at)
);
```

- `AUTO_INCREMENT PRIMARY KEY` gives every row a unique number assigned by the server.
  `UNSIGNED` doubles the range; IDs are never negative.
- `VARCHAR(n)` counts **characters**, not bytes. A form that accepts 200 characters needs
  at least `VARCHAR(200)`, whatever those characters are.
- `TEXT` holds up to 64 KiB, stored off-row; fine for a body of text you never index.
- `DATETIME` stores the value you give it, with no time zone. `TIMESTAMP` converts to and
  from the session time zone and runs out in 2038. Store UTC in `DATETIME` and compare with
  `UTC_TIMESTAMP()`, never `NOW()`, which follows the session time zone.
- An **index** is a sorted copy of one or more columns that lets the server find rows
  without reading the whole table. Index what you filter or sort by. A "latest ten" query
  that orders by `opened_at` wants an index on it; without one, MySQL sorts the entire
  table on every page view.

### Schema as a file

Write the DDL (data definition: `CREATE`, `ALTER`, `DROP`) and any seed rows into a
numbered file, `001_create_incidents.sql`, and apply it with a client. The next change is
`002_...`. That's the start of a **migration** story: the schema's history is in version
control, the order is explicit, and a new environment is built by running the files in
order. Tools such as golang-migrate, goose or Atlas track which files have run; the idea is
the same.

Who runs those files matters. The app's own account shouldn't be able to: if it can
`CREATE` and `DROP`, so can anyone who injects SQL through it. Migrations run with a
separate, more powerful account (here, `root`), at deploy time, not from the app.

### Accounts are `'user'@'host'`

A MySQL account is a user name **and** a host pattern. `'reporter'@'localhost'` and
`'reporter'@'%'` are two different accounts with separate passwords and privileges. When a
client connects, the server takes the client's address as **it** sees it and looks for the
most specific matching account. Host patterns can be:

| Host part | Matches |
|---|---|
| `localhost` | connections over the Unix socket on the server itself |
| `127.0.0.1` | TCP from the server's own loopback |
| `10.20.0.15` | exactly that address |
| `10.20.%` | a wildcard on the address text |
| `10.20.0.0/255.255.0.0` | an address and netmask |
| `%` | anywhere |

"The address as the server sees it" is the important part. When MySQL runs in a container
and you connect to a port that Docker publishes on `127.0.0.1`, the connection is proxied
through the Docker bridge: inside the container it arrives from the bridge's gateway
address (often `172.17.0.1`), not from `127.0.0.1`. An account for `localhost` won't match.
Pods in a Kubernetes cluster are usually NATed through their node's address. Before choosing
a host part, find out what the server will actually see:

```sql
SELECT USER(), CURRENT_USER();   -- what you claimed vs which account matched
SELECT host FROM information_schema.PROCESSLIST WHERE id = CONNECTION_ID();
```

`%` with a strong password is common and acceptable for a lab. A netmask covering only the
networks your app runs on is better. The tightest is a single address, which breaks the day
the address changes.

### Least privilege with `GRANT`

```sql
CREATE USER 'reporter'@'%' IDENTIFIED BY 'a-long-random-password';
GRANT SELECT, INSERT ON ops.* TO 'reporter'@'%';
SHOW GRANTS FOR 'reporter'@'%';
```

```
GRANT USAGE ON *.* TO `reporter`@`%`
GRANT SELECT, INSERT ON `ops`.* TO `reporter`@`%`
```

`USAGE ON *.*` means "can log in, nothing else"; every account has it. Privileges can be
granted at four levels: global (`*.*`), database (`ops.*`), table (`ops.incidents`) and
column. Grant at the database level for an app that owns the whole database: new tables
added by later migrations are covered without another grant.

What an app that only reads and writes rows needs: `SELECT`, `INSERT`, `UPDATE`, `DELETE`.
What it must not have: `CREATE`, `DROP`, `ALTER`, `INDEX` (schema changes); `GRANT OPTION`
(handing rights to others); `ALL PRIVILEGES` (everything, including the above); any global
privilege (reaches every database, including the `mysql` system schema where accounts and
password hashes live).

### Talking to a server in a container

The `mysql` image includes the command-line client, so you don't need one installed:

```bash
docker exec -it some-mysql mysql -uroot -p                # interactive
docker exec -i  some-mysql mysql -uroot -p < 001.sql      # run a file
```

`-i` keeps stdin open so a file can be piped in; `-t` gives you a terminal for the
interactive prompt. Put the password in the `MYSQL_PWD` environment variable rather than on
the command line, where `ps` and your shell history would keep it.

## Try it

Start a scratch server (not the challenge's), and poke at accounts:

```bash
docker run -d --name scratch-mysql -e MYSQL_ROOT_PASSWORD=scratch -p 127.0.0.1:33099:3306 mysql:8.4.13
# The first start initialises the data directory, then restarts; wait for TCP.
until docker exec -e MYSQL_PWD=scratch scratch-mysql mysqladmin ping -uroot -h127.0.0.1 --silent 2>/dev/null; do sleep 2; done
docker exec -i -e MYSQL_PWD=scratch scratch-mysql mysql -uroot <<'SQL'
CREATE DATABASE ops CHARACTER SET utf8mb4;
CREATE USER 'reporter'@'localhost' IDENTIFIED BY 'pw-local';
GRANT SELECT ON ops.* TO 'reporter'@'localhost';
SQL

# From the host, through the published port:
docker run --rm --network host -e MYSQL_PWD=pw-local mysql:8.4.13 \
    mysql -h127.0.0.1 -P33099 -ureporter -e 'SELECT CURRENT_USER()'
# ERROR 1045 (28000): Access denied for user 'reporter'@'172.17.0.1' (using password: YES)
```

The error names the address the server saw. Create `'reporter'@'172.17.0.1'` (or a
netmask) and try again. Then, as `reporter`, try `CREATE TABLE ops.t (id INT)`:

```
ERROR 1142 (42000): CREATE command denied to user 'reporter'@'172.17.0.1' for table 't'
```

Clean up with `docker rm -f scratch-mysql`.

## Common mistakes

- **`Access denied for user 'x'@'172.17.0.1'`.** The account exists for a different host
  part. Read the address in the error; that's what the server sees.
- **`Incorrect string value` on insert.** The table or database is `utf8mb3` (or `latin1`).
  Fix the character set, not the data.
- **`GRANT ALL PRIVILEGES ON *.*` "to get it working".** It works, and it gives the app the
  keys to every database on the server, including the account table.
- **Time zones.** `NOW()` on a server set to local time, read back by an app that assumes
  UTC: every expiry is off by hours. Use `UTC_TIMESTAMP()` and store UTC.
- **A password in a committed file, or on a command line.** Pass it through the environment
  or a secret store; `ps` shows command lines to every user on the machine.
- **No index on the column the main page sorts by.** Fine with 50 rows, a full table scan
  with 5 million.

## Check yourself

1. Your app connects to MySQL in a container through a port published on `127.0.0.1`.
   You created `'app'@'localhost'`. Why does login fail, and what does the error tell you?
2. What can an account with `ALL PRIVILEGES ON app.*` do that one with `SELECT, INSERT,
   UPDATE, DELETE ON app.*` can't? Give one way that matters during an injection.
3. Why grant on `app.*` rather than on each table?
4. What is the difference between `VARCHAR(100)` and "100 bytes"?
5. The app's account can't create tables. Who creates the tables for the next feature, and
   when?

<details>
<summary>Answers</summary>

1. The server sees the connection come from the Docker bridge gateway (for example
   `172.17.0.1`), so `'app'@'localhost'` doesn't match. The `Access denied for user
   'app'@'172.17.0.1'` message shows exactly which address it saw.
2. DDL: `DROP`, `ALTER`, `CREATE`, `INDEX` and more. An injected `DROP TABLE` or an `ALTER`
   that adds a column for exfiltration works with the first and fails with the second.
3. Tables added by later migrations are covered automatically, and the grant still stops at
   that one database.
4. `VARCHAR(100)` holds 100 characters; in `utf8mb4` that can be up to 400 bytes.
5. A migration, run by a separate, privileged account as part of the deploy, from a
   numbered SQL file kept in version control.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 4.1 (setting up MySQL).
- MySQL 8.4 Reference Manual: [Account names](https://dev.mysql.com/doc/refman/8.4/en/account-names.html),
  [Privileges provided by MySQL](https://dev.mysql.com/doc/refman/8.4/en/privileges-provided.html),
  [GRANT](https://dev.mysql.com/doc/refman/8.4/en/grant.html),
  [The DATE, DATETIME, and TIMESTAMP types](https://dev.mysql.com/doc/refman/8.4/en/datetime.html),
  [Unicode support (utf8mb4)](https://dev.mysql.com/doc/refman/8.4/en/charset-unicode-utf8mb4.html).
- [Docker Hub: mysql](https://hub.docker.com/_/mysql) (environment variables, initialisation).
- OWASP: [SQL Injection Prevention Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/SQL_Injection_Prevention_Cheat_Sheet.html)
  (least privilege as a defence layer).
