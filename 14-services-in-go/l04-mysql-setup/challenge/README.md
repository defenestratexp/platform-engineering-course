# l04 challenge: the notebin database and its account

**Type:** build to a contract (SQL, no Go). **Time:** about 1 hour. **Needs:** Docker.

notebin is about to read real data. Before any Go touches the database, create it the way
you would for production: a schema in a file you can re-run elsewhere, and an application
account that can do its job and nothing else.

## The lab database

`./setup.sh` starts a MySQL 8.4 container, **`course-m14-mysql`**, published on
**`127.0.0.1:33061`** only. It is a throwaway: every lesson's setup recreates it in that
lesson's starting state, and `./teardown.sh` removes it. Here it starts **empty**: just the
server and its `root` account. A helper script drives it:

```bash
../../lib-notebin/db root                 # interactive mysql client as root
../../lib-notebin/db root < work/db/001_something.sql   # run a file as root
../../lib-notebin/db root -e 'SHOW DATABASES'
../../lib-notebin/db password web         # the password the app account must have
../../lib-notebin/db status
```

Setup has already **chosen a password** for the application account; print it with `db
password web`. In real life you'd generate it and put it in a secret store. Don't write it
into any file.

(Set `M14_DB_PORT` before `./setup.sh` if port 33061 is taken, and keep it set in every
shell you use for this module.)

## The task

Write the schema as SQL in `work/db/` (for example `001_create_notes.sql`) and apply it as
root, then create the account. When you're done:

- A database **`notebin`** exists, with character set **`utf8mb4`**.
- It has a table **`notes`** with columns `id`, `title`, `body`, `created`, `expires`:
  - `id` is an `AUTO_INCREMENT` primary key,
  - `title` holds at least **100 characters**, `body` holds longer text,
  - `created` and `expires` are date-times (store UTC),
  - there is an **index on `created`** (the home page will list the newest notes).
- At least **three seed notes** whose `expires` is in the future (UTC).
- An account named **`web`**, with the password from `db password web`, that:
  - can log in **from this machine through `127.0.0.1:33061`**, the way the app will
    connect. Work out what address the server sees for that connection and choose the
    host part accordingly (the tutorial shows how),
  - can `SELECT`, `INSERT`, `UPDATE` and `DELETE` rows in `notebin`,
  - has **no** global privileges, no `ALL PRIVILEGES`, no `GRANT OPTION`, and cannot
    `CREATE`, `DROP`, `ALTER`, add indexes, create triggers or events, or lock tables,
  - cannot read the `mysql` system database.

`verify.sh` checks the schema as root, then logs in as `web` from a client on this machine's
network (exactly the path the app takes), writes a row and removes it, and tries a `CREATE
TABLE` that must be refused. It changes nothing else.

## Setup

```bash
./setup.sh
mkdir -p work/db
```

## Done when

```bash
./verify.sh       # exit 0 = PASS
```

And you can explain the host part you chose for `web`, and what would break with
`'web'@'localhost'`.

## Rules

- **No AI assistance.** The MySQL reference manual and the tutorial are your references.
- Don't edit `verify.sh`. Work only in `work/` and the lab database.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the course-m14-mysql container; work/ stays
```

The next lesson's setup builds this same schema for you, so nothing here needs to survive.
